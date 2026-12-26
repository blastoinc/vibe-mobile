import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/push.dart';

class FakePush implements PushAdapter {
  Permission result = Permission.granted;
  @override
  Future<Permission> request() async => result;
  @override
  Future<String> token() async => 'test-token';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });
  test('origins, health and persistent server switching', () async {
    expect(normalize(' VIBE.blasto.dev:443/ '), 'https://vibe.blasto.dev');
    for (final host in ['127.0.0.1', 'localhost']) {
      expect(normalize('http://$host:8000/'), 'http://$host:8000');
    }
    for (final url in [
      '',
      'http://example.com',
      'ftp://a.b',
      'https://a..b',
      'host',
      'a.b/path',
      'u@a.b',
      'a.b?x',
      'https://-a.b',
      'a.b:65536'
    ]) {
      expect(() => normalize(url), throwsFormatException);
    }
    final servers = Servers(prefs);
    await servers.select('vibe.blasto.dev');
    await servers.select('vibe.yourdomain.workers.dev');
    await servers.offline(true);
    expect(Servers(prefs).demo, true);
    await servers.select(servers.saved.first);
    expect(Servers(prefs).active, 'https://vibe.blasto.dev');
    expect(servers.saved.length, 2);
    expect(
        await Worker(servers.active!, client: MockClient((r) async {
          expect(r.url.path, '/api/health');
          return http.Response('{"ok":true}', 200);
        })).healthy(),
        true);
  });
  test('catalogs and model metadata', () {
    expect(models.map((m) => m.id), [
      'claude/haiku',
      'claude/sonnet',
      'claude/opus',
      'codex/gpt-6-luna',
      'codex/gpt-6.2-sol',
      'gemini/flash-lite',
      'gemini/flash',
      'gemini/pro'
    ]);
    expect(voices.map((m) => m.id), [
      'openai/gpt-realtime-mini',
      'openai/gpt-realtime',
      'gemini/gemini-live-2.5-flash-native-audio',
      'elevenlabs/eleven_flash_v2_5',
      'elevenlabs/eleven_multilingual_v2',
      'elevenlabs/eleven_v3'
    ]);
    for (final flow in FlowMode.values) {
      expect(resolve(flow).model,
          flow == FlowMode.code ? models[1] : models.first);
      expect(resolve(flow, voice: true).model, voices.first);
      expect(resolve(flow, voice: true, override: voices.last).details,
          'elevenlabs · deep · manual');
      expect(resolve(flow, override: models.last).model, models.last);
    }
  });
  test('nested IDs, cycle prevention, serialization and cleanup', () {
    const file = Asset('f', 'photo', '/photo', 1024, 'image/png');
    final root = Project('r', 'root', references: ['a', 'b', 'f'])
        .add('r', child: Project('a', 'A'))
        .add('a', child: Project('b', 'B'))
        .add('b', asset: file);
    expect(
        Project.read(jsonDecode(jsonEncode(root))).find('b').assets.single.type,
        'image');
    expect(() => root.add('b', child: root), throwsArgumentError);
    expect(() => root.add('r', asset: file), throwsArgumentError);
    expect(root.remove('f').references, ['a', 'b']);
    expect(root.remove('a').references, isEmpty);
    expect(root.remove('a').all.length, 1);
    expect(
        Project.read({
          'id': 'p',
          'name': 'Project',
          'linked_threads': ['first'],
          'context_entries': [
            {'id': '1', 'summary': 'Done'}
          ]
        }).name,
        'Project');
  });
  test('permissions, authenticated registration and unregister persist',
      () async {
    final adapter = FakePush()..result = Permission.denied;
    final inbox = Inbox(prefs, adapter);
    final calls = <http.Request>[];
    final worker = Worker('https://vibe.blasto.dev', token: 'session',
        client: MockClient((r) async {
      calls.add(r);
      return http.Response('', 204);
    }));
    expect(inbox.permission, Permission.notDetermined);
    await inbox.enable(worker);
    expect(inbox.permission, Permission.denied);
    expect(calls, isEmpty);
    adapter.result = Permission.granted;
    await inbox.enable(worker);
    final restored = Inbox(prefs, adapter);
    expect(restored.enabled, true);
    expect(restored.registered, 'test-token');
    await restored.disable(worker);
    expect(inbox.enabled, false);
    expect(inbox.registered, isNull);
    expect(calls.map((r) => r.url.path),
        ['/api/push/register', '/api/push/unregister']);
    for (final r in calls) {
      expect(r.method, 'POST');
      expect(r.headers['Authorization'], 'Bearer session');
      final data = jsonDecode(r.body);
      expect(data['deviceId'], prefs.getString('deviceId'));
      expect(data['platform'], isNotEmpty);
      expect(data['token'], 'test-token');
    }
  });
  test('counts, deduplication, persistence and deep links', () {
    final badges = <int>[];
    final box = Inbox(prefs, FakePush(), badge: (n) async => badges.add(n));
    final data = {
      'id': '1',
      'projectId': 'child',
      'tab': 'assets',
      'unreadDelta': '3'
    };
    box.receive(data);
    box.receive(data);
    box.receive({'id': '2', 'projectId': 'root', 'flow': 'code'});
    expect(box.total, 4);
    expect(box.unread(project: 'child'), 3);
    expect(box.unread(tab: PageTab.assets), 3);
    expect(box.unread(flow: FlowMode.code), 1);
    expect(Inbox(prefs, FakePush()).total, 4);
    box.receive(data, opened: true);
    expect(box.target!.tab, PageTab.assets);
    expect(box.target!.project, 'child');
    expect(badges.last, 1);
    box.read();
    expect(badges.last, 0);
  });
}

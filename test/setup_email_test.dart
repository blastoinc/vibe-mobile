import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/setup_email.dart';

void main() {
  late List<http.Request> requests;
  Worker worker(String body, {int status = 200}) {
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(body, status);
    });
    addTearDown(client.close);
    return Worker('https://vibe.blasto.dev', token: 'session', client: client);
  }

  setUp(() {
    requests = [];
  });

  test('required mail stays enabled when serialized with server keys', () {
    final prefs =
        EmailPreferences({'security': false, 'password_reset': false});
    prefs.categories['security'] = false;
    expect(prefs.toJson(), {'security': true, 'password_reset': true});
  });

  testWidgets('verification accepts an emailed token without another request',
      (t) async {
    final api = worker('{}');
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: SetupEmailPage(EmailPage.verify, api)));
    await t.enterText(find.byType(TextFormField).last, ' code ');
    await t.pump();
    await t.tap(find.text('Confirm email'));
    await t.pumpAndSettle();
    expect(jsonDecode(requests.single.body), {'token': 'code'});
    expect(find.text('Email verified.'), findsOneWidget);
  });

  test('partial setup preserves six steps and safely maps unknown statuses',
      () {
    final guide = Walkthrough.read({
      'dismissed': true,
      'steps': [
        {'id': 'core', 'status': 'complete'},
        {'id': 'vibe', 'status': 'unknown'}
      ]
    });
    final copy = Walkthrough.read(jsonDecode(jsonEncode(guide)));
    expect(copy.dismissed, isTrue);
    expect(copy.steps.map((s) => s.id).toSet(), hasLength(6));
    expect(copy.steps.first.title, 'Pair Blasto Core');
    expect(copy.steps.first.status, StepStatus.complete);
    expect(copy.steps[1].status, StepStatus.pending);
    expect(copy.steps.last.status, StepStatus.optional);
  });

  test('email configuration and disabled sending round trip separately', () {
    const status = EmailStatus(configured: true, from: 'hello@blasto.dev');
    final copy = EmailStatus.read(status.toJson());
    expect(copy.configured, isTrue);
    expect(copy.enabled, isFalse);
    expect(copy.from, status.from);
    expect(EmailStatus.read({}).configured, isFalse);
  });

  test('account POSTs send only the fields needed for each action', () async {
    final api = worker('{}');
    const address = 'user@blasto.dev';
    await api.forgotPassword(address);
    await api.resetPassword('r', 'new password');
    await api.requestVerification(address);
    await api.confirmVerification('v');
    expect(requests.map((r) => '${r.method} ${r.url.path}'), [
      'POST /api/auth/forgot-password',
      'POST /api/auth/reset-password',
      'POST /api/auth/verify-email/request',
      'POST /api/auth/verify-email/confirm',
    ]);
    expect(requests.map((r) => jsonDecode(r.body)), [
      {'email': address},
      {'token': 'r', 'newPassword': 'new password'},
      {'email': address},
      {'token': 'v'},
    ]);
  });

  testWidgets('preferences lock required mail and PUT category changes',
      (t) async {
    final api = worker(
        '{"preferences":{"builds":true,"security":false,"passwordReset":false}}');
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: SetupEmailPage(EmailPage.preferences, api)));
    await t.pumpAndSettle();
    for (final name in ['Security', 'Password reset']) {
      final tile =
          t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, name));
      expect(tile.value, isTrue);
      expect(tile.onChanged, isNull);
    }
    await t.tap(find.text('Builds'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save preferences'));
    await t.pumpAndSettle();
    expect(requests.first.method, 'GET');
    expect(requests.last.method, 'PUT');
    expect(requests.last.url.path, '/api/notifications/email/preferences');
    expect(requests.last.headers['Authorization'], 'Bearer session');
    expect(jsonDecode(requests.last.body),
        {'builds': false, 'security': true, 'passwordReset': true});
  });

  test('pairing acknowledgment posts vibe-mobile once and ignores failures',
      () async {
    final api = worker('{"ok":true}');
    await api.acknowledgePairing();
    await api.acknowledgePairing();
    expect(requests, hasLength(1));
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/api/setup/walkthrough/progress');
    expect(requests.single.headers['Authorization'], 'Bearer session');
    expect(jsonDecode(requests.single.body), {'client': 'vibe-mobile'});

    final missing = worker('Not found', status: 404);
    await missing.acknowledgePairing();
    expect(requests.last.url.path, '/api/setup/walkthrough/progress');

    final offline = Worker('https://vibe.blasto.dev',
        token: 'session',
        client: MockClient((_) async => throw Exception('offline')));
    addTearDown(offline.client.close);
    await offline.acknowledgePairing();

    final unsigned = Worker('https://vibe.blasto.dev',
        client: MockClient((request) async {
          requests.add(request);
          return http.Response('{}', 200);
        }));
    addTearDown(unsigned.client.close);
    final before = requests.length;
    await unsigned.acknowledgePairing();
    expect(requests, hasLength(before));
  });

  testWidgets('dismiss and reopen server walkthrough', (t) async {
    final api =
        worker('{"steps":[{"title":"Workspace ready","status":"complete"}]}');
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: SetupEmailPage(EmailPage.setup, api)));
    await t.pumpAndSettle();
    expect(requests.first.url.path, '/api/setup/walkthrough');
    for (final dismissed in [true, false]) {
      await t.tap(find.text('Dismiss walkthrough'));
      await t.pumpAndSettle();
      expect(requests.last.url.path, '/api/setup/walkthrough/progress');
      expect(jsonDecode(requests.last.body), {'dismissed': dismissed});
      expect(find.text('Workspace ready'),
          dismissed ? findsNothing : findsOneWidget);
    }
  });

  testWidgets('admin can request delivery to a test recipient', (t) async {
    final api = worker('{"configured":true,"enabled":true}');
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: SetupEmailPage(EmailPage.admin, api)));
    await t.pumpAndSettle();
    expect(requests.single.url.path, '/api/email/status');
    await t.enterText(find.byType(TextFormField), 'test@blasto.dev');
    await t.pump();
    await t.tap(find.text('Send test email'));
    await t.pumpAndSettle();
    expect(requests.last.url.path, '/api/email/test');
    expect(jsonDecode(requests.last.body), {'to': 'test@blasto.dev'});
  });

  testWidgets('older servers show a preview without a progress switch',
      (t) async {
    final api = worker('Not found', status: 404);
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: SetupEmailPage(EmailPage.setup, api)));
    await t.pumpAndSettle();
    expect(find.textContaining('unavailable on this server'), findsOneWidget);
    expect(find.text('Connect Blasto Vibe'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
  });
}

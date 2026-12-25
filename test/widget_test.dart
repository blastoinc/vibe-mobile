import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/features.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'domain_test.dart' show FakePush;
import 'helpers.dart';

void main() {
  late Inbox box;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
  });
  Future<void> launch(WidgetTester t,
      {bool demo = true, Set<Feature> features = const {}}) async {
    if (demo) await Servers(box.prefs).offline(true);
    await t.pumpWidget(VibeApp(
        box,
        features: features,
        () async => const Asset('f', 'sound.wav', '/sound', 512, 'audio/wav'),
        factory: (url) => Worker(url,
            client: MockClient((r) async => http.Response(
                switch (r.url.path) {
                  '/api/auth/login' =>
                    '{"methods":["totp","passkey"],"challengeId":"abc"}',
                  '/api/auth/verify' => '{"token":"abc"}',
                  _ => '{"ok":true}'
                },
                200)))));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f.first);
    await t.pumpAndSettle();
    await t.tap(f.first);
    await t.pumpAndSettle();
  }

  testWidgets('language changes immediately, persists and follows system',
      (t) async {
    await launch(t);
    await openSettings(t);
    await tap(t, find.text('System Default'));
    await tap(t, find.text('Español').last);
    expect(find.text('Ajustes'), findsWidgets);
    await goBack(t);
    expect(find.text('Mi proyecto'), findsOneWidget);
    expect(box.prefs.getString('preferred_language'), 'es');
    await t.pumpWidget(const SizedBox());
    await launch(t);
    expect(find.text('Mi proyecto'), findsOneWidget);
    await openSettings(t);
    await tap(t, find.text('Español'));
    await tap(t, find.text('Predeterminado del sistema').last);
    await goBack(t);
    expect(find.text('My project'), findsOneWidget);
    addTearDown(t.platformDispatcher.clearLocalesTestValue);
    t.platformDispatcher.localesTestValue = const [
      Locale('fr'),
      Locale('es', 'MX')
    ];
    await t.pumpAndSettle();
    expect(find.text('Mi proyecto'), findsOneWidget);
  });

  testWidgets('setup, normalization, email and MFA', (t) async {
    await launch(t, demo: false);
    await t.enterText(find.byType(TextField), 'http://unsafe.dev');
    await tap(t, find.text('Connect'));
    expect(find.textContaining('valid HTTPS'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'VIBE.blasto.dev/');
    await tap(t, find.text('Connect'));
    expect(Servers(box.prefs).active, 'https://vibe.blasto.dev');
    await tap(t, find.text('Sign in'));
    expect(find.textContaining('Passkey'), findsOneWidget);
    await t.enterText(find.byType(TextField), '123456');
    await tap(t, find.text('Verify'));
    expect(find.text('claude/haiku'), findsOneWidget);
  });
  testWidgets('phone flows, message metadata, voice picker and controls',
      (t) async {
    t.view.physicalSize = const Size(375, 812);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t);
    await tap(t, find.text('claude/haiku'));
    expect(find.text('claude/haiku · claude · fast · auto'), findsOneWidget);
    await tap(t, find.text('Code'));
    await tap(t, find.text('auto'));
    await t.enterText(find.byType(TextField), 'hello');
    await tap(t, find.byTooltip('Send'));
    expect(
        find.text('claude/sonnet · claude · standard · auto'), findsOneWidget);
    await tap(t, find.text('claude/sonnet'));
    await tap(t, find.text('Voice'));
    await tap(t, find.text('auto'));
    expect(find.text('claude/haiku'), findsOneWidget);
    expect(find.text('hello'), findsOneWidget);
    await tap(t, find.text('openai/gpt-realtime-mini'));
    await tap(t, find.text('openai/gpt-realtime'));
    expect(find.text('openai/gpt-realtime'), findsOneWidget);
    expect(find.text(' · standard'), findsOneWidget);
    await tap(t, find.byTooltip('Start'));
    await t.enterText(find.byType(TextField), 'spoken');
    await tap(t, find.byTooltip('Send'));
    expect(find.text('spoken'), findsOneWidget);
    await tap(t, find.byTooltip('Mute'));
    expect(find.byType(TextField), findsNothing);
    await tap(t, find.byTooltip('Unmute'));
    await tap(t, find.byTooltip('Stop'));
    expect(find.byTooltip('Start'), findsOneWidget);
  });
  testWidgets('tablet subprojects, scoped assets and unread routing',
      (t) async {
    t.view.physicalSize = const Size(1024, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t,
        features: {Feature.subprojects, Feature.assets, Feature.inbox});
    await openSettings(t, more: true);
    await tap(t, find.text('New sub-project'));
    await t.enterText(find.widgetWithText(TextField, 'Name'), 'Child');
    await tap(t, find.text('Create'));
    await openSettings(t, more: true);
    await tap(t, find.text('Assets'));
    await tap(t, find.text('Add asset'));
    expect(find.textContaining('audio/wav'), findsOneWidget);
    await tap(t, find.text('My project'));
    final id = Project.read(jsonDecode(box.prefs.getString('tree:demo')!))
        .subprojects
        .single
        .id;
    box.receive({
      'id': 'a',
      'projectId': id,
      'tab': 'assets',
      'title': 'New sound',
      'unreadDelta': 3
    });
    box.receive({'id': 'b', 'projectId': 'root', 'flow': 'code'});
    await t.pumpAndSettle();
    expect(find.byKey(ValueKey('unread:$id')), findsOneWidget);
    expect(find.byKey(const ValueKey('unread:root')), findsOneWidget);
    expect(box.total, 4);
    await openSettings(t, more: true);
    await tap(t, find.text('Inbox'));
    await tap(t, find.text('New sound'));
    expect(find.text('sound.wav'), findsOneWidget);
    expect(box.total, 1);
    await tap(t, find.text('sound.wav'));
    await tap(t, find.text('Remove'));
    expect(find.text('sound.wav'), findsNothing);
    await openSettings(t, more: true);
    await tap(t, find.text('Inbox'));
    await tap(t, find.text('Mark all read'));
    expect(box.total, 0);
  });

  testWidgets('drawer selection clears project unread and restores appearance',
      (t) async {
    await launch(t);
    box.receive(
        {'id': 'one', 'projectId': 'root', 'tab': 'code', 'unreadDelta': 2});
    await t.pumpAndSettle();
    await tap(t, find.byIcon(Icons.menu));
    await tap(
        t,
        find.descendant(
            of: find.byType(Drawer), matching: find.text('My project')));
    expect(box.total, 0);
    await openSettings(t);
    await tap(t, find.text('Dark'));
    expect(box.prefs.getString('theme_preference'), 'dark');
    expect(Theme.of(t.element(find.byType(Scaffold))).scaffoldBackgroundColor,
        const Color(0xFF18191B));
  });
  testWidgets('notification opens Code and manual override stays visible',
      (t) async {
    await launch(t);
    box.receive({'id': 'one', 'projectId': 'root', 'flow': 'code'},
        opened: true);
    await t.pumpAndSettle();
    expect(find.text('claude/sonnet'), findsOneWidget);
    await tap(t, find.text('claude/sonnet'));
    await tap(t, find.text('claude/opus'));
    expect(find.text('claude/opus'), findsOneWidget);
    expect(find.text(' · deep'), findsOneWidget);
    expect(box.total, 0);
  });

  testWidgets('phone VCS provider selection and demo rerun', (t) async {
    t.view.physicalSize = const Size(375, 812);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t);
    await tap(t, find.text('Repository'));
    var current = 'GitHub';
    for (final label in ['Bitbucket', 'Origin (Cursor/Grok)', 'GitHub']) {
      await tap(t, find.text(current));
      await tap(t, find.text(label).last);
      final tree = Project.read(jsonDecode(box.prefs.getString('tree:demo')!));
      expect(tree.binding!.provider.label, label);
      current = label;
    }
    expect(find.text('Build and test'), findsOneWidget);
    expect(find.text('passed'), findsOneWidget);
    await tap(t, find.text('Re-run'));
    expect(find.text('queued'), findsOneWidget);
  });

  testWidgets('a session keeps its own repository', (t) async {
    t.view.physicalSize = const Size(1024, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t);
    await tap(t, find.text('New session'));
    await tap(t, find.text('Repository'));
    await tap(t, find.text('blastoinc/vibe'));
    await t.enterText(find.byType(TextFormField).first, 'blastoinc/bots');
    await t.enterText(find.byType(TextFormField).last, 'develop');
    await tap(t, find.text('Save'));
    expect(find.textContaining('develop ·'), findsOneWidget);
    final tree = Project.read(jsonDecode(box.prefs.getString('tree:demo')!));
    expect(tree.binding, isNull);
    expect(tree.subprojects.single.binding!.repo, 'blastoinc/bots');
    expect(tree.subprojects.single.binding!.defaultBranch, 'develop');
  });

  testWidgets('linked bot context and demo notes', (t) async {
    await launch(t, features: {Feature.context});
    await openSettings(t, more: true);
    await tap(t, find.text('Context'));
    expect(find.text('Linked Bot Conversations'), findsOneWidget);
    expect(find.text('Planner · launch'), findsOneWidget);
    expect(find.text('Synced Context Timeline'), findsOneWidget);
    expect(find.text('Bots'), findsOneWidget);
    expect(find.text('Launch checklist ready'), findsOneWidget);
    await tap(t, find.text('Add context note'));
    await t.enterText(find.byType(TextField), 'Ship today');
    await tap(t, find.text('Add note'));
    expect(find.text('Vibe'), findsOneWidget);
    expect(find.text('Ship today'), findsOneWidget);
  });

  testWidgets('remote storage changes fields by provider', (t) async {
    await launch(t, features: {Feature.storage});
    await openSettings(t, more: true);
    await tap(t, find.text('Server Storage & Database (Remote)'));
    expect(find.textContaining('No cloud credentials'), findsOneWidget);
    await tap(t, find.text('Test Server Config'));
    expect(find.textContaining('Demo validation passed'), findsOneWidget);
    for (final option in {
      'Cloudflare R2': 'Binding',
      'S3-compatible': 'Secret key env var',
      'Azure Blob Storage': 'Container',
      'Google Cloud Storage (GCS)': 'Project ID'
    }.entries) {
      await tap(t, find.byType(DropdownButtonFormField<ObjectStorageProvider>));
      await tap(t, find.text(option.key).last);
      expect(find.text(option.value), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    expect(find.text('Container'), findsNothing);
    await tap(t, find.text('Test Server Config'));
    expect(find.text('Required'), findsWidgets);
  });

  testWidgets('server project selection scopes linked threads and note writes',
      (t) async {
    await Servers(box.prefs).select('vibe.blasto.dev');
    final posts = <http.Request>[];
    await t.pumpWidget(VibeApp(box, () async => null,
        features: const {Feature.context},
        factory: (url) =>
            Worker(url, token: 'session', client: MockClient((r) async {
              if (r.method == 'POST') {
                posts.add(r);
                return http.Response(
                    '{"entry":{"summary":"Accepted note"}}', 201);
              }
              return switch (r.url.path) {
                '/api/vibe/projects' => http.Response(
                    '{"projects":[{"id":"p","name":"Launch","linked_threads":["review"],"bot_id":"planner"}]}',
                    200),
                '/api/vibe/projects/p/context' => http.Response(
                    '{"context_entries":[{"id":"1","origin":"bots","summary":"Ready"}]}',
                    200),
                _ => http.Response('Missing', 404)
              };
            }))));
    await t.pumpAndSettle();
    await openSettings(t, more: true);
    await tap(t, find.text('Context'));
    await tap(t, find.byType(DropdownButtonFormField<String>));
    await tap(t, find.text('Launch').last);
    expect(find.text('planner · review'), findsOneWidget);
    expect(find.text('Ready'), findsOneWidget);
    await tap(t, find.text('Add context note'));
    await t.enterText(find.byType(TextField), 'Review');
    await tap(t, find.text('Add note'));
    expect(posts.single.url.path, '/api/vibe/projects/p/context');
    expect(jsonDecode(posts.single.body)['summary'], 'Review');
    expect(find.text('Accepted note'), findsOneWidget);
  });
}

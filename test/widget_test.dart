import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_app/app.dart';
import 'package:vibe_app/domain.dart';
import 'package:vibe_app/push.dart';
import 'package:vibe_app/server.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'domain_test.dart' show FakePush;

void main() {
  late Inbox box;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
  });
  Future<void> launch(WidgetTester t, {bool demo = true}) async {
    if (demo) await Servers(box.prefs).offline(true);
    await t.pumpWidget(VibeApp(box,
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
    await t.tap(f.first);
    await t.pumpAndSettle();
  }

  testWidgets('language changes immediately, persists and follows system',
      (t) async {
    await launch(t);
    await tap(t, find.byIcon(Icons.settings_outlined));
    await tap(t, find.text('System Default'));
    await tap(t, find.text('Español').last);
    expect(find.text('Mi proyecto'), findsOneWidget);
    expect(box.prefs.getString('preferred_language'), 'es');
    await t.pumpWidget(const SizedBox());
    await launch(t);
    expect(find.text('Mi proyecto'), findsOneWidget);
    await tap(t, find.byIcon(Icons.settings_outlined));
    await tap(t, find.text('Español'));
    await tap(t, find.text('Predeterminado del sistema').last);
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
    expect(find.text('claude · fast · auto'), findsOneWidget);
    await tap(t, find.text('Code'));
    await t.enterText(find.byType(TextField), 'hello');
    await tap(t, find.byTooltip('Send'));
    expect(
        find.text('claude/sonnet · claude · standard · auto'), findsOneWidget);
    await tap(t, find.text('Voice'));
    expect(find.text('openai · fast · auto'), findsOneWidget);
    await tap(t, find.text('openai/gpt-realtime-mini'));
    await tap(t, find.text('openai/gpt-realtime'));
    expect(find.text('openai · standard · manual'), findsOneWidget);
    expect(find.text('claude/haiku'), findsOneWidget);
    await tap(t, find.text('Start'));
    await tap(t, find.text('Mute'));
    await tap(t, find.text('Unmute'));
    await tap(t, find.text('Stop'));
  });
  testWidgets('tablet subprojects, scoped assets and unread routing',
      (t) async {
    t.view.physicalSize = const Size(1024, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t);
    await tap(t, find.byTooltip('New sub-project'));
    await t.enterText(find.byType(TextField).last, 'Child');
    await tap(t, find.text('Create'));
    await tap(t, find.byIcon(Icons.attach_file));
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
    expect(find.text('3'), findsAtLeastNWidgets(2));
    expect(find.text('4'), findsOneWidget);
    await tap(t, find.byTooltip('Inbox'));
    await tap(t, find.text('New sound'));
    expect(find.text('sound.wav'), findsOneWidget);
    expect(box.total, 1);
    await tap(t, find.text('sound.wav'));
    await tap(t, find.text('Remove'));
    expect(find.text('sound.wav'), findsNothing);
    await tap(t, find.byTooltip('Inbox'));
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
    await tap(t, find.byIcon(Icons.settings_outlined));
    await tap(t, find.text('system'));
    await tap(t, find.text('dark').last);
    expect(box.prefs.getString('theme'), 'dark');
    expect(Theme.of(t.element(find.byType(Scaffold))).scaffoldBackgroundColor,
        const Color(0xff1f1e1d));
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
    expect(find.text('claude · deep · manual'), findsOneWidget);
    expect(box.total, 0);
  });

  testWidgets('phone VCS provider selection and demo rerun', (t) async {
    t.view.physicalSize = const Size(375, 812);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t);
    await tap(t, find.byIcon(Icons.account_tree_outlined));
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

  testWidgets('tablet project menu saves a separate child repo', (t) async {
    t.view.physicalSize = const Size(1024, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t);
    await tap(t, find.byTooltip('New sub-project'));
    await t.enterText(find.byType(TextField).last, 'Bots');
    await tap(t, find.text('Create'));
    await tap(t, find.byTooltip('Manage Bots'));
    await tap(t, find.text('VCS / Repos'));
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
}

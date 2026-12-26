import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/domain.dart';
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
    expect(find.text('Blasto URL'), findsOneWidget);
    expect(find.text('Sign in with Blasto Core'), findsOneWidget);
    expect(find.text('One sign-in works across all Blasto apps.'), findsOneWidget);
    expect(find.text('Cloudflare URL'), findsNothing);
    expect(find.text('Connect'), findsNothing);
    expect(find.text('Demo / Offline'), findsNothing);
    await t.enterText(find.byType(TextField), 'http://unsafe.dev');
    await tap(t, find.text('Sign in with Blasto Core'));
    expect(find.textContaining('valid HTTPS'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'VIBE.blasto.dev/');
    await tap(t, find.text('Sign in with Blasto Core'));
    expect(Servers(box.prefs).active, 'https://vibe.blasto.dev');
    expect(Servers(box.prefs).blastoUrl, 'vibe.blasto.dev');
    await tap(t, find.text('Sign in'));
    expect(find.textContaining('Passkey'), findsOneWidget);
    await t.enterText(
        find.widgetWithText(TextField, 'Current 6-digit code'), '123456');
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
  testWidgets('tablet sessions, attachments and unread routing', (t) async {
    t.view.physicalSize = const Size(1024, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await launch(t);
    await tap(t, find.text('New session'));
    await tap(t, find.byTooltip('Attach'));
    expect(find.widgetWithText(InputChip, 'sound.wav'), findsOneWidget);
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
    await tap(t, find.byKey(ValueKey('unread:$id')));
    expect(box.total, 1);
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

  testWidgets('More lists schedules and hides removed tools', (t) async {
    await launch(t);
    await openSettings(t, more: true);
    expect(find.text('Schedules'), findsOneWidget);
    expect(find.text('Vibe Idea Generator'), findsNothing);
    expect(find.text('Peer URLs'), findsNothing);
  });
}

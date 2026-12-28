import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/chat.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/session_repos.dart';
import 'package:vibe_mobile/sessions.dart';
import 'package:vibe_mobile/theme.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

const origin = 'https://vibe.blasto.dev';
const phone = Size(390, 844), tablet = Size(820, 1180), wide = Size(1180, 820);

void main() {
  late Inbox box;

  Future<void> launch(WidgetTester t,
      {Size size = phone,
      Project? project,
      String theme = 'light',
      String language = 'en',
      Future<http.Response> Function(http.Request)? respond}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({
      'active': origin,
      'theme_preference': theme,
      'preferred_language': language,
      if (project != null) 'tree:$origin': jsonEncode(project),
    });
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(
        box,
        () async =>
            const Asset('f', 'screen.png', '/screen.png', 512, 'image/png'),
        factory: (url) => Worker(url,
            token: 'session',
            client: MockClient((r) async =>
                await respond?.call(r) ?? http.Response('{}', 200)))));
    await t.pumpAndSettle();
  }

  Project tree() =>
      Project.read(jsonDecode(box.prefs.getString('tree:$origin')!));

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Finder inBar(Finder f) =>
      find.descendant(of: find.byType(AppBar), matching: f);

  final bound = Project('root', '',
      binding: const RepoBinding(VcsProvider.github, 'blastoinc/vibe'),
      subprojects: [Project('a', 'Fix taps'), Project('b', 'Pulse import')]);

  for (final size in [phone, tablet]) {
    testWidgets('bar has menu, title and new session at ${size.width}',
        (t) async {
      await launch(t, size: size, project: bound);
      expect(find.byType(SessionList), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      expect(inBar(find.byType(IconButton)), findsNWidgets(3));
      expect(inBar(find.text('My project')), findsOneWidget);
      expect(t.getCenter(inBar(find.text('My project'))).dx,
          moreOrLessEquals(size.width / 2, epsilon: 6));
      for (final button in find.byType(IconButton).evaluate()) {
        expect(button.size!.width, greaterThanOrEqualTo(minTouchTarget));
        expect(button.size!.height, greaterThanOrEqualTo(minTouchTarget));
      }
      for (final pill in find.byType(ComposerPill).evaluate()) {
        expect(pill.size!.height, greaterThanOrEqualTo(minTouchTarget));
      }
      await openSessions(t);
      expect(find.byType(Drawer), findsOneWidget);
      await tap(t, find.text('Pulse import'));
      expect(find.byType(Drawer), findsNothing);
      expect(inBar(find.text('Pulse import')), findsOneWidget);
    });
  }

  for (final theme in ['light', 'dark']) {
    testWidgets('$theme text never falls back to a system font', (t) async {
      await launch(t, project: bound, theme: theme);
      ScaffoldMessenger.of(t.element(find.byType(ComposerFrame)))
          .showSnackBar(const SnackBar(content: Text('Saved')));
      await t.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);
      for (final text in t.widgetList<RichText>(find.byType(RichText))) {
        expect(text.text.style?.fontFamily,
            anyOf(fontText, fontCode, 'Georgia', 'MaterialIcons'),
            reason: text.text.toPlainText());
      }
      expect(palette(theme == 'dark').chipTheme.labelStyle!.fontFamily,
          fontText);
    });
  }

  testWidgets('wide screens dock a rail that can be hidden', (t) async {
    await launch(t, size: wide, project: bound);
    expect(find.byType(SessionList), findsOneWidget);
    expect(find.text('New session'), findsOneWidget);
    expect(find.byTooltip('New session'), findsNothing);
    await tap(t, find.byIcon(Icons.view_sidebar_outlined));
    expect(find.byType(SessionList), findsNothing);
    expect(find.byTooltip('New session'), findsOneWidget);
    await tap(t, find.byIcon(Icons.view_sidebar_outlined));
    expect(find.byType(SessionList), findsOneWidget);
    t.view.physicalSize = const Size(899, 820);
    await t.pumpAndSettle();
    expect(find.byType(SessionList), findsNothing);
    expect(find.byIcon(Icons.menu), findsOneWidget);
  });

  testWidgets('drawer holds only new session, sessions and settings',
      (t) async {
    await launch(t, project: bound);
    await openSessions(t);
    final titles = [
      for (final tile in t.widgetList<ListTile>(find.descendant(
          of: find.byType(Drawer), matching: find.byType(ListTile))))
        (tile.title! as Text).data
    ];
    expect(titles, [
      'New session',
      'Archived',
      'Pulse import',
      'Fix taps',
      'My project',
      'Settings'
    ]);
  });

  testWidgets('removed surfaces stay gone and schedules stay in More',
      (t) async {
    const gone = [
      'New sub-project',
      'Assets',
      'Inbox',
      'Context',
      'Vibe Idea Generator',
      'Planning worksheets',
      'System-wide learned context',
      'Shared with me',
      'Project sharing',
      'Activity',
      'Cloudflare Email · Admin',
      'Server Storage & Database (Remote)',
    ];
    await launch(t, size: const Size(390, 2400), project: bound);
    await openSettings(t, more: true);
    for (final title in gone) {
      expect(find.text(title), findsNothing, reason: title);
    }
    for (final title in [
      'Guided setup',
      'Voice & Car Mode',
      'Help & Docs',
      'Schedules'
    ]) {
      expect(find.text(title), findsOneWidget);
    }
  });

  testWidgets('new session keeps the repo and is titled by its first message',
      (t) async {
    await launch(t, project: bound);
    await tap(t, find.byTooltip('New session'));
    expect(inBar(find.text('New session')), findsOneWidget);
    expect(find.text('Message Vibe'), findsOneWidget);
    await tap(t, find.byTooltip('New session'));
    expect(tree().subprojects, hasLength(3));
    expect(tree().subprojects.last.binding!.repo, 'blastoinc/vibe');
    await t.enterText(find.byType(TextField), 'Tidy the drawer\nand the bar');
    await tap(t, find.byTooltip('Send'));
    expect(inBar(find.text('Tidy the drawer')), findsOneWidget);
    expect(tree().subprojects.last.name, 'Tidy the drawer');
    expect(find.text('Reply to Vibe'), findsOneWidget);
    expect(tree().subprojects.first.name, 'Fix taps');
  });

  test('session titles are one short line', () {
    expect(sessionTitle('  Fix it \nnow'), 'Fix it');
    final long = sessionTitle('word ' * 40);
    expect(long.length, lessThanOrEqualTo(48));
    expect(long, endsWith('…'));
  });

  testWidgets('attachments sit above the composer until sent', (t) async {
    SharedPreferences.setMockInitialValues({'demo': true});
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(
        box,
        () async =>
            const Asset('f', 'screen.png', '/screen.png', 512, 'image/png')));
    await t.pumpAndSettle();
    Project demo() =>
        Project.read(jsonDecode(box.prefs.getString('tree:demo')!));
    await tap(t, find.byTooltip('Attach'));
    expect(find.widgetWithText(InputChip, 'screen.png'), findsOneWidget);
    expect(demo().assets.single.name, 'screen.png');
    await tap(t, find.byTooltip('Remove'));
    expect(find.byType(InputChip), findsNothing);
    expect(demo().assets, isEmpty);
    await tap(t, find.byTooltip('Attach'));
    await t.enterText(find.byType(TextField), 'Look');
    await tap(t, find.byTooltip('Send'));
    expect(find.byType(InputChip), findsNothing);
    expect(demo().assets, hasLength(1));
  });

  testWidgets('long press deletes a session after confirmation', (t) async {
    await launch(t, project: bound);
    await openSessions(t);
    await t.longPress(find.text('Fix taps'));
    await t.pumpAndSettle();
    await tap(t, find.text('Delete'));
    expect(tree().subprojects.single.name, 'Pulse import');
    await openSessions(t);
    await t.longPress(find.text('My project').last);
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('system back leaves a page before it leaves the app', (t) async {
    await launch(t, project: bound);
    await openSettings(t);
    expect(find.byTooltip('Attach'), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byTooltip('Attach'), findsOneWidget);
    await tap(t, find.textContaining('vibe · main'));
    await t.scrollUntilVisible(find.text('Pipelines and pull requests'), 80,
        scrollable: find.descendant(
            of: find.byType(SessionRepos),
            matching: find.byType(Scrollable)).first);
    await tap(t, find.text('Pipelines and pull requests'));
    expect(find.text('blastoinc/vibe'), findsOneWidget);
    await goBack(t);
    expect(find.byTooltip('Attach'), findsOneWidget);
  });

  testWidgets('a notification for a removed page opens the session', (t) async {
    await launch(t, project: bound);
    box.receive({'id': 'n', 'projectId': 'a', 'tab': 'assets'}, opened: true);
    await t.pumpAndSettle();
    expect(find.text('Add asset'), findsNothing);
    expect(inBar(find.text('Fix taps')), findsOneWidget);
  });

  for (final theme in ['light', 'dark']) {
    for (final language in ['en', 'es']) {
      for (final size in [
        const Size(320, 568),
        const Size(844, 390),
        tablet,
        wide
      ]) {
        testWidgets('$theme $language fits $size with large text', (t) async {
          t.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          await launch(t,
              size: size, project: bound, theme: theme, language: language);
          await t.enterText(find.byType(TextField), 'Hello ' * 30);
          await t.pumpAndSettle();
          t.view.viewInsets = FakeViewPadding(bottom: size.height * .45);
          await t.pumpAndSettle();
          t.view.viewInsets = FakeViewPadding.zero;
          await t.pumpAndSettle();
          await openSettings(t, more: true);
          expect(t.takeException(), isNull);
        });
      }
    }
  }
}

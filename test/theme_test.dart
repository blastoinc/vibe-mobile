import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/core/theme/theme_controller.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/theme.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

const legacy = [
  'f8f7fc',
  'f0eef9',
  '161529',
  '5b587a',
  '7c3aed',
  '6c23eb',
  '141318',
  '1b1a22',
  '1e1d24',
  '262530',
  'ff785a',
  'ff896e',
  'fffefb',
  'd9481c',
  'c23f17',
];

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

void main() {
  test('Warm Light and Focused Dark tokens match the web app and the spec', () {
    final spec = jsonDecode(File('spec/theme.blastospec').readAsStringSync());
    for (final dark in [false, true]) {
      final t = BlastoTokens.brightness(dark);
      final tokens = {
        'canvas': t.canvas,
        'sunken': t.sunken,
        'surface': t.surface,
        'raised': t.raised,
        'bubble': t.bubble,
        'ink': t.ink,
        'soft': t.soft,
        'muted': t.muted,
        'line': t.line,
        'lineStrong': t.lineStrong,
        'hover': t.hover,
        'accent': t.accent,
        'accentStrong': t.accentStrong,
        'accentText': t.accentText,
        'accentSoft': t.accentSoft,
        'onAccent': t.onAccent,
        'success': t.status(StatusTone.success).text,
        'danger': t.status(StatusTone.danger).text,
      };
      expect({
        for (final entry in tokens.entries)
          entry.key:
              '#${(entry.value.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}'
      }, spec['tokens'][dark ? 'dark' : 'light']);
    }

    final light = palette(false), dark = palette(true);
    expect(light.scaffoldBackgroundColor, const Color(0xFFFAF8F5));
    expect(light.drawerTheme.backgroundColor, const Color(0xFFF3F0EA));
    expect(light.cardColor, const Color(0xFFFFFFFF));
    expect(light.colorScheme.onSurface, const Color(0xFF1F1E1B));
    expect(light.colorScheme.primary, const Color(0xFFC96442));
    expect(dark.scaffoldBackgroundColor, const Color(0xFF1A1B1E));
    expect(dark.drawerTheme.backgroundColor, const Color(0xFF222427));
    expect(dark.cardColor, const Color(0xFF222427));
    expect(dark.colorScheme.onSurface, const Color(0xFFE8E8E6));
    expect(dark.colorScheme.primary, const Color(0xFFF29A75));
    expect(light.filledButtonTheme.style?.minimumSize?.resolve({}),
        const Size(minTouchTarget, minTouchTarget));
    expect(
        (light.filledButtonTheme.style?.shape?.resolve({})
                as RoundedRectangleBorder)
            .borderRadius,
        BorderRadius.circular(buttonRadius));
    expect(toneFor('passed'), StatusTone.success);
    expect(toneFor('queued'), StatusTone.queued);
    expect(toneFor('failed'), StatusTone.danger);
  });

  test('text meets 4.5:1 and icon buttons meet 3:1 in both modes', () {
    for (final dark in [false, true]) {
      final t = BlastoTokens.brightness(dark);
      for (final surface in [t.canvas, t.sunken, t.surface, t.raised]) {
        for (final text in [t.ink, t.soft, t.muted, t.accentStrong, t.accentText]) {
          expect(contrast(text, surface), greaterThanOrEqualTo(4.5),
              reason: '$dark $text on $surface');
        }
      }
      for (final text in [t.ink, t.soft]) {
        expect(contrast(text, t.hover), greaterThanOrEqualTo(4.5));
      }
      expect(contrast(t.onAccent, t.accentStrong), greaterThanOrEqualTo(4.5));
      expect(contrast(t.onAccent, t.accent), greaterThanOrEqualTo(3));
      for (final tone in StatusTone.values) {
        final status = t.status(tone);
        expect(
            contrast(
                status.text, Color.alphaBlend(status.background, t.surface)),
            greaterThanOrEqualTo(4.5),
            reason: '$dark $tone');
      }
    }
  });

  test('Geist and Geist Mono ship with their licenses', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('Inter')));
    for (final match
        in RegExp(r'assets/fonts/[\w-]+\.(ttf|txt)').allMatches(pubspec)) {
      expect(File(match[0]!).existsSync(), isTrue, reason: match[0]);
    }
    for (final family in ['Geist', 'GeistMono']) {
      expect(File('assets/fonts/$family-LICENSE.txt').readAsStringSync(),
          contains('SIL OPEN FONT LICENSE'));
    }
    for (final theme in [palette(false), palette(true)]) {
      expect(theme.textTheme.bodyMedium!.fontFamily, fontText);
    }
  });

  test('no legacy pre-redesign palette remains in product UI', () {
    final files = [
      ...Directory('lib').listSync(recursive: true).whereType<File>(),
      ...Directory('android/app/src/main/res')
          .listSync(recursive: true)
          .whereType<File>(),
      File('ios/Runner/Base.lproj/LaunchScreen.storyboard'),
    ].where((f) =>
        f.path.endsWith('.dart') ||
        f.path.endsWith('.xml') ||
        f.path.endsWith('.storyboard'));
    for (final file in files) {
      final text = file.readAsStringSync().toLowerCase();
      for (final hex in legacy) {
        expect(text.contains(hex), isFalse, reason: '${file.path}: $hex');
      }
    }
  });

  test('theme_preference defaults, persists and reads the legacy key', () async {
    SharedPreferences.setMockInitialValues({'theme': 'dark'});
    final prefs = await SharedPreferences.getInstance();
    final themes = ThemeController(prefs);
    expect(themes.preference, 'dark');
    expect(themes.mode, ThemeMode.dark);
    await themes.select('light');
    expect(prefs.getString(themePreferenceKey), 'light');
    expect(normalizeTheme('nope'), 'system');
    expect(normalizeTheme(null), 'system');
  });

  testWidgets('appearance follows system, persists and syncs Core profile',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await Servers(box.prefs).select('vibe.blasto.dev');
    final puts = <http.Request>[];
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) => Worker(url,
            token: 'session',
            client: MockClient((r) async {
              if (r.url.path == '/api/profile/theme' && r.method == 'PUT') {
                puts.add(r);
                return http.Response(r.body, 200);
              }
              if (r.url.path == '/api/profile/theme') {
                return http.Response('{"theme_preference":"light"}', 200);
              }
              return http.Response('{"ok":true}', 200);
            }))));
    await t.pumpAndSettle();
    expect(box.prefs.getString(themePreferenceKey), 'light');
    expect(Theme.of(t.element(find.byType(Scaffold))).scaffoldBackgroundColor,
        const Color(0xFFFAF8F5));
    await openSettings(t);
    await t.tap(find.text('Dark'));
    await t.pumpAndSettle();
    expect(box.prefs.getString(themePreferenceKey), 'dark');
    expect(jsonDecode(puts.single.body), {'theme_preference': 'dark'});
    expect(Theme.of(t.element(find.byType(Scaffold))).scaffoldBackgroundColor,
        const Color(0xFF1A1B1E));
  });

  testWidgets('missing profile theme keeps the local system default', (t) async {
    SharedPreferences.setMockInitialValues({});
    final box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await Servers(box.prefs).offline(true);
    await t.pumpWidget(VibeApp(box, () async => null));
    await t.pumpAndSettle();
    expect(ThemeController(box.prefs).preference, 'system');
    await openSettings(t);
    expect(find.text('System'), findsOneWidget);
  });
}

import 'dart:convert';
import 'dart:io';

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

const legacy = [
  '1f1e1d',
  'f7f6f2',
  '282725',
  'fffefa',
  'ad4828',
  'f29a75',
  '5b5c53',
  'a9a79d',
  '3a3936',
  'd9d9cf',
  'fff1e6',
  '2e2521',
  '3b3835',
  'e4e1d8',
];

void main() {
  test('locked 06 light and 03 dark tokens', () {
    final light = palette(false);
    final dark = palette(true);
    expect(light.scaffoldBackgroundColor, const Color(0xFFF8F7FC));
    expect(light.cardColor, const Color(0xFFFFFFFF));
    expect(light.colorScheme.primary, const Color(0xFF7C3AED));
    expect(light.colorScheme.onPrimary, const Color(0xFFFFFFFF));
    expect(light.colorScheme.onSurface, const Color(0xFF161529));
    expect(dark.scaffoldBackgroundColor, const Color(0xFF141318));
    expect(dark.cardColor, const Color(0xFF1E1D24));
    expect(dark.colorScheme.primary, const Color(0xFFFF785A));
    expect(dark.colorScheme.onPrimary, const Color(0xFF141318));
    expect(dark.colorScheme.onSurface, const Color(0xFFF6F5FA));
    expect(BlastoTokens.brightness(false).sunken, const Color(0xFFF0EEF9));
    expect(BlastoTokens.brightness(false).muted, const Color(0xFF5B587A));
    expect(BlastoTokens.brightness(false).line, const Color(0xFFE3E0F2));
    expect(BlastoTokens.brightness(false).lineStrong, const Color(0xFFCDC8E8));
    expect(BlastoTokens.brightness(false).accentHover, const Color(0xFF6C23EB));
    expect(BlastoTokens.brightness(false).accentSoft, const Color(0xFFF3ECFF));
    expect(BlastoTokens.brightness(true).sunken, const Color(0xFF1B1A22));
    expect(BlastoTokens.brightness(true).raised, const Color(0xFF262530));
    expect(BlastoTokens.brightness(true).muted, const Color(0xFFA4A1B5));
    expect(BlastoTokens.brightness(true).accentHover, const Color(0xFFFF896E));
    expect(
        light.filledButtonTheme.style?.minimumSize?.resolve({}),
        const Size(minTouchTarget, minTouchTarget));
    expect(
        (light.filledButtonTheme.style?.shape?.resolve({})
                as RoundedRectangleBorder)
            .borderRadius,
        BorderRadius.circular(buttonRadius));
    expect(
        light.inputDecorationTheme.border,
        isA<OutlineInputBorder>().having(
            (b) => b.borderRadius, 'radius', BorderRadius.circular(inputRadius)));
    expect(toneFor('passed'), StatusTone.success);
    expect(toneFor('queued'), StatusTone.queued);
    expect(toneFor('failed'), StatusTone.danger);
    expect(BlastoTokens.brightness(false).status(StatusTone.success).text,
        const Color(0xFF0B7D72));
    expect(BlastoTokens.brightness(true).status(StatusTone.queued).base,
        const Color(0xFFC084FC));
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
        const Color(0xFFF8F7FC));
    await t.tap(find.byIcon(Icons.settings_outlined));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Light'));
    await t.tap(find.text('Light'));
    await t.pumpAndSettle();
    await t.tap(find.text('Dark').last);
    await t.pumpAndSettle();
    expect(box.prefs.getString(themePreferenceKey), 'dark');
    expect(jsonDecode(puts.single.body), {'theme_preference': 'dark'});
    expect(Theme.of(t.element(find.byType(Scaffold))).scaffoldBackgroundColor,
        const Color(0xFF141318));
  });

  testWidgets('missing profile theme keeps the local system default', (t) async {
    SharedPreferences.setMockInitialValues({});
    final box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await Servers(box.prefs).offline(true);
    await t.pumpWidget(VibeApp(box, () async => null));
    await t.pumpAndSettle();
    expect(ThemeController(box.prefs).preference, 'system');
    await t.tap(find.byIcon(Icons.settings_outlined));
    await t.pumpAndSettle();
    expect(find.text('System'), findsOneWidget);
  });
}

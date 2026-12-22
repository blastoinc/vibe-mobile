import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_app/core/i18n/date_time_format.dart';
import 'package:vibe_app/core/i18n/languages.dart';
import 'package:vibe_app/core/i18n/locale_controller.dart';
import 'package:vibe_app/l10n/app_localizations.dart';
import 'package:vibe_app/server.dart';

Map<String, dynamic> catalog(String language) {
  final data = jsonDecode(File('lib/l10n/app_$language.arb').readAsStringSync())
      as Map<String, dynamic>;
  expect(data['@@locale'], language);
  return data;
}

List<String> placeholders(String message) =>
    RegExp(r'\{\{?\s*([a-zA-Z_]\w*)\s*(?:\}\}?|,)')
        .allMatches(message)
        .map((m) => m[1]!)
        .toList()
      ..sort();

Iterable<File> get sources =>
    Directory('lib').listSync(recursive: true).whereType<File>().where((f) =>
        f.path.endsWith('.dart') &&
        !f.path.contains('/l10n/app_localizations'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeDates);

  test('complete bilingual ARBs, including every referenced message', () {
    final en = catalog('en'), es = catalog('es');
    expect(
        AppLocalizations.supportedLocales, const [Locale('en'), Locale('es')]);
    expect(en.keys.toSet(), es.keys.toSet());
    expect(placeholders('{{first}} {second}'), ['first', 'second']);
    for (final key in en.keys.where((key) => !key.startsWith('@'))) {
      for (final data in [en, es]) {
        final message = data[key] as String;
        expect(message.trim(), isNotEmpty, reason: key);
        final metadata = data['@$key']?['placeholders'] as Map?;
        expect(
            placeholders(message).toSet(), metadata?.keys.toSet() ?? <String>{},
            reason: key);
      }
      expect(placeholders(en[key]), placeholders(es[key]), reason: key);
      expect(en['@$key']?['placeholders'], es['@$key']?['placeholders'],
          reason: key);
    }
    final refs = RegExp(r'\b(?:strings|AppLocalizations\.of\(\w+\)!?)\.(\w+)');
    for (final file in sources) {
      for (final match in refs.allMatches(file.readAsStringSync())) {
        if (match[1] == 'localeName') continue;
        for (final data in [en, es]) {
          expect(data.containsKey(match[1]), isTrue,
              reason: '${file.path}: ${match[1]}');
        }
      }
    }
  });

  test('UI uses shared dates and localized labels', () {
    final forbidden = RegExp(
        r'''\bDateFormat\b|toLocale(?:Date|Time)?String\s*\(\s*['"]en[-_]US|'''
        r'''['"](?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?|Mon(?:day)?|Tue(?:sday)?|Wed(?:nesday)?|Thu(?:rsday)?|Fri(?:day)?|Sat(?:urday)?|Sun(?:day)?|AM|PM)['"]|'''
        r'''(?:\bText\(|\b(?:labelText|tooltip|hintText):)\s*['"][A-Za-z]''');
    for (final file in sources) {
      if (file.path.endsWith('/core/i18n/date_time_format.dart')) continue;
      expect(forbidden.allMatches(file.readAsStringSync()).map((m) => m[0]),
          isEmpty,
          reason: file.path);
    }
  });

  test('primary tags, weighted negotiation and device fallback', () {
    for (final tag in ['es-MX', 'ES', 'es-419', 'es_ES']) {
      expect(normalizeLanguage(tag), 'es');
    }
    expect(normalizeLanguage('en-GB'), 'en');
    expect(normalizeLanguage('de'), isNull);
    expect(languageFromAcceptLanguage('fr, en;q=0.2, es-MX;q=0.8'), 'es');
    expect(languageFromAcceptLanguage('es;q=0.5,en;q=0.5'), 'es');
    expect(languageFromAcceptLanguage('es;q=0,en;q=bad,*'), isNull);
    expect(resolveLanguage(preference: 'en', header: 'es'), 'en');
    expect(resolveLanguage(devices: ['fr', 'es-419']), 'es');
    expect(resolveLanguage(devices: ['fr']), 'en');
  });

  test('US and Spain dates and clocks, including zone-free inputs', () {
    expect(intlLocales, {'en': 'en-US', 'es': 'es-ES'});
    final date = DateTime.utc(2025, 12, 31, 17, 04);
    expect(formatDate(date, 'en', numeric: true), '12/31/2025');
    expect(formatDate(date, 'es', numeric: true), '31/12/2025');
    expect(formatDateOnly('2025-12-31', 'es-MX'), contains('31 dic'));
    expect(formatWallTime('17:04', 'es'), '17:04');
    expect(formatTime(date, 'en'), matches(RegExp(r'5:04\s*PM')));
    expect(formatDateTime(date, 'en'), contains('Dec 31, 2025 at'));
    expect(formatDateTime(date, 'es'), contains('a las 17:04'));
    expect(formatDateTime(date, 'fr'), formatDateTime(date, 'en'));
  });

  test('elapsed and relative times use translated units', () async {
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    final es = await AppLocalizations.delegate.load(const Locale('es'));
    final now = DateTime.utc(2025);
    final past = now.subtract(const Duration(minutes: 2));
    expect(formatRelativeTime(past, en, now: now), '2m ago');
    expect(formatRelativeTime(past, es, now: now), 'hace 2 min');
    expect(formatPipelineDuration('2m 14s', es), '2 min 14 s');
  });

  test('optional authenticated preference sync and legacy fallback', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = LocaleController(prefs);
    addTearDown(controller.dispose);
    final calls = <http.Request>[];
    final worker = Worker('https://vibe.blasto.dev', token: 'session',
        client: MockClient((r) async {
      calls.add(r);
      return calls.length == 1
          ? http.Response('{"locale":"es-MX"}', 200)
          : http.Response('', 404);
    }));
    await controller.attach(worker);
    expect(controller.language, 'es');
    expect(worker.language, 'es');
    await controller.select('en');
    expect(calls.last.url.path, '/api/preferences');
    expect(calls.last.headers['Authorization'], 'Bearer session');
    expect(calls.last.headers['Accept-Language'], 'en');
    expect(jsonDecode(calls.last.body),
        {'locale': 'en', 'preferred_language': 'en'});
    await controller.attach(worker);
    expect(controller.preference, 'en');
    await controller.select(null);
    expect(controller.preference, isNull);
    expect(prefs.getString(LocaleController.key), 'system');
  });
}

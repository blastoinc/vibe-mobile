import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/car_voice.dart';
import 'package:vibe_mobile/core/i18n/locale_controller.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';

import 'coding_chat_test.dart' show FakeCoding, origin;
import 'domain_test.dart' show FakePush;
import 'helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = CarVoiceBridge.channel;
  late SharedPreferences prefs;
  late List<MethodCall> calls;

  Future<Object?> inbound(String method, [Json? args]) async {
    final bytes = await messenger.handlePlatformMessage(channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, args)), null);
    return bytes == null ? null : channel.codec.decodeEnvelope(bytes);
  }

  CarVoiceController create({Worker? worker}) {
    final controller = CarVoiceController(
        prefs, () => Project('p', 'Blasto Bots'), worker: worker);
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'templates' => 'Android Auto',
        'listen' => 'Estado del proyecto.',
        _ => 'ok',
      };
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('customer iOS builds omit the CarPlay scene', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(plist, isNot(contains('CPTemplateApplicationSceneSessionRoleApplication')));
    expect(plist, isNot(contains('CarPlaySceneDelegate')));
    expect(File('ios/Runner/CarPlaySceneDelegate.swift').existsSync(), isFalse);
  });

  test('limits sentences and characters without splitting emoji', () {
    expect(drivingReply(' Done.\n  Ready? More!'), 'Done. Ready?');
    expect(drivingReply('¿Listo? ¡Sí! Más.'), '¿Listo? ¡Sí!');
    expect(drivingReply('x' * 220), hasLength(220));
    expect(drivingReply('x' * 221), hasLength(220));
    expect(drivingReply('${'x' * 218}🚗🚗'), '${'x' * 218}…');
  });

  test('voice follows the app language until explicitly selected', () async {
    final locales = LocaleController(prefs);
    addTearDown(locales.dispose);
    await locales.select('es');
    final c = CarVoiceController(prefs, () => Project('root', ''),
        locales: locales);
    addTearDown(c.dispose);
    expect(c.templates['locale'], 'es');
    expect(await c.run('status'), 'Sin conexión. Mi proyecto tiene 0 archivos');
    await locales.select('en');
    expect(await c.run('status'), 'Offline. My project has 0 assets');
    await c.language('es');
    await locales.select('es');
    await locales.select('en');
    expect(c.templates['locale'], 'es');
    expect(c.title, 'Voz y modo coche');
  });

  for (final source in ['carPlay', 'androidAuto', 'siri']) {
    test('$source receives bilingual templates and routes every command', () async {
      final controller = create();
      for (final locale in ['en', 'es']) {
        await controller.language(locale);
        final data = await inbound('getTemplates', {'source': source}) as Map;
        expect(data['locale'], locale);
        final rows = (data['items'] as List).cast<Map>();
        expect(rows.map((row) => row['id']),
            ['status', 'capture', 'question', 'summary']);
        for (final row in rows) {
          final id = row['id'];
          expect(row['title'], CarCommand.values.byName(id).label(locale));
          final answer = await inbound('voiceCommand', {
            'source': source,
            'command': row['title'],
            if (id == 'capture') 'idea': 'Blasto Pulse',
          }) as String;
          expect(answer, startsWith(locale == 'es' ? 'Sin conexión.' : 'Offline.'));
          if (id == 'summary') expect(answer, contains('Blasto Pulse'));
          expect(controller.state, CarVoiceState.idle);
        }
      }
      final spoken = calls.where((call) => call.method == 'speak');
      expect(spoken.length, source == 'siri' ? 0 : 8);
      if (source != 'siri') expect(spoken.last.arguments['locale'], 'es');
    });
  }

  test('recognition, Worker request, playback and overlapping commands', () async {
    final pending = Completer<http.Response>();
    final request = Completer<http.Request>();
    final api = Worker('https://vibe.blasto.dev', token: 'abc',
        client: MockClient((r) {
      request.complete(r);
      return pending.future;
    }));
    final c = create(worker: api);
    await c.language('es');
    final states = <CarVoiceState>[];
    c.addListener(() => states.add(c.state));
    final answer = c.run('listen');
    final sent = await request.future;
    expect(sent.url.path, '/api/chat');
    expect(sent.headers['authorization'], 'Bearer abc');
    final data = jsonDecode(sent.body) as Map;
    expect(data['projectId'], 'p');
    expect(data['message'], contains('Estado del proyecto'));
    expect(await c.run('summary'), 'Espere un momento.');
    pending.complete(http.Response('{"reply":"Uno. Dos. Tres."}', 200));
    expect(await answer, 'Uno. Dos.');
    expect(states, [
      CarVoiceState.listening,
      CarVoiceState.thinking,
      CarVoiceState.speaking,
      CarVoiceState.idle,
    ]);
    expect(calls.last.arguments['text'], 'Uno. Dos.');
  });

  test('unreachable Worker preserves dictated idea and muted readout', () async {
    final c = create(worker: Worker('https://vibe.blasto.dev',
        client: MockClient((_) async => throw http.ClientException('offline'))));
    await c.readAloud(false);
    expect(await c.run('capture'), contains('saved'));
    expect(c.lastIdea, 'Estado del proyecto.');
    expect(calls.last.arguments['text'], 'What is your app idea?');
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
    expect(prefs.getBool('car.read'), isFalse);
  });

  test('bad channel arguments, unknown commands and denied recognition', () async {
    final c = create();
    await expectLater(inbound('voiceCommand', {'command': 1}),
        throwsA(isA<PlatformException>()));
    expect(await inbound('unknown'), isNull);
    expect(await c.run('delete'), contains('unavailable'));
    expect(c.state, CarVoiceState.error);
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'denied');
    });
    await c.language('es');
    expect(c.platform, isNull);
    expect(await c.run('capture'), contains('No se pudo'));
    expect(c.lastIdea, isNull);
    expect(c.state, CarVoiceState.error);
  });

  test('restores preferences and falls back on an empty Worker reply', () async {
    await prefs.setString('car.locale', 'es');
    await prefs.setBool('car.read', false);
    final api = Worker('https://vibe.blasto.dev',
        client: MockClient((_) async => http.Response('{"reply":""}', 200)));
    final c = create(worker: api);
    expect(c.locale, 'es');
    expect(c.autoRead, isFalse);
    expect(await c.run('status'), contains('Sin conexión. Blasto Bots'));
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
  });

  test('live microphone prevents a second recording', () async {
    final c = CarVoiceController(prefs, () => Project('p', 'Blasto Bots'),
        microphoneBusy: () => true);
    addTearDown(c.dispose);
    expect(await c.run('listen'), contains('conversation'));
    expect(c.state, CarVoiceState.error);
    expect(calls.where((call) => call.method == 'listen'), isEmpty);
  });

  testWidgets('Settings opens voice controls, persists Spanish and tests a prompt',
      (tester) async {
    await prefs.setBool('demo', true);
    await tester.pumpWidget(VibeApp(Inbox(prefs, FakePush()), () async => null));
    await tester.pumpAndSettle();

    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await openSettings(tester, more: true);
    await tap(find.text('Voice & Car Mode'));
    expect(find.text('Android Auto'), findsOneWidget);
    await tap(find.text('Auto-read replies'));
    await tap(find.text('Spanish'));
    expect(prefs.getString('car.locale'), 'es');
    expect(prefs.getBool('car.read'), isFalse);
    expect(find.text('Voz y modo coche'), findsOneWidget);
    await tap(find.text('Diga un comando'));
    expect(find.textContaining('Sin conexión.'), findsOneWidget);
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
    await tap(find.text('Leer siguiente pregunta'));
    expect(find.textContaining('¿Quién usará'), findsOneWidget);
  });

  for (final language in ['en', 'es']) {
    testWidgets('commands keep to the project until someone chooses in $language',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final strings = lookupAppLocalizations(Locale(language));
      final server = FakeCoding()
        ..listing = true
        ..jobs['a'] = {
          'task_id': 'a',
          'title': 'Task a',
          'status': 'completed',
          'report': 'Answer a'
        }
        ..answers['chat'] = ({'reply': 'Ready.'}, 200);
      await prefs.setString('active', origin);
      await prefs.setString('preferred_language', language);
      await tester.pumpWidget(VibeApp(
          Inbox(prefs, FakePush()), () async => null,
          factory: (url) => Worker(url,
              token: 'session', client: MockClient(server.call))));
      await tester.pumpAndSettle();
      List<Object?> asked() => [
            for (final call in server.calls)
              if (call.url.path == '/api/chat')
                (jsonDecode(call.body) as Json)['projectId']
          ];
      List<String> ideas() => [
            for (final key in prefs.getKeys())
              if (key.startsWith('car.idea:')) key.split(':').last
          ];
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Future<Object?> capture(String idea) async {
        Object? answer;
        unawaited(inbound('voiceCommand', {'command': 'capture', 'idea': idea})
            .then((value) => answer = value));
        await tester.pumpAndSettle();
        return answer;
      }

      // The app opened the session on its own.
      expect(find.text('Answer a'), findsOneWidget);
      expect(await capture('One'), 'Ready.');
      expect(asked(), ['root']);
      expect(ideas(), ['root']);

      // Other pages are no choice of a session.
      await openSettings(tester, more: true);
      await tap(find.text(strings.carTitle));
      expect(find.text('One'), findsOneWidget);
      await tap(find.text(strings.carStatus));
      expect(find.text('Ready.'), findsOneWidget);
      expect(asked(), ['root', 'root']);

      await goBack(tester);
      await goBack(tester);
      await openSessions(tester);
      await tap(find.widgetWithText(ListTile, 'Task a'));
      expect(await capture('Two'), 'Ready.');
      expect(asked(), ['root', 'root', 'a']);
      expect(ideas(), unorderedEquals(['root', 'a']));
    });
  }
}

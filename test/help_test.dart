import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/core/i18n/date_time_format.dart';
import 'package:vibe_mobile/help.dart';
import 'package:vibe_mobile/help_docs.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/markdown.dart';
import 'package:vibe_mobile/server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppLocalizations en, es;
  setUpAll(() async {
    await initializeDates();
    en = await AppLocalizations.delegate.load(const Locale('en'));
    es = await AppLocalizations.delegate.load(const Locale('es'));
  });

  test('both snapshots resolve the same six citation IDs', () {
    for (final strings in [en, es]) {
      final docs = frozenDocs(strings);
      expect(docs.map((d) => d.id),
          ['start', 'core', 'planning', 'git', 'apps', 'support']);
      for (final doc in docs) {
        expect([doc.title, doc.summary, doc.body, doc.category, doc.keywords],
            everyElement(isNotEmpty));
      }
    }
    expect(searchDocs(frozenDocs(es), 'sincronizacion').first.id, 'apps');
    expect(offlineAnswer(es, 'proveedor').content,
        contains('Verifique su correo en Blasto Vibe.'));
    expect(searchDocs(frozenDocs(en), 'pull request').first.id, 'git');
    expect(searchDocs(frozenDocs(en), 'archive').first.id, 'start');
    expect(searchDocs(frozenDocs(es), 'archivar').first.id, 'start');
    expect(searchDocs(frozenDocs(en), 'schedule').first.id, 'planning');
    expect(searchDocs(frozenDocs(es), 'programacion').first.id, 'planning');
    expect(frozenDocs(en)[2].body, contains('daily or weekly'));
    expect(frozenDocs(es)[2].body, contains('diaria o semanal'));
    expect(frozenDocs(en).first.body, contains('Open Archived to restore'));
    expect(frozenDocs(es).first.body, contains('Abra Archivadas para restaurar'));
    expect(frozenDocs(en)[3].body,
        contains('the earlier pull requests stay linked in the session'));
    expect(frozenDocs(es)[3].body,
        contains('las solicitudes de cambios anteriores siguen enlazadas'));
    for (final strings in [en, es]) {
      expect(frozenDocs(strings).firstWhere((d) => d.id == 'apps').body,
          contains('https://github.com/blastoinc/vibe-desktop/releases/latest'));
    }
    expect(HelpMessage('x' * 4001).content.length, helpLimit);
  });

  test('authenticated mobile requests and matching release responses', () async {
    final calls = <http.Request>[];
    final worker = Worker('https://vibe.blasto.dev', token: 'session',
        client: MockClient((request) async {
      calls.add(request);
      return http.Response.bytes(utf8.encode(jsonEncode(
          request.method == 'GET'
              ? {
                  'app_version': helpRelease,
                  'language': 'es',
                  'articles': [{'id': 'core', 'summary': 'Conexión'}]
                }
              : {
                  'answer': 'Respuesta',
                  'citations': [
                    {'id': 'core', 'title': 'IA', 'category': 'Ajustes'},
                    {'id': 'unknown'}
                  ],
                  'ai_configured': true,
                  'provider': 'provider',
                  'model': 'model',
                  'extra': true
                })), 200);
    }))..language = 'es';
    final docs = await worker.helpDocs(es);
    expect(docs[1].summary, 'Conexión');
    expect(docs[1].body, es.helpCoreBody);
    expect(calls.first.url.path, '/api/help/docs');
    expect(calls.first.url.queryParameters, {'lang': 'es'});
    final reply = await worker.askHelp(es,
        List.generate(25, (i) => HelpMessage('Pregunta $i')));
    final call = calls.last;
    expect(call.method, 'POST');
    expect(call.url.path, '/api/help/ask');
    expect(call.headers['Authorization'], 'Bearer session');
    final body = jsonDecode(call.body);
    expect(body['language'], 'es');
    expect(body['page'], 'help');
    expect(body['platform'], 'mobile');
    expect(body['messages'], hasLength(24));
    expect(body['messages'].last, {'role': 'user', 'content': 'Pregunta 24'});
    expect(reply.content, 'Respuesta');
    expect(reply.aiConfigured, isTrue);
    expect(reply.provider, 'provider');
    expect(reply.model, 'model');
    expect(reply.citations.single, (id: 'core', title: 'IA', category: 'Ajustes'));
  });

  test('a matching release keeps the guides about phone screens', () async {
    for (final strings in [en, es]) {
      final worker = Worker('https://vibe.blasto.dev',
          client: MockClient((request) async => http.Response(
              jsonEncode({
                'app_version': helpRelease,
                'language': strings.localeName,
                'articles': [
                  for (final doc in frozenDocs(strings))
                    {'id': doc.id, 'title': 'Web', 'body': 'Web guide'}
                ]
              }),
              200)));
      final docs = await worker.helpDocs(strings);
      expect(docs, hasLength(6));
      expect([
        for (final doc in docs)
          if (doc.body == 'Web guide') doc.id
      ], ['core', 'git']);
      expect(docs.first.title, strings.helpStartTitle);
      expect(docs.first.body, strings.helpStartBody);
    }
  });

  test('legacy, mismatched and unreachable services retain local help', () async {
    for (final status in [404, 200, 0]) {
      final worker = Worker('https://vibe.blasto.dev',
          client: MockClient((request) async {
        if (status == 0) throw http.ClientException('offline');
        return http.Response(
            '{"app_version":"other","articles":[{"id":"core","body":"old"}]}',
            status);
      }));
      expect((await worker.helpDocs(en))[1].body, en.helpCoreBody);
      final answer = await worker.askHelp(en, [HelpMessage('AI provider')]);
      expect(answer.local, isTrue);
      expect(answer.citations.first.id, 'core');
      expect(answer.content, contains(en.helpCoreBody.split('\n').first));
    }
  });

  for (final lang in ['en', 'es']) {
    testWidgets('search and follow offline citations in $lang', (tester) async {
      final strings = lang == 'es' ? es : en;
      Widget app(Worker? worker) => MaterialApp(
          locale: Locale(lang),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: HelpScreen(worker));
      await tester.pumpWidget(app(null));
      await tester.pumpAndSettle();
      expect(find.text(strings.helpOpen), findsOneWidget);
      expect(
          find.text(
              '${strings.helpVersion} · ${formatDateOnly('2026-12-28', lang)}'),
          findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'github');
      await tester.pumpAndSettle();
      expect(find.text(strings.helpGitTitle), findsOneWidget);
      expect(find.text(strings.helpStartTitle), findsNothing);
      await tester.tap(find.text(strings.helpAssistant));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Core');
      await tester.tap(find.byTooltip(strings.send));
      await tester.pumpAndSettle();
      expect(find.text(strings.helpLocal), findsOneWidget);
      await tester.tap(find.text(strings.helpCoreTitle));
      await tester.pumpAndSettle();
      expect(find.byType(HelpArticleScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(Worker('https://vibe.blasto.dev',
          token: 'different',
          client: MockClient((_) async => http.Response('', 404)))));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.helpAssistant));
      await tester.pumpAndSettle();
      expect(find.text(strings.helpIntro), findsOneWidget);
      expect(find.text(strings.helpLocal), findsNothing);
    });
  }

  testWidgets('Help assistant replies render Markdown and questions stay plain',
      (tester) async {
    final worker = Worker('https://vibe.blasto.dev',
        token: 'session',
        client: MockClient((request) async {
          if (request.url.path.contains('/help/docs')) {
            return http.Response(
                '{"app_version":"$helpRelease","language":"en","articles":[]}',
                200);
          }
          return http.Response(
              '{"answer":"# Title\\n\\nUse **Core** and [docs](https://blasto.dev).","citations":[],"ai_configured":true,"language":"en"}',
              200);
        }));
    await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HelpScreen(worker)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.helpAssistant));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '**not bold**');
    await tester.tap(find.byTooltip(en.send));
    await tester.pumpAndSettle();
    expect(find.byType(MarkdownView), findsOneWidget);
    expect(find.text('Title'), findsOneWidget);
    expect(find.textContaining('Core'), findsWidgets);
    expect(find.textContaining('docs'), findsOneWidget);
    expect(find.text('**not bold**'), findsOneWidget);
    expect(find.text('# Title'), findsNothing);
  });
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/features.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/theme.dart' show StatusPill;

import 'domain_test.dart' show FakePush;

const origin = 'https://vibe.blasto.dev';
const repo = 'blastoinc/vibe';
const endpoint = '/api/coding/repository-status';

void main() {
  test('only explicit scan results enable repository actions', () {
    expect(RepositoryStatus.read({'spec_status': 'present'}),
        RepositoryStatus.specOnly);
    expect(
        RepositoryStatus.read({
          'spec_status': 'present',
          'blasto_status': 'present',
          'spec': 'spec/custom.blastospec',
          'extra': true,
        }),
        RepositoryStatus.blastoAndSpec);
    expect(RepositoryStatus.read({'spec_status': 'missing'}),
        RepositoryStatus.missing);
    expect(
        RepositoryStatus.read(
            {'spec_status': 'missing', 'blasto_status': 'present'}),
        RepositoryStatus.blastoOnly);
    for (final value in [null, 'unknown', 'partial', false]) {
      expect(
          RepositoryStatus.read({
            'spec_status': value,
            'blasto_status': 'present',
            'action': 'ignored',
          }),
          RepositoryStatus.unknown);
    }
    expect(RepositoryStatus.read({}), RepositoryStatus.unknown);
  });

  test('authenticated scan encodes project and repository separately', () async {
    late http.Request request;
    final worker = Worker(origin, token: 'session', client: MockClient((r) async {
      request = r;
      return http.Response('{"spec_status":"present"}', 200);
    }));
    expect(await worker.repositoryStatus('plan & build', repo),
        RepositoryStatus.specOnly);
    expect(request.method, 'GET');
    expect(request.url.origin, origin);
    expect(request.url.path, endpoint);
    expect(request.url.queryParameters, {'project': 'plan & build', 'repo': repo});
    expect(request.headers['Authorization'], 'Bearer session');
  });

  test('old, unavailable and malformed responses default to unknown', () async {
    for (final response in [
      http.Response('', 404),
      http.Response('', 503),
      http.Response('{}', 200),
      http.Response('invalid', 200),
      null,
    ]) {
      final worker = Worker(origin, client: MockClient((_) async {
        if (response == null) throw http.ClientException('offline');
        return response;
      }));
      expect(await worker.repositoryStatus('root', repo),
          RepositoryStatus.unknown);
    }
  });

  Future<List<http.Request>> launch(WidgetTester tester, String status,
      {String language = 'en',
      bool bound = true,
      bool demo = false,
      bool enabled = true}) async {
    final project = Project('root', '',
        binding: bound ? const RepoBinding(VcsProvider.github, repo) : null);
    SharedPreferences.setMockInitialValues({
      'active': origin,
      'demo': demo,
      'preferred_language': language,
      'tree:${demo ? 'demo' : origin}': jsonEncode(project),
    });
    final inbox = Inbox(await SharedPreferences.getInstance(), FakePush());
    final calls = <http.Request>[];
    final client = MockClient((request) async {
      if (request.url.path == endpoint) {
        calls.add(request);
        return http.Response(
            jsonEncode({'spec_status': status, 'blasto_status': 'present'}),
            200);
      }
      return http.Response('{}', 200);
    });
    await tester.pumpWidget(VibeApp(inbox, () async => null,
        factory: (url) => Worker(url, token: 'session', client: client),
        features: {if (enabled) Feature.blastoSpec}));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('claude/haiku'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(language == 'es' ? 'Código' : 'Code'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('claude/sonnet').last);
    await tester.pumpAndSettle();
    return calls;
  }

  for (final language in ['en', 'es']) {
    for (final status in ['missing', 'present']) {
      testWidgets('$language Code prefill for $status preserves the draft',
          (tester) async {
        final calls = await launch(tester, status, language: language);
        final strings = await AppLocalizations.delegate.load(Locale(language));
        final generate = status == 'missing';
        final label = generate
            ? strings.blastoSpecMissing
            : strings.blastoSpecPresent;
        expect(find.widgetWithText(StatusPill, label), findsOneWidget);
        final action = generate ? strings.generateSpec : strings.checkSpec;
        expect(find.text(generate ? strings.checkSpec : strings.generateSpec),
            findsNothing);
        await tester.enterText(find.byType(TextField), 'draft');
        await tester.tap(find.widgetWithText(ActionChip, action));
        await tester.pumpAndSettle();
        final draft = tester.widget<TextField>(find.byType(TextField)).controller!;
        final prompt = generate
            ? strings.generateSpecPrompt(repo)
            : strings.checkSpecPrompt(repo);
        expect(draft.text, '$prompt\n\ndraft');
        expect(prompt, contains(repo));
        if (generate) expect(prompt, contains('spec/service.blastospec'));
        expect(calls.single.url.queryParameters, {'project': 'root', 'repo': repo});
      });
    }
  }

  testWidgets('Code hides the scan and never requests it by default',
      (tester) async {
    final calls = await launch(tester, 'missing', enabled: false);
    expect(calls, isEmpty);
    expect(find.byType(StatusPill), findsNothing);
  });

  for (final mode in ['unknown', 'unbound', 'demo']) {
    testWidgets('Code hides repository controls when $mode', (tester) async {
      final calls = await launch(tester, 'unknown',
          bound: mode != 'unbound', demo: mode == 'demo');
      expect(calls, hasLength(mode == 'unknown' ? 1 : 0));
      expect(find.byType(StatusPill), findsNothing);
      expect(find.text('Generate .blastospec'), findsNothing);
      expect(find.text('Check BlastoSpec coverage'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });
  }
}

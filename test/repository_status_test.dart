import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/domain.dart';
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
      expect(RepositoryStatus.read({'spec_status': value}),
          RepositoryStatus.unknown);
    }
  });

  test('missing and failed scans stay unknown', () async {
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

  Future<List<http.Request>> launch(WidgetTester tester,
      {String language = 'en', bool bound = true, bool demo = false}) async {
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
            jsonEncode({'spec_status': 'missing', 'blasto_status': 'present'}),
            200);
      }
      return http.Response('{}', 200);
    });
    await tester.pumpWidget(VibeApp(inbox, () async => null,
        factory: (url) => Worker(url, token: 'session', client: client)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('claude/haiku'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(language == 'es' ? 'Código' : 'Code'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('claude/sonnet').last);
    await tester.pumpAndSettle();
    return calls;
  }

  for (final language in ['en', 'es']) {
    testWidgets('$language Code hides BlastoSpec status', (tester) async {
      final calls = await launch(tester, language: language);
      expect(calls, isEmpty);
      expect(find.byType(StatusPill), findsNothing);
      expect(find.text('Generate .blastospec'), findsNothing);
      expect(find.text('Check BlastoSpec coverage'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });
  }
}

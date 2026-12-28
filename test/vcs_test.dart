import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/coding.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/source.dart';

const repo = 'blastoinc/vibe';

Json github(int number, String title, {bool draft = false}) => {
      'number': number,
      'title': title,
      'state': 'open',
      'draft': draft,
      'head': {'ref': 'branch-$number', 'sha': 'abcdef0123456789'},
      'base': {'ref': 'main'},
      'extra': 1
    };

void main() {
  final calls = <http.Request>[];
  late List<Json> pulls;
  late (Object, int) merge;
  late (Object, int)? failure;
  Completer<void>? hold;
  late Worker worker;
  setUp(() {
    calls.clear();
    pulls = [github(7, 'Update labels'), github(8, 'Not yet', draft: true)];
    merge = ({'merged': true}, 200);
    failure = null;
    hold = null;
    worker = Worker('https://vibe.blasto.dev', token: 'session',
        client: MockClient((r) async {
      calls.add(r);
      final (body, status) = r.method == 'POST' ? merge : failure ?? (pulls, 200);
      await hold?.future;
      if (r.method == 'POST' && body is Json && body['merged'] == true) {
        pulls.removeWhere((pull) => pull['number'] == 7);
      }
      return http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
  });

  Future<AppLocalizations> show(WidgetTester t, String language,
      {bool demo = false,
      RepoBinding? binding = const RepoBinding(VcsProvider.github, repo),
      List<Uri>? opened}) async {
    await t.pumpWidget(MaterialApp(
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: SourceView(
                worker: demo ? null : worker,
                binding: binding,
                onBind: (_) {},
                onOpen: (page) => opened?.add(page)))));
    await t.pumpAndSettle();
    return AppLocalizations.delegate.load(Locale(language));
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Iterable<http.Request> merges() => calls.where((r) => r.method == 'POST');

  test('bindings survive nested edits and old trees load unbound', () {
    final root = Project.read(jsonDecode(jsonEncode(Project('r', 'Root'))));
    expect(root.binding, isNull);
    final tree = root
        .bind('r', const RepoBinding(VcsProvider.github, 'blastoinc/core'))
        .add('r', child: Project('a', 'Child'))
        .bind(
            'a',
            const RepoBinding(VcsProvider.origin, 'blastoinc/bots',
                defaultBranch: 'dev'))
        .add('a', child: Project('b', 'B'))
        .remove('b');
    final saved = Project.read(jsonDecode(jsonEncode(tree)));
    expect(saved.binding!.repo, 'blastoinc/core');
    expect(saved.find('a').binding!.toJson(), {
      'provider': 'origin',
      'repo': 'blastoinc/bots',
      'defaultBranch': 'dev'
    });
    expect(
        () => root.bind('r', const RepoBinding(VcsProvider.github, '../repo')),
        throwsArgumentError);
  });

  test('pull requests come from the coding routes of Vibe', () async {
    final [open, draft] = await worker.openPulls(repo);
    expect(calls.single.method, 'GET');
    expect(calls.single.url.path, '/api/coding/github/pulls');
    expect(calls.single.url.queryParameters,
        {'project': 'default', 'repo': repo});
    expect(calls.single.headers['Authorization'], 'Bearer session');
    expect((open.number, open.title, open.branch, open.base, open.ready),
        (7, 'Update labels', 'branch-7', 'main', true));
    expect(draft.ready, isFalse);

    // Missing fields get defaults and are never ready to merge.
    final bare = PullRequest.list([
      {'number': 1},
      {'number': 2, 'state': 'closed'},
      {'title': 'No number'},
      'text'
    ]).single;
    expect((bare.number, bare.title, bare.ready), (1, '', false));
    expect(() => PullRequest.list({'pulls': []}), throwsFormatException);
  });

  for (final language in ['en', 'es']) {
    group(language, () {
      testWidgets('a merge needs a confirmation and takes the shown commit',
          (t) async {
        final opened = <Uri>[];
        final strings = await show(t, language, opened: opened);
        expect(find.text(strings.pullOpen), findsOneWidget);
        expect(find.text(strings.draft), findsOneWidget);
        expect(find.text('branch-7 → main'), findsOneWidget);
        final button = find.widgetWithText(FilledButton, strings.merge);
        expect(t.widget<FilledButton>(button.last).onPressed, isNull);
        await tap(t, find.text('#7 Update labels'));
        expect('${opened.single}', 'https://github.com/$repo/pull/7');

        await tap(t, button.first);
        expect(find.text(strings.confirmMergePull(repo, '7', 'abcdef01')),
            findsOneWidget);
        await tap(t, find.text(strings.cancel));
        expect(merges(), isEmpty);
        await tap(t, button.first);
        await tap(
            t,
            find.descendant(
                of: find.byType(AlertDialog),
                matching: find.text(strings.merge)));
        expect(merges().single.url.path, '/api/coding/github/pulls/merge');
        expect(jsonDecode(merges().single.body), {
          'repo': repo,
          'number': 7,
          'sha': 'abcdef0123456789',
          'strategy': 'squash'
        });
        expect(find.text('#7 Update labels'), findsNothing);
        expect(find.text('#8 Not yet'), findsOneWidget);
      });

      testWidgets('a merge without a confirmation is not reported as done',
          (t) async {
        final strings = await show(t, language);
        for (final (answer, text) in <((Object, int), String)>[
          (({'merged': false}, 200), strings.pullUnconfirmed),
          (
            ({'ok': false, 'code': 'conflict', 'error': 'Changed'}, 409),
            'Changed'
          ),
          (({'ok': false}, 500), strings.requestFailed)
        ]) {
          merge = answer;
          await tap(t, find.widgetWithText(FilledButton, strings.merge).first);
          await tap(
              t,
              find.descendant(
                  of: find.byType(AlertDialog),
                  matching: find.text(strings.merge)));
          expect(find.text(text), findsOneWidget);
          expect(find.text('#7 Update labels'), findsOneWidget);
        }
        await tap(t, find.byTooltip(strings.refresh));
        expect(find.text(strings.requestFailed), findsNothing);
      });

      testWidgets('the list stays while it is read again', (t) async {
        final strings = await show(t, language);
        final wait = hold = Completer<void>();
        pulls = [github(9, 'Newest')];
        await t.tap(find.byTooltip(strings.refresh));
        await t.pump();
        expect(find.text('#7 Update labels'), findsOneWidget);
        final button = find.widgetWithText(FilledButton, strings.merge).first;
        expect(t.widget<FilledButton>(button).onPressed, isNull);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        await t.pump(const Duration(milliseconds: 200));
        await t.pump();
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        wait.complete();
        await t.pumpAndSettle();
        expect(find.text('#7 Update labels'), findsNothing);
        expect(find.text('#9 Newest'), findsOneWidget);
        expect(t.widget<FilledButton>(button).onPressed, isNotNull);
      });

      testWidgets('an empty list and a refused one say so', (t) async {
        pulls = [];
        final strings = await show(t, language);
        expect(find.text(strings.noPulls), findsOneWidget);
        for (final (answer, text) in <((Object, int), String)>[
          (
            ({'ok': false, 'code': 'forbidden', 'error': 'No'}, 403),
            strings.pullsNoAccess
          ),
          (
            ({'code': 'core_not_connected', 'error': 'No Core'}, 503),
            'No Core'
          ),
          (({'pulls': []}, 200), strings.loadError)
        ]) {
          failure = answer;
          await tap(t, find.byTooltip(strings.refresh));
          expect(find.text(text), findsOneWidget);
          expect(find.text(strings.noPulls), findsNothing);
        }
      });

      testWidgets('Demo merges its own example', (t) async {
        final strings = await show(t, language, demo: true, binding: null);
        expect(find.text('#42 ${strings.navigation}'), findsOneWidget);
        await tap(t, find.widgetWithText(FilledButton, strings.merge).first);
        await tap(
            t,
            find.descendant(
                of: find.byType(AlertDialog),
                matching: find.text(strings.merge)));
        expect(find.text('#42 ${strings.navigation}'), findsNothing);
        expect(find.text('#43 ${strings.search}'), findsOneWidget);
        expect(calls, isEmpty);
      });

      testWidgets('without a repository there is nothing to load', (t) async {
        final strings = await show(t, language, binding: null);
        expect(find.text(strings.connectRepo), findsOneWidget);
        expect(calls, isEmpty);
        await show(t, language,
            binding: const RepoBinding(VcsProvider.origin, repo));
        expect(find.text(strings.pullsGithubOnly), findsOneWidget);
        expect(calls, isEmpty);
      });
    });
  }
}

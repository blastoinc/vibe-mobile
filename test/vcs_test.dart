import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/source.dart';
import 'package:vibe_mobile/vcs.dart';

const ready = {
  'number': 7,
  'title': 'Update labels',
  'branch': 'labels',
  'checks': 'passed',
  'checksSummary': '2/2',
  'status': 'open',
  'mergeable': true,
  'conflicts': false,
  'comments': ['Jo: Nice work']
};

void main() {
  final calls = <http.Request>[];
  late Worker worker;
  setUp(() {
    calls.clear();
    worker = Worker('https://vibe.blasto.dev', token: 'session',
        client: MockClient((r) async {
      calls.add(r);
      if (r.method == 'POST') return http.Response('', 204);
      return http.Response(
          jsonEncode({
            'pipelines': [
              {
                'id': 12,
                'name': 'Tests',
                'branch': 'main',
                'commit': 'abc',
                'duration': '1m',
                'status': 'passed'
              }
            ],
            'pulls': [
              ready,
              {...ready, 'number': 8, 'status': 'draft'}
            ]
          }),
          200);
    }));
  });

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

  test('unified authenticated routes for all providers', () async {
    expect(VcsProvider.values.map((v) => v.label),
        ['GitHub', 'Bitbucket', 'Origin (Cursor/Grok)']);
    for (final v in VcsProvider.values) {
      calls.clear();
      final api = VcsClient(worker, RepoBinding(v, 'blastoinc/vibe'));
      final run = (await api.pipelines()).single;
      await api.rerun(run.id);
      final pull = (await api.pullRequests()).first;
      await api.review(pull.number, ReviewAction.requestChanges, 'Fix');
      await api.merge(pull, MergeMethod.rebase);
      final path = '/api/vcs/${v.name}/repos/blastoinc/vibe';
      expect(calls.map((r) => '${r.method} ${r.url.path}'), [
        'GET $path/pipelines',
        'POST $path/pipelines/12/rerun',
        'GET $path/pulls',
        'POST $path/pulls/7/comments',
        'POST $path/pulls/7/merge'
      ]);
      expect(calls.every((r) => r.headers['Authorization'] == 'Bearer session'),
          isTrue);
      expect(jsonDecode(calls[3].body),
          {'action': 'requestChanges', 'body': 'Fix'});
      expect(jsonDecode(calls.last.body), {'method': 'rebase'});
    }
  });

  test('blocked merges never reach the Worker', () async {
    final api = VcsClient(
        worker, const RepoBinding(VcsProvider.bitbucket, 'blastoinc/core'));
    for (final change in [
      {'status': 'draft'},
      {'status': 'merged'},
      {'checks': 'failed'},
      {'checks': 'running'},
      {'mergeable': false},
      {'conflicts': true},
      {'checks': null}
    ]) {
      final p = PullRequest.read({...ready, ...change});
      expect(p.ready, isFalse);
      await expectLater(api.merge(p, MergeMethod.merge), throwsStateError);
    }
    expect(calls, isEmpty);
  });

  testWidgets('review, cancel and explicitly confirm a squash merge',
      (t) async {
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: SourceView(
                worker: worker,
                binding:
                    const RepoBinding(VcsProvider.origin, 'blastoinc/bots'),
                onBind: (_) {}))));
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('Pull requests');
    expect(find.text('open'), findsOneWidget);
    expect(find.text('draft'), findsOneWidget);
    expect(find.textContaining('labels → main'), findsNWidgets(2));
    expect(find.textContaining('Checks: passed · 2/2'), findsNWidgets(2));
    expect(
        t
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Merge').last)
            .onPressed,
        isNull);
    await tap('Comments (1)');
    expect(find.text('Jo: Nice work'), findsOneWidget);
    await tap('Review');
    await t.enterText(find.byType(TextField), 'Looks good');
    await tap('Submit');
    expect(calls.where((r) => r.url.path.endsWith('/comments')), hasLength(1));
    final merges = calls.where((r) => r.url.path.endsWith('/merge'));
    await tap('Merge');
    for (final label in [
      'Merge #7?',
      'Origin (Cursor/Grok)',
      'blastoinc/bots',
      'Update labels',
      'Checks: passed · 2/2'
    ]) {
      expect(
          find.descendant(
              of: find.byType(AlertDialog), matching: find.text(label)),
          findsOneWidget);
    }
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('Merge method')),
        findsNothing);
    expect(merges, isEmpty);
    await tap('Cancel');
    expect(merges, isEmpty);
    await tap('Merge');
    expect(merges, isEmpty);
    await tap('Confirm merge');
    expect(jsonDecode(merges.single.body), {'method': 'squash'});
  });
}

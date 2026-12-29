import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/coding.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

const origin = 'https://vibe.blasto.dev';

void main() {
  test('coding jobs ignore unknown fields and default missing archive state',
      () {
    final job = CodingJob.read({
      'task_id': 'job-1',
      'title': 'Fix taps',
      'extra': true,
    });
    expect(job.id, 'job-1');
    expect(job.title, 'Fix taps');
    expect(job.archived, isFalse);
    expect(
        CodingJob.read({'id': 'job-2', 'archived_at': '2026-12-25T00:00:00Z'})
            .archived,
        isTrue);
    expect(job.turns, isEmpty);
    final reply = CodingJob.read({
      'task_id': 'job-3',
      'title': 'Lets do A',
      'chat_jobs': ['job-1', 'job-3'],
      'chat_title': 'Fix taps',
    }).archive(null);
    expect(reply.title, 'Fix taps');
    expect(reply.turns, ['job-1', 'job-3']);
    expect(codingJobsFrom({}), isEmpty);
    final root = Project.read({
      'id': 'root',
      'name': '',
      'subprojects': [
        {'id': 'a', 'name': 'Fix taps', 'archived_at': '2026-12-25T00:00:00Z'}
      ]
    });
    expect(root.find('a').archived, isTrue);
    expect(root.archive('a', null).find('a').archived, isFalse);
    expect(
        Project.read(jsonDecode(jsonEncode(root.archive('a', 't')))).find('a').archivedAt,
        't');
  });

  test('archive, unarchive and delete use the coding job routes', () async {
    final calls = <http.Request>[];
    final worker = Worker(origin,
        token: 'session',
        client: MockClient((request) async {
          calls.add(request);
          final path = request.url.path;
          if (path.endsWith('/archive')) {
            return http.Response(
                jsonEncode({
                  'job': {'task_id': 'job-1', 'archived_at': '2026-12-25T12:00:00Z'}
                }),
                200);
          }
          if (path.endsWith('/unarchive')) {
            return http.Response(
                jsonEncode({
                  'job': {'task_id': 'job-1', 'archived_at': null}
                }),
                200);
          }
          if (path == '/api/coding/state') {
            return http.Response(
                jsonEncode({
                  'jobs': [
                    {
                      'task_id': 'job-1',
                      'title': 'Fix taps',
                      'status': 'running',
                      'updated_at': '2026-12-26T12:00:00Z'
                    },
                    {
                      'task_id': 'job-2',
                      'title': 'Old session',
                      'archived_at': '2026-12-24T12:00:00Z'
                    }
                  ]
                }),
                200);
          }
          if (path == '/api/coding/jobs/job-2') {
            return http.Response(
                jsonEncode({
                  'task_id': 'job-2',
                  'archived_at': '2026-12-24T12:00:00Z'
                }),
                200);
          }
          return http.Response('{"ok":true}', 200);
        }));

    final listed = await worker.codingState('default');
    expect(listed!.jobs.map((job) => job.id), ['job-1', 'job-2']);
    expect(listed.jobs.map((job) => job.archived), [false, true]);
    expect(listed.jobs.first.status, 'running');
    expect(listed.jobs.first.active, DateTime.utc(2026, 12, 26, 12));
    expect([listed.paused, listed.saved, listed.lost], everyElement(isFalse));
    expect(calls.single.url.path, '/api/coding/state');
    expect(calls.single.url.queryParameters,
        {'project': 'default', 'include_archived': '1'});

    calls.clear();
    final opened = await worker.codingSession('job-2');
    expect(opened!.job.archived, isTrue);
    expect(calls.single.url.path, '/api/coding/jobs/job-2');
    expect(calls.single.url.queryParameters, {'project': 'default'});

    calls.clear();
    await worker.archiveCodingJob('default', 'job-1');
    await worker.unarchiveCodingJob('default', 'job-1');
    await worker.deleteCodingJob('default', 'job-1');
    expect(calls.map((r) => '${r.method} ${r.url.path}'), [
      'POST /api/coding/jobs/job-1/archive',
      'POST /api/coding/jobs/job-1/unarchive',
      'POST /api/coding/jobs/job-1/delete',
    ]);
    for (final call in calls) {
      expect(call.url.queryParameters, {'project': 'default'});
      expect(jsonDecode(call.body), <String, dynamic>{});
    }
  });

  test('state falls back to the saved copy', () async {
    final paths = <String>[];
    final worker = Worker(origin,
        token: 'session',
        client: MockClient((request) async {
          paths.add(request.url.path);
          if (request.url.path == '/api/coding/state') {
            return http.Response('{"error":"offline"}', 503);
          }
          return http.Response(
              jsonEncode({
                'jobs': [
                  {'task_id': 'job-1', 'title': 'Saved'}
                ]
              }),
              200);
        }));
    final state = await worker.codingState('default');
    expect(state!.jobs.single.title, 'Saved');
    expect(state.saved, isTrue);
    expect(state.lost, isFalse);
    expect(paths, ['/api/coding/state', '/api/coding/copy']);
  });

  late Inbox box;
  Future<void> launch(WidgetTester t,
      {bool demo = false,
      Project? project,
      Future<http.Response> Function(http.Request)? respond}) async {
    SharedPreferences.setMockInitialValues({
      if (demo) 'demo': true,
      if (!demo) 'active': origin,
      'tree:${demo ? 'demo' : origin}': jsonEncode(project ??
          Project('root', '', subprojects: [
            Project('a', 'Fix taps'),
            Project('b', 'Pulse import')
          ])),
    });
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) => Worker(url,
            token: 'session',
            client: MockClient((r) async =>
                await respond?.call(r) ?? http.Response('{}', 200)))));
    await t.pumpAndSettle();
  }

  Project tree({bool demo = false}) => Project.read(
      jsonDecode(box.prefs.getString('tree:${demo ? 'demo' : origin}')!));

  Future<void> menu(WidgetTester t, String title, String action) async {
    if (find.byTooltip('Session actions').evaluate().isEmpty) {
      await openSessions(t);
    }
    await t.tap(find.descendant(
        of: find.widgetWithText(ListTile, title),
        matching: find.byTooltip('Session actions')));
    await t.pumpAndSettle();
    await t.tap(find.text(action).last);
    await t.pumpAndSettle();
  }

  testWidgets('archive hides a session and restore brings it back', (t) async {
    final calls = <http.Request>[];
    await launch(t, respond: (r) async {
      calls.add(r);
      if (r.url.path.endsWith('/archive')) {
        return http.Response(
            jsonEncode({
              'job': {'task_id': 'a', 'archived_at': '2026-12-25T12:00:00Z'}
            }),
            200);
      }
      if (r.url.path.endsWith('/unarchive')) {
        return http.Response(
            jsonEncode({
              'job': {'task_id': 'a', 'archived_at': null}
            }),
            200);
      }
      return http.Response('{"jobs":[]}', 200);
    });
    await menu(t, 'Fix taps', 'Archive');
    expect(tree().find('a').archived, isTrue);
    expect(calls.any((r) => r.url.path == '/api/coding/jobs/a/archive'), isTrue);
    if (find.text('Fix taps').evaluate().isNotEmpty &&
        find.text('Archived').evaluate().isEmpty) {
      await openSessions(t);
    }
    expect(find.text('Fix taps'), findsNothing);
    if (find.text('Archived').evaluate().isEmpty) await openSessions(t);
    await t.tap(find.text('Archived'));
    await t.pumpAndSettle();
    if (find.text('Archived').evaluate().isEmpty) await openSessions(t);
    expect(find.text('Fix taps'), findsOneWidget);
    expect(find.text('Pulse import'), findsNothing);
    await t.tap(find.descendant(
        of: find.widgetWithText(ListTile, 'Fix taps'),
        matching: find.byTooltip('Session actions')));
    await t.pumpAndSettle();
    await t.tap(find.text('Restore'));
    await t.pumpAndSettle();
    expect(tree().find('a').archived, isFalse);
    expect(
        calls.any((r) => r.url.path == '/api/coding/jobs/a/unarchive'), isTrue);
  });

  testWidgets('delete asks for confirmation and leaves the open session',
      (t) async {
    await launch(t);
    await openSessions(t);
    await t.tap(find.text('Fix taps'));
    await t.pumpAndSettle();
    await menu(t, 'Fix taps', 'Delete');
    expect(find.text('Delete session'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(tree().all.any((p) => p.id == 'a'), isTrue);
    await menu(t, 'Fix taps', 'Delete');
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(tree().all.any((p) => p.id == 'a'), isFalse);
    expect(find.text('Fix taps'), findsNothing);
    expect(find.text('My project'), findsWidgets);
  });

  testWidgets('demo archive and delete stay on device', (t) async {
    await launch(t, demo: true);
    await menu(t, 'Fix taps', 'Archive');
    expect(tree(demo: true).find('a').archived, isTrue);
    if (find.text('Archived').evaluate().isEmpty) await openSessions(t);
    await t.tap(find.text('Archived'));
    await t.pumpAndSettle();
    await openSessions(t);
    await t.tap(find.descendant(
        of: find.widgetWithText(ListTile, 'Fix taps'),
        matching: find.byTooltip('Session actions')));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(tree(demo: true).all.any((p) => p.id == 'a'), isFalse);
  });

  testWidgets('legacy workers keep local archive and delete after refresh',
      (t) async {
    await launch(t, respond: (r) async {
      if (r.url.path.contains('/archive') ||
          r.url.path.contains('/unarchive') ||
          r.url.path.endsWith('/delete')) {
        return http.Response('{}', 404);
      }
      return http.Response(
          jsonEncode({
            'jobs': [
              {'task_id': 'a', 'title': 'Fix taps'},
              {'task_id': 'b', 'title': 'Pulse import'}
            ]
          }),
          200);
    });
    await menu(t, 'Fix taps', 'Archive');
    expect(tree().find('a').archived, isTrue);
    if (find.text('Archived').evaluate().isEmpty) await openSessions(t);
    await t.tap(find.text('Archived'));
    await t.pumpAndSettle();
    if (find.byTooltip('Session actions').evaluate().isEmpty) {
      await openSessions(t);
    }
    expect(find.text('Fix taps'), findsOneWidget);
    expect(tree().find('a').archived, isTrue);
    if (find.text('Archived').evaluate().isEmpty) await openSessions(t);
    await t.tap(find.text('Archived'));
    await t.pumpAndSettle();
    await menu(t, 'Pulse import', 'Delete');
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(tree().all.any((p) => p.id == 'b'), isFalse);
  });

  testWidgets('deleting the open archived session selects an active session',
      (t) async {
    await launch(t,
        project: Project('root', '', subprojects: [
          Project('a', 'Fix taps', archivedAt: '2026-12-25T12:00:00Z'),
          Project('b', 'Pulse import', archivedAt: '2026-12-25T12:00:00Z')
        ]));
    if (find.text('Archived').evaluate().isEmpty) await openSessions(t);
    await t.tap(find.text('Archived'));
    await t.pumpAndSettle();
    await openSessions(t);
    await t.tap(find.text('Fix taps'));
    await t.pumpAndSettle();
    await menu(t, 'Fix taps', 'Delete');
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(tree().all.any((p) => p.id == 'a'), isFalse);
    expect(find.widgetWithText(AppBar, 'My project'), findsOneWidget);
    expect(find.byTooltip('Send'), findsOneWidget);
  });

  testWidgets('archiving the open session selects another active session',
      (t) async {
    await launch(t);
    await openSessions(t);
    await t.tap(find.text('Fix taps'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Fix taps'), findsOneWidget);
    await menu(t, 'Fix taps', 'Archive');
    expect(find.widgetWithText(AppBar, 'Fix taps'), findsNothing);
    expect(find.byTooltip('Send'), findsOneWidget);
  });
}

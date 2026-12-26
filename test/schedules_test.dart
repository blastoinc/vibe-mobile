import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/core/i18n/date_time_format.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/markdown.dart';
import 'package:vibe_mobile/schedule.dart';
import 'package:vibe_mobile/schedules.dart';
import 'package:vibe_mobile/server.dart';

const capabilities = {
  'capabilities': {'schedules': true, 'schedules_api_version': 'v1'}
};
const run = {
  'run_id': 'r1',
  'schedule_id': 's1',
  'job_id': 'j1',
  'triggered_by': 'schedule',
  'status': 'submitted',
  'started_at': '2026-12-22T17:04:00Z',
};
const report = {...run, 'job_status': 'completed', 'findings': 'Check line 7.'};
const schedule = {
  'id': 's1',
  'name': 'Audit',
  'project': 'default',
  'owner_user_id': 'owner',
  'task': {'prompt': 'Review changes', 'kind': 'research'},
  'source': {'kind': 'vibe', 'vibe_project_id': 'p', 'repo': 'blastoinc/vibe'},
  'trigger': {'kind': 'daily', 'time': '17:04', 'timezone': 'UTC'},
  'status': 'active',
  'next_run_at': '2026-12-23T17:04:00Z',
  'last_run': run,
};

http.Response reply(Json data, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode({'ok': true, 'api_version': 'v1', ...data})),
    status);

Worker worker(http.Response Function(http.Request) handle) {
  final api = Worker('https://vibe.blasto.dev',
      token: 'session',
      userId: 'user',
      workspaceId: 'workspace',
      client: MockClient((r) async => handle(r)));
  addTearDown(api.client.close);
  return api;
}

Future<void> showSchedules(WidgetTester tester, Worker? api,
    {String language = 'en', String project = 'p'}) async {
  await tester.pumpWidget(MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: SchedulesView(api, projectId: project)));
  await tester.pumpAndSettle();
}

Future<void> tap(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeDates);

  test('schedule and run parsing tolerates missing and additive fields', () {
    final item = Schedule.read({...schedule, 'extra': true});
    expect(item.projectId, 'p');
    expect(item.ownerUserId, 'owner');
    expect(item.prompt, 'Review changes');
    expect(item.repo, 'blastoinc/vibe');
    expect(item.nextRunAt, DateTime.utc(2026, 12, 23, 17, 4));
    expect(item.trigger.validTime, isTrue);
    expect(item.lastRun!.status, 'submitted');
    final latest = item.latest(ScheduleRun.list([
      {...report, 'schedule_id': 'other', 'findings': 'Wrong schedule'},
      {...report, 'run_id': 'older', 'findings': 'Old report'},
      report,
    ]))!;
    expect(latest.runId, 'r1');
    expect(latest.jobId, 'j1');
    expect(latest.triggeredBy, 'schedule');
    expect(latest.jobStatus, 'completed');
    expect(latest.startedAt, DateTime.utc(2026, 12, 22, 17, 4));
    expect(latest.findings, 'Check line 7.');
    expect(item.latest([]), item.lastRun);
    final partial = Schedule.read({'task': 'Prompt', 'next_run_at': 'invalid'});
    expect(partial.prompt, 'Prompt');
    expect(partial.nextRunAt, isNull);
    expect(partial.lastRun, isNull);
    expect(ScheduleRun.read({'error': 'denied'}).findings, isEmpty);
    expect(ScheduleTrigger.read({'every_minutes': 5}).seconds, 300);
    expect(ScheduleTrigger.read({'every_seconds': 90}).seconds, 90);
    expect(
        ScheduleTrigger.read({
          'kind': 'event',
          'filter': {'branch': 'main'}
        }).filter,
        {'branch': 'main'});
  });

  test('authenticated schedule routes, query encoding and payloads', () async {
    final calls = <http.Request>[];
    const id = 's/1';
    const project = 'p/1';
    final api = worker((r) {
      calls.add(r);
      if (r.url.path == '/api/capabilities') return reply(capabilities);
      if (r.method == 'DELETE') return reply({'deleted': true, 'id': id});
      if (r.method == 'GET') {
        return reply({
          'schedules': [schedule],
          'runs': [report],
          'next_offset': 20
        });
      }
      return reply({
        'schedule': {
          ...schedule,
          'id': id,
          'status': r.url.path.endsWith('/pause') ? 'paused' : 'active'
        },
        'run': {...run, 'schedule_id': id},
      }, r.url.path.endsWith('/schedules') ? 201 : 200);
    })
      ..language = 'es';
    expect(await api.supportsSchedules(), isTrue);
    expect(
        (await api.listSchedules(projectId: project, status: 'active'))
            .single
            .name,
        'Audit');
    final overview = await api.projectSchedules(project);
    expect(overview.schedules.single.latest(overview.runs)!.findings,
        'Check line 7.');
    final input = {
      'task': {'kind': 'plan', 'prompt': 'Plan changes'},
      'trigger': {'kind': 'interval', 'every_minutes': 15},
    };
    expect((await api.createSchedule(project, input)).id, id);
    await api.dailyBugReview(project);
    await api.updateSchedule(project, id, {'name': 'Updated'});
    expect((await api.pauseSchedule(project, id)).paused, isTrue);
    expect((await api.resumeSchedule(project, id)).paused, isFalse);
    expect((await api.runSchedule(project, id)).run.runId, 'r1');
    final history = await api.scheduleRuns(project, id, offset: 10);
    expect(history.nextOffset, 20);
    expect(history.runs.single.findings, 'Check line 7.');
    await api.deleteSchedule(project, id);
    for (final r in calls) {
      expect(r.headers['Authorization'], 'Bearer session');
      expect(r.headers['Accept-Language'], 'es');
      expect(r.headers['X-Blasto-User-Id'], 'user');
      expect(r.headers['X-Blasto-Workspace-Id'], 'workspace');
    }
    const path = '/api/projects/p%2F1/schedules';
    expect(
        calls.map((r) =>
            '${r.method} ${r.url.toString().substring(api.origin.length)}'),
        [
          'GET /api/capabilities',
          'GET /api/schedules?project_id=p%2F1&status=active',
          'GET $path',
          'POST $path',
          'POST $path',
          'PATCH $path/s%2F1',
          'POST $path/s%2F1/pause',
          'POST $path/s%2F1/resume',
          'POST $path/s%2F1/run',
          'GET $path/s%2F1/runs?offset=10',
          'DELETE $path/s%2F1',
        ]);
    expect(jsonDecode(calls[3].body), input);
    expect(jsonDecode(calls[4].body), {'preset': 'daily_bug_review'});
    expect(jsonDecode(calls[5].body), {'name': 'Updated'});
  });

  test('declined or unconfirmed writes never report success', () async {
    final api = worker((r) => reply({'ok': r.method == 'DELETE'}));
    await expectLater(api.createSchedule('p', {}), throwsFormatException);
    await expectLater(api.deleteSchedule('p', 's1'), throwsFormatException);
  });

  for (final language in ['en', 'es']) {
    testWidgets('localized overview, findings and history in $language',
        (t) async {
      final strings = await AppLocalizations.delegate.load(Locale(language));
      final api = worker((r) {
        switch (r.url.path) {
          case '/api/capabilities':
            return reply(capabilities);
          case '/api/projects':
            return reply({
              'projects': [
                {'id': 'p', 'name': 'Mobile', 'role': 'viewer'}
              ]
            });
          case '/api/projects/p/schedules':
            return reply({
              'schedules': [schedule],
              'runs': [report]
            });
          case '/api/projects/p/schedules/s1/runs':
            final first = r.url.queryParameters['offset'] == '0';
            return reply({
              'runs': [
                if (first)
                  report
                else
                  {...report, 'run_id': 'r0', 'findings': 'Earlier report'}
              ],
              'next_offset': first ? 10 : null,
            });
          default:
            throw StateError(r.url.toString());
        }
      });
      await showSchedules(t, api, language: language);
      expect(find.text(strings.schedules), findsOneWidget);
      expect(find.text('Audit'), findsOneWidget);
      expect(find.text(strings.scheduleActive), findsOneWidget);
      expect(
          find.textContaining(strings.scheduleDailyAt(
              formatWallTime('17:04', language), 'UTC')),
          findsOneWidget);
      expect(
          find.text(strings.scheduleNext(formatDateTime(
              DateTime.utc(2026, 12, 23, 17, 4).toLocal(), language))),
          findsOneWidget);
      expect(find.textContaining(strings.scheduleCompleted), findsOneWidget);
      expect(find.text(strings.scheduleFindings), findsOneWidget);
      expect(find.text('Check line 7.'), findsOneWidget);
      expect(find.text(strings.edit), findsNothing);
      expect(find.text(strings.newSchedule), findsNothing);
      await tap(t, strings.runHistory);
      await tap(t, strings.scheduleMore);
      expect(find.text('Earlier report'), findsOneWidget);
      expect(find.text('Check line 7.'), findsOneWidget);
      expect(find.text(strings.scheduleMore), findsNothing);
    });
  }

  testWidgets('schedule findings render Markdown', (t) async {
    final api = worker((r) {
      switch (r.url.path) {
        case '/api/capabilities':
          return reply(capabilities);
        case '/api/projects':
          return reply({
            'projects': [
              {'id': 'p', 'name': 'Mobile', 'role': 'viewer'}
            ]
          });
        case '/api/projects/p/schedules':
          return reply({
            'schedules': [schedule],
            'runs': [
              {
                ...report,
                'findings':
                    '## Report\n\n- **Bug** on line 7\n\n| File | Line |\n| --- | --- |\n| app.dart | 7 |'
              }
            ]
          });
        default:
          throw StateError(r.url.toString());
      }
    });
    await showSchedules(t, api);
    expect(find.byType(MarkdownView), findsOneWidget);
    expect(find.text('Report'), findsOneWidget);
    expect(find.textContaining('Bug'), findsOneWidget);
    expect(find.text('app.dart'), findsOneWidget);
    expect(find.text('## Report'), findsNothing);
  });

  testWidgets(
      'editor, one-tap preset, run, pause, resume and confirmed deletion',
      (t) async {
    final writes = <http.Request>[];
    var paused = false;
    var deleted = false;
    final api = worker((r) {
      if (r.url.path == '/api/capabilities') return reply(capabilities);
      if (r.url.path == '/api/projects') {
        return reply({
          'projects': [
            {
              'id': 'p',
              'name': 'Mobile',
              'role': 'editor',
              'repo': 'blastoinc/vibe'
            }
          ]
        });
      }
      if (r.method == 'GET') {
        return reply({
          'schedules': [
            if (!deleted) {...schedule, 'status': paused ? 'paused' : 'active'}
          ]
        });
      }
      writes.add(r);
      if (r.method == 'DELETE') {
        deleted = true;
        return reply({'deleted': true, 'id': 's1'});
      }
      paused = r.url.path.endsWith('/pause');
      return reply({'schedule': schedule, 'run': run});
    });
    await showSchedules(t, api);
    await tap(t, 'Daily bug review');
    expect(jsonDecode(writes.single.body), {'preset': 'daily_bug_review'});
    await tap(t, 'New schedule');
    await t.enterText(find.byType(TextFormField).at(0), 'New task');
    await t.enterText(find.byType(TextFormField).at(1), 'Review the code');
    await tap(t, 'Save');
    expect(jsonDecode(writes.last.body)['trigger']['kind'], 'daily');
    await tap(t, 'Edit');
    await t.enterText(find.byType(TextFormField).first, 'Renamed');
    await tap(t, 'Save');
    expect(writes.last.method, 'PATCH');
    final patch = jsonDecode(writes.last.body) as Json;
    expect(patch['name'], 'Renamed');
    expect(patch.containsKey('trigger'), isFalse);
    await tap(t, 'Run now');
    expect(writes.last.url.path, endsWith('/run'));
    await tap(t, 'Pause');
    expect(find.text('Paused'), findsOneWidget);
    await tap(t, 'Resume');
    expect(writes.last.url.path, endsWith('/resume'));
    await tap(t, 'Delete');
    await tap(t, 'Cancel');
    expect(deleted, isFalse);
    await tap(t, 'Delete');
    await tap(t, 'Delete');
    expect(find.text('No schedules for this project yet.'), findsOneWidget);
  });

  testWidgets('editing an interval schedule keeps the current trigger',
      (t) async {
    final writes = <http.Request>[];
    final interval = {
      ...schedule,
      'trigger': {'kind': 'interval', 'every_minutes': 60}
    };
    final api = worker((r) {
      if (r.url.path == '/api/capabilities') return reply(capabilities);
      if (r.url.path == '/api/projects') {
        return reply({
          'projects': [
            {
              'id': 'p',
              'name': 'Mobile',
              'role': 'editor',
              'repo': 'blastoinc/vibe'
            }
          ]
        });
      }
      if (r.method == 'GET') {
        return reply({
          'schedules': [interval]
        });
      }
      writes.add(r);
      return reply({'schedule': interval, 'run': run});
    });
    await showSchedules(t, api);
    expect(find.textContaining('Every 60 min'), findsOneWidget);
    await tap(t, 'Edit');
    expect(find.text('Every 60 min'), findsOneWidget);
    expect(find.text('Choose Daily or Weekly to change this schedule.'),
        findsOneWidget);
    await t.enterText(find.byType(TextFormField).first, 'Renamed');
    await tap(t, 'Save');
    expect(writes.last.method, 'PATCH');
    expect((jsonDecode(writes.last.body) as Json).containsKey('trigger'), isFalse);
  });

  testWidgets(
      'a device-only project requires selection and a missing repo is requested',
      (t) async {
    final calls = <http.Request>[];
    final api = worker((r) {
      calls.add(r);
      if (r.url.path == '/api/capabilities') return reply(capabilities);
      if (r.url.path == '/api/projects') {
        return reply({
          'projects': [
            {'id': 'server', 'name': 'Web', 'role': 'admin'}
          ]
        });
      }
      return r.method == 'GET'
          ? reply({'schedules': [], 'runs': []})
          : reply({'schedule': schedule}, 201);
    });
    await showSchedules(t, api, project: 'device');
    expect(calls, hasLength(2));
    expect(find.text('New schedule'), findsNothing);
    await tap(t, 'Select a project');
    await tap(t, 'Web');
    expect(calls.last.url.path, '/api/projects/server/schedules');
    await tap(t, 'Daily bug review');
    await tap(t, 'Create');
    expect(find.text('Enter owner/repo'), findsOneWidget);
    await t.enterText(find.byType(TextFormField), 'blastoinc/vibe');
    await tap(t, 'Create');
    final create = calls.singleWhere((r) => r.method == 'POST');
    expect(create.url.path, '/api/projects/server/schedules');
    expect(jsonDecode(create.body),
        {'preset': 'daily_bug_review', 'repo': 'blastoinc/vibe'});
  });

  testWidgets('offline and incompatible servers cannot dispatch tasks',
      (t) async {
    await showSchedules(t, null);
    expect(
        find.text('Connect to a server to manage schedules.'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    final paths = <String>[];
    await showSchedules(t, worker((r) {
      paths.add(r.url.path);
      return reply({
        'capabilities': {'schedules': true, 'schedules_api_version': 'v2'}
      });
    }));
    expect(paths, ['/api/capabilities']);
    expect(
        find.text('This server does not support schedules.'), findsOneWidget);
    expect(find.text('New schedule'), findsNothing);
  });
}

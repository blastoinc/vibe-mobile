import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:vibe_mobile/access.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/attachments.dart';
import 'package:vibe_mobile/coding.dart';
import 'package:vibe_mobile/coding_view.dart';
import 'package:vibe_mobile/core/i18n/date_time_format.dart';
import 'package:vibe_mobile/core_sso.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/sessions.dart';

import 'coding_chat_test.dart' show FakeCoding, origin;
import 'domain_test.dart' show FakePush;
import 'helpers.dart';

const policy = {
  'policy': {
    'max_attachments_per_message': 2,
    'max_total_bytes': 12 * 1048576,
    'categories': {
      'document': {
        'max_bytes': 10 * 1048576,
        'types': [
          {
            'extensions': ['.pdf']
          }
        ]
      },
      'archive': {
        'max_bytes': 5 * 1048576,
        'types': [
          {
            'extensions': ['.tar.gz']
          }
        ]
      }
    },
    'blocked_extensions': ['.exe']
  }
};

void main() {
  late FakeCoding server;
  late Inbox box;
  late List<Uri> opened, outside;
  late bool opens;
  late Map<String, List<int>> saved;
  late Map<String, AppLocalizations> catalogs;

  setUpAll(() async {
    await initializeDates();
    catalogs = {
      for (final language in ['en', 'es'])
        language: await AppLocalizations.delegate.load(Locale(language))
    };
  });
  setUp(() {
    server = FakeCoding()..listing = true;
    opened = [];
    outside = [];
    opens = true;
    saved = {};
  });

  Worker connect() {
    final worker =
        Worker(origin, token: 'session', client: MockClient(server.call));
    addTearDown(worker.client.close);
    return worker;
  }

  // An open session that runs shows a spinner, so it never settles. The drawer
  // needs more than 400 ms to close when animations are off.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> launch(WidgetTester t,
      {String language = 'en',
      Project? project,
      Asset? file,
      CoreSession? core,
      double height = 844}) async {
    t.view.physicalSize = Size(390, height);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    // The ring of a running session stands still, so that frames settle.
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    SharedPreferences.setMockInitialValues({
      'active': origin,
      'preferred_language': language,
      if (project != null) 'tree:$origin': jsonEncode(project),
    });
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(box, () async => file,
        factory: (url) => Worker(url,
            token: 'session', core: core, client: MockClient(server.call)),
        browse: (page) async {
          opened.add(page);
          return true;
        },
        openLink: (page) async {
          outside.add(page);
          return opens;
        },
        save: (name, bytes) async => saved[name] = bytes));
    await settle(t);
  }

  Project tree() =>
      Project.read(jsonDecode(box.prefs.getString('tree:$origin')!));

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> openList(WidgetTester t) async {
    await t.tap(find.byIcon(Icons.menu));
    await settle(t);
  }

  /// The latest session is open already.
  Future<void> open(WidgetTester t, String title) async {
    if (find.widgetWithText(AppBar, title).evaluate().isNotEmpty) return;
    await openList(t);
    await t.tap(find.text(title));
    await settle(t);
  }

  Json body(String path) => jsonDecode(server.to('POST', path).last.body);

  test('sessions read files, failed turns, pull requests and reviews', () {
    final session = CodingSession.read({
      'id': 'core',
      'task_id': 'b',
      'status': 'waiting',
      'chat_history': [
        {
          'task_id': 'a',
          'messages': ['One', ''],
          'attachments': [
            [
              {'id': 'f', 'name': 'plan.pdf'},
              {'id': 1}
            ]
          ],
          'error': 'Worker lost'
        },
        {
          'task_id': 'b',
          'status': 'interrupted',
          'messages': ['Two']
        }
      ],
      'chat_messages': ['Three'],
      'chat_queue': [
        {'id': 'q', 'text': 'Four', 'failed': true}
      ],
      'review': {'version': 0},
      'pr_error': 'denied',
    });
    expect(session.history.first.messages.single.files.single.name, 'plan.pdf');
    expect(session.history.first.error, 'Worker lost');
    expect(session.steering, isTrue);
    expect(session.queue.single.failed, isTrue);
    expect(session.version, 0);
    expect(session.pullFailed, isTrue);
    expect(session.pull, isNull);

    final Json pull = {
      'id': 'core',
      'task_id': 'b',
      'status': 'review',
      'pr_url': 'https://github.com/blastoinc/vibe/pull/7',
      'pr_head': 'abc'
    };
    expect(CodingSession.read(pull).mergeHead, 'abc');
    expect(CodingSession.read(pull).pull!.repo, 'blastoinc/vibe');
    expect(CodingSession.read(pull).pull!.number, 7);
    for (final change in [
      {'merge_status': 'merged'},
      {'status': 'running'},
      {'pr_unlinked': true},
      {'kind': 'plan'},
      {'pr_head': null}
    ]) {
      expect(CodingSession.read({...pull, ...change}).mergeHead, '',
          reason: '$change');
    }
    expect(
        CodingSession.read({
          ...pull,
          'review': {'version': 1, 'cleared': true}
        }).version,
        isNull);
  });

  test('a session lists its pull requests once with their status', () {
    String url(int number) => 'https://github.com/blastoinc/vibe/pull/$number';
    List<(int, String)> read(Json job) => [
          for (final pull in SessionPull.list(job)) (pull.number, pull.status)
        ];
    expect(
        read({
          'pr_url': url(1),
          'merge_status': 'merged',
          'prs': [
            {'url': url(2), 'mergeable': false},
            url(1),
            {'url': 'https://example.com/blastoinc/vibe/pull/3'}
          ]
        }),
        [(1, 'merged'), (2, 'conflict')]);
    // The newest turn may not know the status yet. The list does.
    final Json later = {
      'id': 'core',
      'status': 'review',
      'pr_url': url(1),
      'pr_head': 'abc',
      'prs': [
        {'url': url(1), 'title': 'Shop', 'merge_status': 'merged'}
      ]
    };
    expect(read(later), [(1, 'merged')]);
    expect(read({...later, 'merge_status': 'conflict'}), [(1, 'conflict')]);
    expect(SessionPull.list(later).single.title, 'Shop');
    expect(CodingSession.read(later).pull!.status, 'merged');
    expect(CodingSession.read(later).mergeHead, '');
    expect(read({'pr_url': url(3), 'pr_unlinked': true}), isEmpty);
    for (final (pull, status) in <(Json, String)>[
      ({}, 'open'),
      ({'merged': true, 'mergeable': false}, 'merged'),
      ({'state': 'closed'}, 'closed'),
      ({'state': 'closed', 'archived': true}, 'archived'),
      ({'mergeable_state': 'dirty'}, 'conflict'),
      ({'merge_status': 'conflict'}, 'conflict'),
      ({'status': 'weird'}, '')
    ]) {
      expect(
          read({
            'prs': [
              {'url': url(4), ...pull}
            ]
          }),
          [(4, status)]);
    }
    // A turn without its own opens the latest of the earlier ones.
    int? linked(Json job) => CodingSession.read({
          'task_id': 'b',
          'prs': [url(1), url(2)],
          ...job
        }).pull?.number;
    expect(linked({}), 2);
    expect(linked({'pr_url': url(1)}), 1);
    expect(linked({'prs': null}), isNull);
    // Only the pull request of the job itself can be merged here.
    expect(
        CodingSession.read({
          'id': 'core',
          'task_id': 'a',
          'status': 'review',
          'pr_head': 'abc',
          'prs': [url(5)]
        }).mergeHead,
        '');
  });

  test('links open in the default browser, over HTTPS only', () async {
    final tried = <(String, LaunchMode)>[];
    Future<bool> launch(Uri url,
        {LaunchMode mode = LaunchMode.platformDefault}) async {
      tried.add((url.path, mode));
      if (url.path == '/none') throw PlatformException(code: 'none');
      return url.path != '/refused';
    }

    Future<bool> open(String url) =>
        openOutside(Uri.parse(url), launch: launch);
    expect(await open('https://github.com/pull'), isTrue);
    expect(await open('https://github.com/refused'), isFalse);
    expect(await open('https://github.com/none'), isFalse);
    expect(await open('http://github.com/pull'), isFalse);
    expect(await open('blasto-vibe://auth/callback'), isFalse);
    expect(tried, [
      for (final path in ['/pull', '/refused', '/none'])
        (path, LaunchMode.externalApplication)
    ]);
  });

  test('only turns that can still move are read again', () {
    for (final (status, failed, live) in [
      ('running', true, true),
      ('review', false, true),
      ('review', true, false),
      ('paused', false, false),
      ('blocked', false, false),
    ]) {
      expect(
          CodingSession.read({
            'task_id': 'a',
            'status': status,
            'chat_queue': [
              {'id': 'q', 'text': 'Next', 'failed': failed}
            ]
          }).live,
          live,
          reason: '$status $failed');
    }
  });

  test('actions use the same routes as the web', () async {
    final worker = connect();
    final session = CodingSession.read({
      'id': 'core',
      'task_id': 'a',
      'status': 'review',
      'review': {'version': 3},
      'pr_url': 'https://github.com/blastoinc/vibe/pull/7',
      'pr_head': 'abc'
    });
    server.jobs['a'] = {'task_id': 'a'};
    server.answers['coding/github/pulls/merge'] = ({'merged': true}, 200);
    await worker.controlSession('a', SessionAction.pause);
    await worker.controlSession('a', SessionAction.stop);
    await worker.controlSession('a', SessionAction.resume);
    await worker.steerQueued('a', 'q');
    await worker.resumeWork();
    await worker.approve(session);
    expect(await worker.mergePull('blastoinc/vibe', 7, 'abc'), isTrue);
    server.answers['coding/github/pulls/merge'] = ({'queued': true}, 200);
    expect(await worker.mergePull('blastoinc/vibe', 7, 'abc'), isFalse);
    expect([
      for (final call in server.calls.take(7))
        '${call.method} ${call.url.path.substring(12)} ${call.body}'
    ], [
      'POST jobs/a/pause {}',
      'POST jobs/a/stop {}',
      'POST jobs/a/resume {}',
      'POST jobs/a/messages/q/steer {}',
      'POST control {"action":"resume"}',
      'POST review {"action":"approve","items":[{"task_id":"a","version":3}]}',
      'POST github/pulls/merge {"repo":"blastoinc/vibe","number":7,"sha":"abc","strategy":"squash"}',
    ]);
    for (final call in server.calls) {
      expect(call.url.queryParameters, {'project': 'default'});
    }
  });

  test('a session comes from its copy while Blasto Core is unreachable',
      () async {
    final worker = connect();
    server.answers['coding/jobs/a'] =
        ({'code': 'core_unavailable', 'error': 'Offline'}, 503);
    server.answers['coding/copy'] = ({
      'job': {'task_id': 'a', 'report': 'Saved'}
    }, 200);
    expect((await worker.codingSession('a'))!.turn.reply, 'Saved');
    expect(server.calls.last.url.queryParameters,
        {'project': 'default', 'job': 'a'});
    server.answers['coding/copy'] = (<String, Object>{}, 404);
    await expectLater(
        worker.codingSession('a'),
        throwsA(isA<WorkerError>()
            .having((error) => error.reason, 'reason', 'Offline')));
  });

  test('a second try of files without words does not fail', () async {
    server.submitStatus = 409;
    server.jobs['a'] = {
      'task_id': 'a',
      'chat_messages': ['plan.pdf']
    };
    expect(await connect().startSession('a', '', files: ['f']), 'a');
    expect(body('tasks/submit')['attachment_ids'], ['f']);
  });

  for (final language in ['en', 'es']) {
    group(language, () {
      late AppLocalizations strings;
      setUp(() => strings = catalogs[language]!);

      test('failed turns tell what to do about it', () {
        for (final (error, text) in [
          (
            'Could not get blastoinc/vibe from GitHub: not found',
            strings.jobFailedGithub('blastoinc/vibe')
          ),
          (
            'No se pudo obtener blastoinc/vibe de GitHub',
            strings.jobFailedGithub('blastoinc/vibe')
          ),
          ("The AI provider isn't signed in here", strings.jobFailedSignIn),
          (
            'La sesión del proveedor de IA caducó',
            strings.jobFailedSignIn
          ),
          ('timed out after 1800s', strings.jobFailedTime(30)),
          ('timed out after 5s', strings.jobFailedTime(1)),
          ('timed out after 1800s: secret', strings.jobFailed),
          ('exit 1', strings.jobFailed),
        ]) {
          expect(failureText(strings, error), text);
        }
      });

      test('files are checked against the policy of the server', () {
        final rules = AttachmentPolicy.read(policy)!;
        expect(AttachmentPolicy.read({}), isNull);
        Asset file(String name, [int size = 1]) =>
            Asset(name, name, '/$name', size, '');
        for (final (files, problem) in [
          ([file('a.PDF'), file('b.tar.gz')], null),
          ([file('a.exe')], 'a.exe · ${strings.fileBlocked}'),
          ([file('a.xyz')], 'a.xyz · ${strings.fileType}'),
          ([file('a')], 'a · ${strings.fileType}'),
          ([file('a.pdf', 0)], 'a.pdf · ${strings.fileEmpty}'),
          (
            [file('a.tar.gz', 5 * 1048576 + 1)],
            'a.tar.gz · ${strings.fileTooLarge('5')}'
          ),
          (
            [file('a.pdf', 9 * 1048576), file('b.pdf', 9 * 1048576)],
            strings.fileTotal('12')
          ),
          (
            [file('a.pdf'), file('b.pdf'), file('c.pdf')],
            strings.fileCount('2')
          ),
        ]) {
          expect(rules.problem(strings, files), problem);
        }
      });

      testWidgets('sessions show their state, latest activity first',
          (t) async {
        server.jobs.addAll({
          for (final (id, status, stamp) in [
            ('done', 'completed', '2026-12-20T10:00:00Z'),
            ('asks', 'needs_human', '2026-12-22T10:00:00Z'),
            ('works', 'running', '2026-12-24T10:00:00Z'),
            ('failed', 'blocked', '2026-12-21T10:00:00Z'),
          ])
            id: {
              'task_id': id,
              'title': 'Task $id',
              'status': status,
              'updated_at': stamp
            },
          'gone': {
            'task_id': 'gone',
            'title': 'In the trash',
            'review': {'trashed': true}
          }
        });
        await launch(t, language: language);
        await openList(t);
        final titles = [
          for (final tile in t.widgetList<ListTile>(find.descendant(
              of: find.byType(Drawer), matching: find.byType(ListTile))))
            tile.title! as Text
        ];
        expect(titles.map((title) => title.data), [
          strings.newSession,
          strings.archived,
          'Task works',
          'Task asks',
          'Task failed',
          'Task done',
          strings.myProject,
          strings.settings
        ]);
        expect(titles[2].semanticsLabel, 'Task works, ${strings.working}');
        expect(titles[4].semanticsLabel, 'Task failed, ${strings.jobBlocked}');
        expect([
          for (final dot in t.widgetList<StatusDot>(find.byType(StatusDot)))
            dot.status
        ], ['running', 'needs_human', 'blocked', 'completed', '']);
        expect(
            find.descendant(
                of: find.byType(StatusDot),
                matching: find.byType(CircularProgressIndicator)),
            findsOneWidget);
      });

      testWidgets('paused work can start again', (t) async {
        server.paused = true;
        await launch(t, language: language);
        expect(find.text(strings.queuePaused), findsOneWidget);
        server.paused = false;
        await tap(t, find.text(strings.start));
        expect(body('control'), {'action': 'resume'});
        expect(find.text(strings.queuePaused), findsNothing);
      });

      testWidgets('a saved copy says so and when it was saved', (t) async {
        const stamp = '2026-12-24T10:00:00Z';
        server.answers['coding/state'] =
            ({'code': 'core_unavailable', 'error': 'Offline'}, 503);
        server.answers['coding/copy'] = ({
          'jobs': [
            {'task_id': 'a', 'title': 'Fix taps'}
          ],
          'synced_at': stamp
        }, 200);
        await launch(t, language: language);
        expect(
            find.text(strings.offlineSince(
                formatDateTime(DateTime.parse(stamp).toLocal(), language))),
            findsOneWidget);
        expect(find.text(strings.start), findsNothing);
        await openSessions(t);
        expect(find.widgetWithText(ListTile, 'Fix taps'), findsOneWidget);
      });

      testWidgets('a refusal shows why', (t) async {
        await launch(t, language: language);
        for (final (code, text) in [
          ('invalid_request', 'Because'),
          ('repo_not_in_project', strings.repoNotInProject)
        ]) {
          server.answers['coding/tasks/submit'] =
              ({'code': code, 'error': 'Because'}, 400);
          await t.enterText(find.byType(TextField), 'Hello');
          await t.pump();
          await tap(t, find.byTooltip(strings.send));
          expect(find.text(text), findsOneWidget);
          expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
              'Hello');
        }
      });

      testWidgets('a blocked file is refused before its upload', (t) async {
        server.answers['attachments/policy'] = (policy, 200);
        await launch(t,
            language: language,
            file: const Asset('', 'setup.exe', '/setup.exe', 9, ''));
        await tap(t, find.byTooltip(strings.attach));
        expect(
            find.text('setup.exe · ${strings.fileBlocked}'), findsOneWidget);
        expect(find.byType(InputChip), findsNothing);
        expect(server.calls.map((call) => call.url.path),
            isNot(contains('/api/attachments')));
      });

      testWidgets('a running turn can be steered, stopped and resumed',
          (t) async {
        final job = server.jobs['a'] = {
          'task_id': 'a',
          'title': 'Fix taps',
          'status': 'running',
          'chat_messages': ['First'],
          'chat_queue': [
            {'id': 'q', 'text': 'Second'},
            {'id': 'r', 'text': 'Third'}
          ]
        };
        await launch(t, language: language);
        await open(t, 'Fix taps');
        expect(find.text(strings.messageNext), findsOneWidget);
        expect(find.text(strings.messageQueued), findsOneWidget);
        await t.tap(find.text(strings.steer).first);
        await settle(t);
        expect(server.to('POST', 'jobs/a/messages/q/steer'), hasLength(1));

        await t.tap(find.byTooltip(strings.stopTask));
        await settle(t);
        expect(find.text(strings.confirmInterrupt('Fix taps')), findsOneWidget);
        await t.tap(find.text(strings.cancel));
        await settle(t);
        expect(server.to('POST', 'jobs/a/stop'), isEmpty);
        await t.tap(find.byTooltip(strings.stopTask));
        await settle(t);
        job['status'] = 'stopped';
        await tap(t, find.widgetWithText(FilledButton, strings.stopTask));
        expect(server.to('POST', 'jobs/a/stop'), hasLength(1));
        expect(find.text(strings.jobStopped), findsOneWidget);
        expect(find.text(strings.sendNow), findsNWidgets(2));
        expect(find.byTooltip(strings.send), findsOneWidget);

        await tap(t, find.text(strings.resumeTask));
        expect(server.to('POST', 'jobs/a/resume'), hasLength(1));
      });

      testWidgets('a result is approved and its pull request merged',
          (t) async {
        final job = server.jobs['a'] = {
          'id': 'core',
          'task_id': 'a',
          'title': 'Fix taps',
          'status': 'review',
          'chat_messages': ['First'],
          'report': 'All done',
          'review': {'version': 3},
          'pr_url': 'https://github.com/blastoinc/vibe/pull/7',
          'pr_title': 'Make taps work',
          'pr_head': '0123456789abcdef'
        };
        await launch(t, language: language);
        await open(t, 'Fix taps');
        expect(find.text('Make taps work'), findsOneWidget);
        for (final merged in [false, true]) {
          server.answers['coding/github/pulls/merge'] =
              ({'merged': merged}, 200);
          await tap(t, find.widgetWithText(OutlinedButton, strings.merge));
          expect(
              find.text(
                  strings.confirmMergePull('blastoinc/vibe', '7', '01234567')),
              findsOneWidget);
          await tap(t, find.widgetWithText(FilledButton, strings.merge));
          expect(find.text(strings.pullUnconfirmed),
              merged ? findsNothing : findsOneWidget);
        }
        expect(body('github/pulls/merge')['sha'], '0123456789abcdef');

        job['review'] = {'version': 3, 'cleared': true};
        await tap(t, find.widgetWithText(FilledButton, strings.approve));
        expect(body('review')['items'], [
          {'task_id': 'a', 'version': 3}
        ]);
        expect(find.text(strings.approved), findsOneWidget);
        expect(find.text(strings.approve), findsNothing);
      });

      testWidgets('pull requests show their status as it changes', (t) async {
        final job = server.jobs['a'] = {
          'task_id': 'a',
          'title': 'Fix taps',
          'status': 'completed',
          'chat_messages': ['First'],
          'pr_url': 'https://github.com/blastoinc/vibe/pull/7',
          'prs': [
            {
              'url': 'https://github.com/blastoinc/core/pull/8',
              'title': 'Second change',
              'state': 'closed'
            }
          ]
        };
        await launch(t, language: language);
        await open(t, 'Fix taps');
        expect(find.text('blastoinc/vibe #7'), findsOneWidget);
        expect(find.text(strings.pullOpen), findsOneWidget);
        expect(find.text(strings.jobClosed), findsOneWidget);
        job['merge_status'] = 'conflict';
        await t.pump(const Duration(seconds: 10));
        await settle(t);
        expect(find.text(strings.pullOpen), findsNothing);
        expect(find.text(strings.pullConflict), findsOneWidget);
        await tap(t, find.text('Second change'));
        expect(
            '${outside.single}', 'https://github.com/blastoinc/core/pull/8');
      });

      testWidgets('earlier pull requests stay after a follow-up message',
          (t) async {
        server.jobs['a'] = {
          'id': 'core',
          'task_id': 'a',
          'title': 'Fix taps',
          'status': 'completed',
          'pr_head': 'abc',
          'chat_messages': ['And the labels'],
          'prs': [
            for (final (number, title) in [(7, 'Add taps'), (8, 'Fix menu')])
              {
                'url': 'https://github.com/blastoinc/vibe/pull/$number',
                'title': title,
                'merge_status': 'merged'
              }
          ]
        };
        await launch(t, language: language);
        await open(t, 'Fix taps');
        expect(find.text(strings.jobMerged), findsNWidgets(2));
        expect(find.text(strings.merge), findsNothing);
        await tap(t, find.text('Add taps'));
        await tap(t, find.text(strings.openPull));
        expect(outside.map((page) => page.path),
            ['/blastoinc/vibe/pull/7', '/blastoinc/vibe/pull/8']);
      });

      testWidgets('pull requests leave the app, or say that nothing opens them',
          (t) async {
        server.jobs['a'] = {
          'task_id': 'a',
          'title': 'Fix taps',
          'status': 'completed',
          'repo': 'blastoinc/vibe',
          'chat_messages': ['First'],
          'pr_url': 'https://github.com/blastoinc/vibe/pull/7'
        };
        server.answers['coding/github/pulls'] = (
          [
            {'number': 9, 'title': 'Update labels'}
          ],
          200
        );
        await launch(t, language: language);
        await open(t, 'Fix taps');
        await tap(t, find.text('blastoinc/vibe #7'));
        expect(find.text(strings.linkFailed), findsNothing);
        opens = false;
        await tap(t, find.text(strings.openPull));
        expect(find.text(strings.linkFailed), findsOneWidget);

        await tap(t, find.textContaining('vibe · main'));
        expect(find.text(strings.linkFailed), findsNothing);
        await tap(t, find.text('#9 Update labels'));
        expect(find.text(strings.linkFailed), findsOneWidget);
        expect(outside.map((page) => '$page'), [
          'https://github.com/blastoinc/vibe/pull/7',
          'https://github.com/blastoinc/vibe/pull/7',
          'https://github.com/blastoinc/vibe/pull/9'
        ]);
        expect(opened, isEmpty);
      });

      testWidgets('past turns show how they ended and offer their files',
          (t) async {
        server.jobs['a'] = {
          'task_id': 'a',
          'title': 'Fix taps',
          'status': 'blocked',
          'chat_history': [
            {
              'task_id': 'a',
              'status': 'interrupted',
              'messages': ['First'],
              'attachments': [
                [
                  {'id': 'f', 'name': 'plan.pdf'}
                ]
              ]
            }
          ],
          'chat_messages': ['Second'],
          'error': 'Could not get blastoinc/vibe from GitHub',
          'pr_error': 'denied'
        };
        server.answers['attachments/f'] = ({'ok': true}, 200);
        await launch(t, language: language);
        await open(t, 'Fix taps');
        for (final text in [
          strings.interrupted,
          strings.jobFailedGithub('blastoinc/vibe'),
          strings.pullFailed
        ]) {
          expect(find.text(text), findsOneWidget);
        }
        await tap(t, find.text('plan.pdf'));
        expect(utf8.decode(saved['plan.pdf']!), '{"ok":true}');
        expect(server.calls.last.headers['Authorization'], 'Bearer session');
      });

      testWidgets('Settings opens machines and AI keys in Blasto Core',
          (t) async {
        await launch(t, language: language, height: 2400);
        await openSettings(t);
        await tap(t, find.text(strings.coreMachines));
        await tap(t, find.text(strings.coreKeys));
        expect(opened.map((page) => '$page'),
            ['https://core.blasto.dev/#machines', 'https://core.blasto.dev/']);
      });
    });
  }

  testWidgets('Core links follow the Core that signed the account in',
      (t) async {
    const core = 'https://core.customer.example';
    await launch(t,
        height: 2400,
        core: CoreSession.restore(
            CoreProvider(
                issuer: core,
                authorization: Uri.parse('$core/authorize'),
                token: Uri.parse('$core/token')),
            MockClient(server.call),
            accessToken: 'session',
            idToken: 'id',
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            subject: 'user'));
    await openSettings(t);
    await tap(t, find.text(catalogs['en']!.coreKeys));
    expect('${opened.single}', '$core/');
  });

  testWidgets('an open session that another device deleted closes', (t) async {
    for (final id in ['a', 'b']) {
      server.jobs[id] = {
        'task_id': id,
        'title': 'Task $id',
        'status': 'completed'
      };
    }
    Future<void> refresh() async {
      await t.pump(const Duration(seconds: 5));
      await settle(t);
    }

    await launch(t);
    await open(t, 'Task a');
    // The list alone does not tell, because a session can move to a new job.
    server.answers['coding/state'] = ({
      'jobs': [server.jobs['b']]
    }, 200);
    await refresh();
    expect(find.text('Task a'), findsOneWidget);

    server.jobs.remove('a');
    await refresh();
    expect(find.text('Task a'), findsNothing);
    expect(find.text('Task b'), findsOneWidget);
    expect(tree().subprojects.map((p) => p.id), ['b']);

    // What was typed moves to a new session.
    await t.enterText(find.byType(TextField), 'Keep me');
    server.answers['coding/state'] = ({'jobs': <Json>[]}, 200);
    server.jobs.remove('b');
    await refresh();
    expect(find.text('Task b'), findsNothing);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Keep me');
    expect(tree().subprojects.single.name, '');
  });

  testWidgets('an open session that another device archived closes',
      (t) async {
    for (final id in ['a', 'b']) {
      server.jobs[id] = {
        'task_id': id,
        'title': 'Task $id',
        'status': 'completed'
      };
    }
    Future<void> archive(String id) async {
      server.jobs[id]!['archived_at'] = '2026-12-25T12:00:00Z';
      await t.pump(const Duration(seconds: 5));
      await settle(t);
    }

    await launch(t);
    await open(t, 'Task a');
    await archive('a');
    expect(find.text('Task a'), findsNothing);
    expect(find.text('Task b'), findsOneWidget);
    expect(tree().find('a').archived, isTrue);

    // What was typed moves to a new session.
    await t.enterText(find.byType(TextField), 'Keep me');
    await archive('b');
    expect(find.text('Task b'), findsNothing);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Keep me');
    expect(tree().find('b').archived, isTrue);
  });

  testWidgets('changes from other devices arrive while the app is open',
      (t) async {
    for (final id in ['a', 'b', 'c']) {
      server.jobs[id] = {'task_id': id, 'title': 'Task $id'};
    }
    await launch(t,
        project: Project('root', '', subprojects: [Project('mine', 'Mine')]));
    expect(tree().subprojects.map((p) => p.name),
        ['Mine', 'Task a', 'Task b', 'Task c']);
    server.jobs['a']!['title'] = 'Renamed';
    server.jobs.remove('b');
    server.jobs['c']!['archived_at'] = '2026-12-25T12:00:00Z';
    server.jobs['d'] = {'task_id': 'd', 'title': 'Task d'};
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    // A session that the server never had stays on the device.
    expect(tree().subprojects.map((p) => p.name),
        ['Mine', 'Renamed', 'Task c', 'Task d']);
    expect(tree().find('c').archived, isTrue);

    // Without an answer the last list stays.
    server.answers['coding/state'] = (<String, Object>{}, 500);
    server.answers['coding/copy'] = (<String, Object>{}, 500);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(tree().subprojects, hasLength(4));
  });

  testWidgets('a waiting task is paused from the session list', (t) async {
    server.jobs['a'] = {
      'task_id': 'a',
      'title': 'Fix taps',
      'status': 'waiting'
    };
    await launch(t);
    await openSessions(t);
    await tap(
        t,
        find.descendant(
            of: find.widgetWithText(ListTile, 'Fix taps'),
            matching: find.byTooltip('Session actions')));
    expect(find.text('Stop task'), findsOneWidget);
    await tap(t, find.text('Pause task'));
    expect(server.to('POST', 'jobs/a/pause'), hasLength(1));
  });

  testWidgets('files can go out without words', (t) async {
    SharedPreferences.setMockInitialValues({'demo': true});
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(box,
        () async => const Asset('f', 'plan.pdf', '/plan.pdf', 9, '')));
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Attach'));
    await tap(t, find.byTooltip('Send'));
    expect(find.byType(InputChip), findsNothing);
    expect(find.byTooltip('Download plan.pdf'), findsOneWidget);
  });
}

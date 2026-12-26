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
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/start.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

const origin = 'https://vibe.blasto.dev';
const code = {
  'user_code': 'WDJB-MJHT',
  'verification_uri': 'https://github.com/login/device',
  'expires_in': 899,
  'interval': 5
};
const services = {
  'services': [
    {'id': 'github', 'name': 'GitHub', 'signup': 'https://github.com/signup'}
  ],
  'account': null
};
const casey = {'id': 'g1', 'account_label': 'casey'};
const made = {
  'project': 'recipe-box',
  'name': 'Recipe box',
  'repo': 'casey/recipe-box'
};
const words = 'A recipe box';

http.Response answer(Object data, [int status = 200]) =>
    http.Response(jsonEncode(data), status,
        headers: {'content-type': 'application/json'});

void main() {
  late List<http.Request> calls;
  late List<Uri> opened;
  late Inbox box;

  /// The answers of each path, used up in order. The last one stays.
  late Map<String, List<http.Response>> answers;

  /// The file that the picker answers with.
  Asset? picked;

  /// Holds the reply to an answer until the test lets it go.
  Completer<http.Response>? slow;

  setUp(() {
    slow = null;
    picked = null;
    calls = [];
    opened = [];
    answers = {
      'projects/start': [answer(services)],
      'POST projects/start': [answer(made)],
      'connections/device/github': [answer(code)],
      'connections/device/github/poll': [
        answer({'status': 'pending'}),
        answer({'status': 'connected', 'account': casey})
      ],
      'tasks/submit': [
        answer({
          'task_ids': ['job-1']
        })
      ],
      'jobs/job-1': [
        answer({
          'task_id': 'job-1',
          'status': 'needs_human',
          'chat_messages': [words],
          'human_question': {
            'question': 'Which color?',
            'options': ['Green', 'Blue']
          }
        })
      ],
    };
  });

  Future<http.Response> respond(http.Request r) async {
    calls.add(r);
    final path = r.url.path.replaceFirst('/api/coding/', '');
    final list = answers['${r.method} $path'] ?? answers[path];
    if (path == 'jobs/job-1/answer' && slow != null) return slow!.future;
    if (list == null) return http.Response('{}', 200);
    return list.length > 1 ? list.removeAt(0) : list.first;
  }

  Iterable<http.Request> posts(String path) => calls.where(
      (r) => r.method == 'POST' && r.url.path == '/api/coding/$path');

  Future<void> launch(WidgetTester t,
      {Project? project, Map<String, String> homes = const {}}) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (_) async => null);
    addTearDown(() => t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    SharedPreferences.setMockInitialValues(
        {
      'active': origin,
      'tree:$origin': jsonEncode(project ?? Project('root', '')),
      'coding-projects:$origin': jsonEncode(homes)
    });
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(
        box,
        () async => picked,
        browse: (url) async {
          opened.add(url);
          return true;
        },
        factory: (url) =>
            Worker(url, token: 'session', client: MockClient(respond))));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f.first);
    await t.pumpAndSettle();
    await t.tap(f.first);
    await t.pumpAndSettle();
  }

  test('only GitHub may ask for the code', () {
    expect(githubPage('https://github.com/login/device'), isNotNull);
    for (final page in [
      'http://github.com/login/device',
      'https://github.com.evil.example/',
      'https://user@github.com/',
      'https://github.com:444/',
      'javascript:alert(1)',
      ''
    ]) {
      expect(githubPage(page), isNull, reason: page);
    }
  });

  test('a server without a guided start is recognized', () async {
    for (final response in [
      http.Response('', 404),
      http.Response('{}', 200),
      http.Response('', 503)
    ]) {
      final worker = Worker(origin,
          token: 'session', client: MockClient((_) async => response));
      expect(await worker.startOptions(), isNull);
      expect(await worker.codingProjects(), ['default']);
    }
  });

  test('work shows words, answers and an open question in order', () {
    final view = WorkView.tryRead({
      'task_id': 'b',
      'status': 'needs_human',
      'repo': 'casey/shop',
      'pr_url': 'https://github.com/casey/shop/pull/1',
      'chat_history': [
        {
          'task_id': 'a',
          'messages': ['A shop'],
          'report': 'Done.'
        }
      ],
      'chat_messages': ['Add a cart'],
      'human_question': {
        'question': 'Which color?',
        'context': 'For the button.',
        'options': ['Green']
      },
      'chat_queue': [
        {'id': '1', 'text': 'And a footer'}
      ]
    })!;
    expect(view.lines, [
      (text: 'A shop', mine: true),
      (text: 'Done.', mine: false),
      (text: 'Add a cart', mine: true),
      (text: 'Which color?\n\nFor the button.', mine: false),
      (text: 'And a footer', mine: true),
    ]);
    expect(view.options, ['Green']);
    expect(view.changes.toString(), 'https://github.com/casey/shop/pull/1');
    expect(WorkView.tryRead({'jobs': []}), isNull);
    expect(
        WorkView.tryRead({
          'id': 'a',
          'status': 'merged',
          'prompt': 'A shop',
          'pr': 'https://evil.example/pull/1'
        })!
            .changes,
        isNull);
  });

  test('words reach work in the way that fits its state', () async {
    final worker =
        Worker(origin, token: 'session', client: MockClient(respond));
    for (final (status, action, body) in [
      ('needs_human', 'answer', {'answer': 'Green'}),
      ('waiting', 'append', {'text': 'Green'}),
      ('running', 'messages', {'text': 'Green', 'mode': 'queue'}),
      ('stopped', 'messages', {'text': 'Green', 'mode': 'steer'}),
      ('completed', 'messages', {'text': 'Green', 'mode': 'queue'}),
    ]) {
      expect(await worker.sendToWork('shop', 'job-1', status, 'Green'), 'job-1');
      expect(calls.last.url.path, '/api/coding/jobs/job-1/$action');
      expect(calls.last.url.queryParameters, {'project': 'shop'});
      expect(jsonDecode(calls.last.body), body);
    }
    answers['jobs/job-1/messages'] = [
      answer({'result': 'sent', 'task_id': 'job-2'})
    ];
    expect(await worker.sendToWork('shop', 'job-1', 'completed', 'Green'),
        'job-2');
    // Core already has this job, so the first request arrived.
    answers['tasks/submit'] = [
      answer({'code': 'conflict'}, 409)
    ];
    expect(await worker.submitWork('shop', 'casey/shop', words, id: 'x'), 'x');
  });

  testWidgets('one sentence connects GitHub, sets up a project and starts it',
      (t) async {
    await launch(t);
    expect(find.text('What do you want to make?'), findsOneWidget);
    await t.enterText(find.byType(TextField), words);
    await tap(t, find.byTooltip('Send'));
    // The words come along, so nobody types them twice.
    expect(find.text('Where to keep it'), findsOneWidget);
    expect(find.text(words), findsWidgets);
    await tap(t, find.widgetWithText(FilledButton, 'Start'));
    expect(find.text('WDJB-MJHT'), findsOneWidget);
    await tap(t, find.text('Copy the code and open GitHub'));
    expect(opened, [Uri.parse('https://github.com/login/device')]);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('Waiting for you to finish on GitHub…'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();

    final start = jsonDecode(posts('projects/start').single.body) as Json;
    expect(start['idea'], words);
    expect(start['private'], isTrue);
    final work = posts('tasks/submit').single;
    expect(work.url.queryParameters, {'project': 'recipe-box'});
    expect(jsonDecode(work.body), {
      'id': start['attempt'],
      'spec': words,
      'kind': 'code',
      'work_type': 'auto',
      'repo': 'casey/recipe-box'
    });
    // The session opens with what was asked and what Vibe needs.
    expect(find.text('Recipe box'), findsOneWidget);
    expect(find.text(words), findsOneWidget);
    expect(find.textContaining('Which color?'), findsOneWidget);
    expect(box.prefs.getString('coding-start:$origin'), isNull);
    // Words typed while an answer is on its way stay in the composer.
    final held = Completer<http.Response>();
    slow = held;
    await tap(t, find.widgetWithText(ActionChip, 'Green'));
    await t.tap(find.byTooltip('Send'));
    await t.pump();
    await t.enterText(find.byType(TextField), 'Green and a footer');
    held.complete(http.Response('{}', 200));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'and a footer');
    final reply = posts('jobs/job-1/answer').single;
    expect(reply.url.queryParameters, {'project': 'recipe-box'});
    expect(jsonDecode(reply.body), {'answer': 'Green'});
    await openSessions(t);
    expect(find.text('New project'), findsWidgets);
  });

  testWidgets('a broken start continues under the same ID', (t) async {
    answers['projects/start'] = [
      answer({...services, 'account': casey})
    ];
    answers['POST projects/start'] = [
      answer({'code': 'unconfirmed'}, 502),
      answer({'code': 'name_taken'}, 409),
      answer(made)
    ];
    await launch(t);
    await tap(t, find.widgetWithText(OutlinedButton, 'New project'));
    expect(find.text('Connected as casey'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, words);
    final start = find.widgetWithText(FilledButton, 'Start');
    await tap(t, start);
    expect(find.textContaining('continues where it stopped'), findsOneWidget);
    await tap(t, start);
    expect(find.textContaining('Choose another name'), findsOneWidget);
    await tap(t, start);
    final ids = {
      for (final call in posts('projects/start'))
        jsonDecode(call.body)['attempt']
    };
    expect(posts('projects/start'), hasLength(3));
    expect(ids, hasLength(1));
    expect(find.textContaining('Which color?'), findsOneWidget);
  });

  testWidgets('a refused or missing sign-in says what to do', (t) async {
    answers['connections/device/github'] = [
      answer(code),
      answer({'code': 'device_unavailable'}, 409)
    ];
    answers['connections/device/github/poll'] = [
      answer({'status': 'declined'})
    ];
    await launch(t);
    await tap(t, find.widgetWithText(OutlinedButton, 'New project'));
    await tap(t, find.widgetWithText(OutlinedButton, 'Connect GitHub'));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.textContaining('did not allow access'), findsOneWidget);
    await tap(t, find.text('Get a new code'));
    expect(find.textContaining('not set up here yet'), findsOneWidget);
    await tap(t, find.text('Cancel'));
    expect(find.text('Where to keep it'), findsOneWidget);
    expect(posts('projects/start'), isEmpty);
  });

  testWidgets('a repeated send keeps its ID, and a session goes on in newer work',
      (t) async {
    answers['tasks/submit'] = [
      http.Response('', 502),
      answer({'code': 'conflict'}, 409)
    ];
    await launch(t,
        project: Project('root', '',
            binding: const RepoBinding(VcsProvider.github, 'casey/shop')));
    await t.enterText(find.byType(TextField), words);
    await tap(t, find.byTooltip('Send'));
    expect(find.textContaining('Request failed'), findsOneWidget);
    await tap(t, find.byTooltip('Send'));
    final ids = [
      for (final call in posts('tasks/submit')) jsonDecode(call.body)['id']
    ];
    expect(ids, hasLength(2));
    expect(ids.toSet(), hasLength(1));

    // Reopening earlier work leads to the work that continues it.
    answers['jobs/old'] = [
      answer({'task_id': 'old', 'status': 'completed', 'chat_next': 'job-1'})
    ];
    await t.pumpWidget(const SizedBox());
    await launch(t,
        homes: {'old': 'shop'},
        project: Project('root', '', subprojects: [Project('old', 'A shop')]));
    await openSessions(t);
    await tap(t, find.text('A shop'));
    expect(find.textContaining('Which color?'), findsOneWidget);
  });

  testWidgets('words in the composer stay when the work goes on', (t) async {
    answers['jobs/old'] = [
      answer({'task_id': 'old', 'status': 'running'}),
      answer({'task_id': 'old', 'status': 'completed', 'chat_next': 'job-1'})
    ];
    await launch(t,
        homes: {'old': 'shop'},
        project: Project('root', '', subprojects: [Project('old', 'A shop')]));
    await t.tap(find.byIcon(Icons.menu));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('A shop'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Vibe is working on it'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'And a foo');
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.textContaining('Which color?'), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'And a foo');
  });

  testWidgets('a file is never left behind without a word', (t) async {
    await launch(t, project: Project('root', ''));
    final asset = File('${Directory.systemTemp.path}/screen.png')
      ..writeAsStringSync('x');
    addTearDown(asset.deleteSync);
    picked = Asset('f', 'screen.png', asset.path, 1, 'image/png');
    await t.enterText(find.byType(TextField), words);
    await t.runAsync(() async {
      await t.tap(find.byTooltip('Attach'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await t.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'screen.png'), findsOneWidget);
    await tap(t, find.byTooltip('Send'));
    expect(find.textContaining('Files cannot go along'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'screen.png'), findsOneWidget);
    expect(posts('projects/start'), isEmpty);
  });

  testWidgets('archived work does not come back through earlier work', (t) async {
    answers['jobs/old'] = [
      answer({
        'task_id': 'old',
        'status': 'completed',
        'report': 'The first version.',
        'chat_next': 'job-1'
      })
    ];
    await launch(t, homes: {
      'old': 'shop',
      'job-1': 'shop'
    }, project: Project('root', '', subprojects: [
      Project('old', 'A shop'),
      Project('job-1', 'Newer', archivedAt: '2026-12-26T00:00:00Z')
    ]));
    await openSessions(t);
    await tap(t, find.text('A shop'));
    expect(find.textContaining('The first version.'), findsOneWidget);
    expect(find.textContaining('Which color?'), findsNothing);
  });

  testWidgets('a notification opens the work it is about', (t) async {
    answers['state'] = [
      answer({
        'jobs': [
          {'task_id': 'job-1', 'title': 'Recipe box'}
        ]
      })
    ];
    await launch(t);
    box.open(Notice({
      'id': 'n1',
      'title': 'Question',
      'body': '',
      'projectId': 'job-1',
      'tab': 'workspace'
    }));
    await t.pumpAndSettle();
    expect(find.textContaining('Which color?'), findsOneWidget);
  });

  testWidgets('a server without the new routes keeps the chat', (t) async {
    answers.remove('projects/start');
    answers['state'] = [
      answer({
        'jobs': [
          {'task_id': 'old', 'title': 'A shop', 'status': 'review'}
        ]
      })
    ];
    await launch(t);
    await openSessions(t);
    await tap(t, find.text('A shop'));
    await t.enterText(find.byType(TextField), 'Hello');
    await tap(t, find.byTooltip('Send'));
    expect(calls.where((r) => r.url.path == '/api/chat'), hasLength(1));
    expect(calls.where((r) => r.url.path.contains('/jobs/old/')), isEmpty);
  });
}

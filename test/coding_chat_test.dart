import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/chat.dart';
import 'package:vibe_mobile/coding.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/session_repos.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

const origin = 'https://vibe.blasto.dev';

/// A small copy of the Coding routes of the Vibe server.
class FakeCoding {
  final jobs = <String, Json>{};
  final calls = <http.Request>[];
  List<String> repos = [];
  int submitStatus = 200;
  bool unreadable = false, lost = false;

  /// Whether the server lists its jobs, and whether waiting work is held.
  bool listing = false, paused = false;

  /// Fixed answers by path, before anything else.
  final answers = <String, (Object, int)>{};
  Completer<void>? hold;

  /// The new job that a message to a finished session starts.
  String? continued;

  List<http.Request> to(String method, String path) => [
        for (final call in calls)
          if (call.method == method && call.url.path == '/api/coding/$path')
            call
      ];

  http.Response json(Object data, [int status = 200]) =>
      http.Response(jsonEncode(data), status,
          headers: {'content-type': 'application/json; charset=utf-8'});

  Future<http.Response> call(http.Request r) async {
    calls.add(r);
    final path = r.url.path.replaceFirst('/api/', '');
    if (answers[path] case (final data, final status)?) {
      return json(data, status);
    }
    if (path == 'coding/state' && listing) {
      return json({'jobs': jobs.values.toList(), 'paused': paused});
    }
    if (path == 'coding/projects') {
      return json({
        'projects': [
          {
            'id': 'default',
            'repos': repos,
            'primary_repo': repos.firstOrNull
          }
        ]
      });
    }
    if (path == 'coding/projects/default') {
      repos = (jsonDecode(r.body)['repos'] as List).cast<String>();
      return json({'id': 'default'});
    }
    if (path == 'coding/github/repos') {
      return json([
        for (final name in ['blastoinc/vibe', 'blastoinc/core', 'blastoinc/bots'])
          {'full_name': name, 'private': true, 'default_branch': 'main'}
      ]);
    }
    if (path == 'coding/tasks/submit') {
      await hold?.future;
      if (submitStatus != 200) return json({}, submitStatus);
      final body = jsonDecode(r.body) as Json;
      jobs[body['id']] = {
        'task_id': body['id'],
        'title': 'Session',
        'status': 'running',
        'repo': body['repo'],
        if (body['repos'] != null) 'repos': body['repos'],
        'chat_messages': [body['spec']],
      };
      if (lost) return json({}, 503);
      return json({
        'task_ids': [body['id']]
      });
    }
    final job = RegExp(r'^coding/jobs/([^/]+)(?:/(.+))?$').firstMatch(path);
    if (job != null) {
      final found = jobs[job[1]];
      if (unreadable && job[2] == null) return json({}, 503);
      if (found == null) return json({}, 404);
      return json(job[2] == null
          ? found
          : {'result': 'queued', 'task_id': continued ?? job[1]});
    }
    return json({});
  }
}

void main() {
  late Inbox box;
  late FakeCoding server;
  setUp(() => server = FakeCoding());

  Future<void> launch(WidgetTester t,
      {Project? project, String language = 'en'}) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({
      'active': origin,
      'preferred_language': language,
      if (project != null) 'tree:$origin': jsonEncode(project),
    });
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) => Worker(url,
            token: 'session', client: MockClient(server.call))));
    await t.pumpAndSettle();
  }

  Project tree() =>
      Project.read(jsonDecode(box.prefs.getString('tree:$origin')!));

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await t.pumpAndSettle();
  }

  // A running session shows a spinner, so these never settle.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> send(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField), text);
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await settle(t);
  }

  test('session payloads default missing fields and ignore unknown ones', () {
    final empty = CodingSession.read({'task_id': 'a', 'extra': 1});
    expect(empty.live, isFalse);
    expect(empty.turn.messages, isEmpty);
    expect(empty.pull, isNull);
    final session = CodingSession.read({
      'task_id': 'b',
      'status': 'needs_human',
      'repo': 'blastoinc/vibe',
      'prompt': 'Fix it',
      'additions': [
        {'text': 'And test it'}
      ],
      'human_question': {
        'question': 'Which one?',
        'options': ['A', 'B']
      },
      'pr_url': 'https://github.com/blastoinc/vibe/pull/7',
      'provider': 'claude',
      'resolved': {'model': 'opus', 'family': 'Claude', 'speed': 'deep'},
    });
    expect(session.turn.messages.map((message) => message.text),
        ['Fix it', 'And test it']);
    expect(session.turn.reply, 'Which one?');
    expect(session.options, ['A', 'B']);
    expect(session.repos, ['blastoinc/vibe']);
    expect(session.model, 'claude/opus');
    expect(session.pull!.url.path, '/blastoinc/vibe/pull/7');
    expect(
        CodingSession.read({'task_id': 'c', 'pr': 'https://evil.dev/a/b/pull/1'})
            .pull,
        isNull);
    expect(
        CodingJob.read({'task_id': 'd', 'title': 'd', 'prompt': 'Tidy up\nnow'})
            .title,
        'Tidy up');
  });

  test('the choice keeps only repositories of the project', () {
    const saved = RepoBinding(VcsProvider.github, 'a/one',
        defaultBranch: 'dev', others: ['a/two']);
    expect(RepoBinding.read(jsonDecode(jsonEncode(saved))).repos,
        ['a/one', 'a/two']);
    expect(const ProjectRepos().choose(saved)!.repos, ['a/one', 'a/two']);
    expect(const ProjectRepos().choose(saved)!.defaultBranch, 'dev');
    expect(const ProjectRepos(['a/two']).choose(saved)!.repos, ['a/two']);
    expect(const ProjectRepos(['a/three'], 'a/three').choose(saved)!.repos,
        ['a/three']);
    expect(const ProjectRepos().choose(null), isNull);
    expect(
        const ProjectRepos()
            .choose(const RepoBinding(VcsProvider.bitbucket, 'a/one')),
        isNull);
  });

  test('replies use the route that fits the status', () async {
    final worker =
        Worker(origin, token: 'session', client: MockClient(server.call));
    addTearDown(worker.client.close);
    server.jobs['j'] = {'task_id': 'j'};
    for (final (status, path, body) in [
      ('running', 'messages', {'text': 'Go'}),
      ('review', 'messages', {'text': 'Go'}),
      ('paused', 'messages', {'text': 'Go'}),
      ('stopped', 'messages', {'text': 'Go'}),
      ('blocked', 'messages', {'text': 'Go', 'mode': 'steer'}),
      ('waiting', 'append', {'text': 'Go'}),
      ('needs_human', 'answer', {'answer': 'Go'}),
    ]) {
      server.calls.clear();
      await worker.reply(
          CodingSession.read({'task_id': 'j', 'status': status}), 'Go');
      final call = server.calls.single;
      expect(call.url.path, '/api/coding/jobs/j/$path');
      expect(call.url.queryParameters, {'project': 'default'});
      expect(jsonDecode(call.body), body);
    }
  });

  test('a second try of an accepted message does not fail', () async {
    final worker =
        Worker(origin, token: 'session', client: MockClient(server.call));
    addTearDown(worker.client.close);
    server.submitStatus = 409;
    server.jobs['j'] = {
      'task_id': 'j',
      'chat_messages': ['Go']
    };
    expect(await worker.startSession('j', 'Go'), 'j');
    await expectLater(
        worker.startSession('j', 'Other'), throwsA(isA<WorkerError>()));
  });

  test('a manual model is sent with its provider', () async {
    final worker =
        Worker(origin, token: 'session', client: MockClient(server.call));
    addTearDown(worker.client.close);
    await worker.startSession('j', 'Go',
        model: models.firstWhere((m) => m.family == 'gemini'),
        repos: ['a/one', 'a/two'],
        files: ['f']);
    expect(jsonDecode(server.calls.single.body), {
      'id': 'j',
      'spec': 'Go',
      'kind': 'code',
      'work_type': 'auto',
      'repo': 'a/one',
      'repos': ['a/one', 'a/two'],
      'provider': 'gemini_cli',
      'model': 'flash-lite',
      'attachment_ids': ['f']
    });
  });

  testWidgets('a message starts a session, then shows its answer and model',
      (t) async {
    await launch(t);
    server.hold = Completer();
    await t.enterText(find.byType(TextField), 'Fix taps\nplease');
    await t.tap(find.byTooltip('Send'));
    await t.pump();
    expect(find.text('Working'), findsOneWidget);
    expect(find.text('Fix taps\nplease'), findsOneWidget);
    server.hold!.complete();
    await settle(t);

    final sent = jsonDecode(server.to('POST', 'tasks/submit').single.body);
    final id = sent['id'];
    expect(sent['spec'], 'Fix taps\nplease');
    expect(sent.containsKey('model'), isFalse);
    expect(tree().subprojects.single.id, id);
    expect(tree().subprojects.single.name, 'Fix taps');
    expect(find.text('Working'), findsOneWidget);
    expect(find.text('Fix taps\nplease'), findsOneWidget);

    // The open session is read again until its turn ends.
    server.jobs[id]!.addAll({
      'status': 'review',
      'report': 'Done.\n```dart\nmain();\n```\nTests passed.',
      'result_provider': 'claude',
      'result_model': 'sonnet',
      'resolved': {'model': 'sonnet', 'family': 'Claude', 'speed': 'standard'},
    });
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(find.text('Working'), findsNothing);
    for (final part in ['Done.', 'main();', 'Tests passed.']) {
      expect(find.text(part), findsOneWidget);
    }
    expect(find.text('claude/sonnet · Claude · standard'), findsOneWidget);
    expect(find.text('Ready for Review'), findsOneWidget);
    expect(t.getTopRight(find.text('Fix taps\nplease')).dx, greaterThan(340));
    expect(t.getTopLeft(find.text('Done.')).dx, lessThan(30));

    final reads = server.to('GET', 'jobs/$id').length;
    await t.pump(const Duration(seconds: 20));
    expect(server.to('GET', 'jobs/$id'), hasLength(reads));
  });

  testWidgets('an accepted message stays when it cannot be read yet',
      (t) async {
    await launch(t);
    server.unreadable = true;
    await send(t, 'Hello\nthere');
    expect(find.text('Hello\nthere'), findsOneWidget);
    expect(find.text('Queued'), findsOneWidget);
    server.unreadable = false;
    await t.pump(const Duration(seconds: 4));
    await settle(t);
    expect(find.text('Working'), findsOneWidget);
    expect(server.to('POST', 'tasks/submit'), hasLength(1));
  });

  testWidgets('a first message whose answer was lost is not sent twice',
      (t) async {
    await launch(t);
    server.lost = server.unreadable = true;
    await send(t, 'Hello');
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Hello');
    server.unreadable = false;
    server.submitStatus = 409;
    await t.tap(find.byTooltip('Send'));
    await settle(t);
    expect(server.jobs, hasLength(1));
    expect(
        server.calls.where((call) => call.url.path.endsWith('/messages')),
        isEmpty);
    expect(find.text('Working'), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '');
  });

  testWidgets('a reply waits for a session that is not read yet', (t) async {
    server.jobs['a'] = {
      'task_id': 'a',
      'status': 'review',
      'chat_messages': ['First']
    };
    server.unreadable = true;
    await launch(t,
        project: Project('root', '', subprojects: [Project('a', 'Fix taps')]));
    await openSessions(t);
    await tap(t, find.text('Fix taps'));
    server.unreadable = false;
    await send(t, 'Second');
    expect(server.to('POST', 'tasks/submit'), isEmpty);
    expect(jsonDecode(server.to('POST', 'jobs/a/messages').single.body)['text'],
        'Second');
  });

  testWidgets('a refused message goes back into the composer', (t) async {
    await launch(t);
    server.submitStatus = 500;
    await t.enterText(find.byType(TextField), 'Hello');
    await tap(t, find.byTooltip('Send'));
    expect(find.textContaining('Request failed'), findsOneWidget);
    expect(find.text('Working'), findsNothing);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Hello');
    await tap(t, find.byTooltip('Close'));
    expect(find.textContaining('Request failed'), findsNothing);
    server.submitStatus = 200;
    await t.tap(find.byTooltip('Send'));
    await settle(t);
    final tries = server.to('POST', 'tasks/submit');
    expect(tries, hasLength(2));
    expect(jsonDecode(tries.first.body)['id'],
        jsonDecode(tries.last.body)['id']);
  });

  testWidgets('a message that failed in another session waits there',
      (t) async {
    await launch(t,
        project: Project('root', '', subprojects: [Project('a', 'Fix taps')]));
    server.hold = Completer();
    server.submitStatus = 500;
    await t.enterText(find.byType(TextField), 'Hello');
    await t.tap(find.byTooltip('Send'));
    await t.pump();
    await t.tap(find.byIcon(Icons.menu));
    await settle(t);
    await t.tap(find.text('Fix taps'));
    await settle(t);
    expect(find.text('Working'), findsNothing);
    server.hold!.complete();
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '');
    await openSessions(t);
    await tap(t, find.text('Hello'));
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Hello');
  });

  testWidgets('opening a session shows every turn and follows to the newest',
      (t) async {
    server.jobs['a'] = {
      'task_id': 'a',
      'status': 'review',
      'chat_messages': ['First'],
      'chat_next': 'b'
    };
    server.jobs['b'] = {
      'task_id': 'b',
      'title': 'Second',
      'status': 'running',
      'repo': 'blastoinc/vibe',
      'repos': ['blastoinc/vibe', 'blastoinc/core'],
      'chat_history': [
        {
          'task_id': 'a',
          'messages': ['First'],
          'report': 'One done'
        }
      ],
      'chat_messages': ['Second'],
      'chat_queue': [
        {'id': 'q', 'text': 'Third', 'failed': null}
      ]
    };
    await launch(t,
        project: Project('root', '', subprojects: [Project('a', 'Fix taps')]));
    await openSessions(t);
    await t.tap(find.text('Fix taps'));
    await settle(t);
    for (final text in ['First', 'One done', 'Third', 'Next up']) {
      expect(find.text(text), findsOneWidget);
    }
    expect(find.text('Second'), findsNWidgets(2));
    expect(find.textContaining('vibe +1'), findsOneWidget);
    expect(tree().find('b').binding!.repos,
        ['blastoinc/vibe', 'blastoinc/core']);

    await send(t, 'Fourth');
    expect(jsonDecode(server.to('POST', 'jobs/b/messages').single.body),
        {'text': 'Fourth'});
    await t.tap(find.byTooltip('Remove'));
    await settle(t);
    expect(server.to('DELETE', 'jobs/b/messages/q'), hasLength(1));
  });

  testWidgets('a message to a finished session opens its new turn', (t) async {
    server.jobs['a'] = {
      'task_id': 'a',
      'status': 'review',
      'chat_messages': ['First'],
      'report': 'One done'
    };
    server.jobs['b'] = {
      'task_id': 'b',
      'title': 'Next turn',
      'status': 'review',
      'chat_history': [
        {
          'task_id': 'a',
          'messages': ['First'],
          'report': 'One done'
        }
      ],
      'chat_messages': ['Second'],
      'report': 'Two done'
    };
    server.continued = 'b';
    await launch(t,
        project: Project('root', '', subprojects: [Project('a', 'Fix taps')]));
    await openSessions(t);
    await tap(t, find.text('Fix taps'));
    await send(t, 'Second');
    await t.pumpAndSettle();
    expect(tree().find('b').name, 'Next turn');
    for (final text in ['First', 'One done', 'Second', 'Two done']) {
      expect(find.text(text), findsOneWidget);
    }
  });

  testWidgets('a question offers its options', (t) async {
    server.jobs['a'] = {
      'task_id': 'a',
      'status': 'needs_human',
      'chat_messages': ['First'],
      'human_question': {
        'question': 'Which one?',
        'options': ['Left', 'Right']
      }
    };
    await launch(t,
        project: Project('root', '', subprojects: [Project('a', 'Fix taps')]));
    await openSessions(t);
    await tap(t, find.text('Fix taps'));
    expect(find.text('Which one?'), findsOneWidget);
    expect(find.text('Waiting for You'), findsOneWidget);
    await tap(t, find.text('Choose an option'));
    await tap(t, find.byType(DropdownButton<Object>));
    await tap(t, find.text('Right').last);
    await tap(t, find.byType(FilledButton));
    await send(t, 'Right');
    expect(jsonDecode(server.to('POST', 'jobs/a/answer').single.body),
        {'answer': 'Right'});
  });

  testWidgets('the picker adds, orders and saves several repositories',
      (t) async {
    await launch(t);
    final pill = t.widget<ComposerPill>(find.byWidgetPredicate(
        (w) => w is ComposerPill && w.name == 'Repository'));
    expect(pill.outlined, isTrue);
    await tap(t, find.text('Repository'));
    expect(find.text('Repositories for this session'), findsOneWidget);
    expect(find.text('Your GitHub repositories'), findsOneWidget);

    await tap(t, find.byTooltip('Add blastoinc/vibe to the project'));
    expect(server.repos, ['blastoinc/vibe']);
    expect(find.text('In this project'), findsOneWidget);
    await tap(t, find.byTooltip('Add blastoinc/core to the project'));
    expect(server.repos, ['blastoinc/vibe', 'blastoinc/core']);
    expect(find.text('Main · Private'), findsOneWidget);
    await tap(t, find.byTooltip('Make blastoinc/core the main repository'));
    await tap(t, find.text('Done'));
    expect(find.textContaining('core +1'), findsOneWidget);

    await send(t, 'Go');
    final sent = jsonDecode(server.to('POST', 'tasks/submit').single.body);
    expect(sent['repo'], 'blastoinc/core');
    expect(sent['repos'], ['blastoinc/core', 'blastoinc/vibe']);
  });

  testWidgets('search filters and a project always keeps one repository',
      (t) async {
    server.repos = ['blastoinc/vibe', 'blastoinc/core'];
    await launch(t);
    expect(find.textContaining('vibe · main'), findsOneWidget);
    await tap(t, find.textContaining('vibe · main'));
    final sheet = find.byType(SessionRepos);
    await t.enterText(
        find.descendant(of: sheet, matching: find.byType(TextField)), 'core');
    await t.pumpAndSettle();
    expect(find.text('blastoinc/vibe'), findsNothing);
    await t.enterText(
        find.descendant(of: sheet, matching: find.byType(TextField)), '');
    await t.pumpAndSettle();
    await tap(t, find.text('blastoinc/vibe'));
    expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Done'))
            .onPressed,
        isNull);
  });

  testWidgets('the picker fits a small screen with large Spanish text',
      (t) async {
    server.repos = ['blastoinc/vibe', 'blastoinc/core'];
    await launch(t, language: 'es');
    t.view.physicalSize = const Size(320, 568);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpAndSettle();
    await tap(t, find.textContaining('vibe'));
    expect(find.text('Repositorios de esta sesión'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/chat.dart';
import 'package:vibe_mobile/core/i18n/date_time_format.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/markdown.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/theme.dart';

import 'coding_chat_test.dart' show FakeCoding, origin;
import 'domain_test.dart' show FakePush;
import 'helpers.dart';

Json job(String id, {String day = '20', String status = 'completed'}) => {
      'task_id': id,
      'title': 'Task $id',
      'status': status,
      'updated_at': '2026-12-${day}T12:00:00Z',
      'chat_messages': ['Question $id'],
      'report': 'Answer $id',
    };

/// A session with this many turns before the last one.
Json longJob(String id, int turns, {String more = ''}) => {
      ...job(id),
      'chat_history': [
        for (var i = 0; i < turns; i++)
          {
            'messages': ['Ask $i'],
            'report': 'Reply $i$more'
          }
      ]
    };

void main() {
  late Inbox box;
  late FakeCoding server;

  /// The answers to requests that end with [slow] wait for [gate].
  late Completer<void> gate;
  late String slow;

  /// Runs when a request that ends with the key arrives.
  late Map<String, void Function()> effects;

  setUpAll(initializeDates);
  setUp(() {
    server = FakeCoding()
      ..listing = true
      ..jobs['a'] = job('a')
      ..jobs['b'] = job('b', day: '21');
    slow = '';
    effects = {};
  });

  void hold(String path) {
    slow = path;
    gate = Completer();
  }

  Future<void> release(WidgetTester t) async {
    slow = '';
    gate.complete();
    await t.pumpAndSettle();
  }

  Future<http.Response> answer(http.Request r) async {
    final waiting = slow.isNotEmpty && r.url.path.endsWith(slow) ? gate : null;
    final reply = await server.call(r);
    for (final MapEntry(:key, :value) in effects.entries) {
      if (r.url.path.endsWith(key)) value();
    }
    await waiting?.future;
    return reply;
  }

  Future<void> launch(WidgetTester t,
      {String language = 'en',
      Project? demo,
      Asset? file}) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({
      'preferred_language': language,
      if (demo == null) 'active': origin,
      if (demo != null) 'demo': true,
      if (demo != null) 'tree:demo': jsonEncode(demo),
    });
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(box, () async => file,
        factory: (url) =>
            Worker(url, token: 'session', client: MockClient(answer))));
    await t.pumpAndSettle();
  }

  Project tree() =>
      Project.read(jsonDecode(box.prefs.getString('tree:$origin')!));

  Finder row(String title) => find.widgetWithText(ListTile, title);
  Finder bar(String title) => find.widgetWithText(AppBar, title);

  Future<void> showList(WidgetTester t) async {
    if (find.byType(Drawer).evaluate().isEmpty) await openSessions(t);
  }

  Future<void> open(WidgetTester t, String title) async {
    await showList(t);
    await t.tap(row(title));
    await t.pumpAndSettle();
  }

  Future<void> act(WidgetTester t, String title, String actions,
      String action) async {
    await showList(t);
    await t.tap(
        find.descendant(of: row(title), matching: find.byTooltip(actions)));
    await t.pumpAndSettle();
    await t.tap(find.text(action).last);
    await t.pumpAndSettle();
  }

  String typed(WidgetTester t) =>
      t.widget<TextField>(find.byType(TextField)).controller!.text;
  int sent(String path) => server.to('POST', path).length;
  int reads(String id) => server.to('GET', 'jobs/$id').length;

  for (final language in ['en', 'es']) {
    final strings = lookupAppLocalizations(Locale(language));

    group(language, () {
      testWidgets('outlines show until the first answer and never again',
          (t) async {
        await launch(t, language: language);
        hold('jobs/a');
        await open(t, 'Task a');
        expect(find.byType(ChatOutline), findsOneWidget);
        expect(
            find.byWidgetPredicate((widget) =>
                widget is Semantics &&
                widget.properties.label == strings.loadingSession),
            findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        await release(t);
        expect(find.byType(ChatOutline), findsNothing);
        expect(find.text('Answer a'), findsOneWidget);

        await open(t, 'Task b');
        server.jobs['a']!['report'] = 'Newer answer';
        hold('jobs/a');
        await open(t, 'Task a');
        expect(find.byType(ChatOutline), findsNothing);
        expect(find.text('Answer a'), findsOneWidget);
        await release(t);
        expect(find.text('Newer answer'), findsOneWidget);
      });

      testWidgets('a session that cannot be read says so', (t) async {
        await launch(t, language: language);
        server.unreadable = true;
        await open(t, 'Task a');
        expect(find.byType(ChatOutline), findsNothing);
        expect(find.text(strings.requestFailed), findsOneWidget);
      });

      testWidgets('an archive shows at once and comes back when it fails',
          (t) async {
        await launch(t, language: language);
        await open(t, 'Task a');
        server.answers['coding/jobs/a/archive'] = ({}, 500);
        hold('/archive');
        await act(t, 'Task a', strings.sessionActions, strings.archive);
        expect(bar('Task b'), findsOneWidget);
        expect(row('Task a'), findsNothing);
        expect(tree().find('a').archived, isTrue);
        // The list of the server does not undo it while the answer is missing.
        final lists = server.to('GET', 'state').length;
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        expect(server.to('GET', 'state').length, greaterThan(lists));
        expect(tree().find('a').archived, isTrue);

        await release(t);
        expect(bar('Task a'), findsOneWidget);
        expect(find.text('Answer a'), findsOneWidget);
        expect(find.text(strings.requestFailed), findsOneWidget);
        expect(tree().find('a').archived, isFalse);

        server.answers.clear();
        const stamp = '2026-12-25T12:00:00Z';
        effects['/archive'] =
            () => server.jobs['a']!['archived_at'] = stamp;
        await act(t, 'Task a', strings.sessionActions, strings.archive);
        expect(bar('Task b'), findsOneWidget);
        expect(find.text(strings.requestFailed), findsNothing);
        expect(tree().find('a').archivedAt, stamp);
        expect(sent('jobs/a/archive'), 2);

        // A restore that fails shows the archived sessions again.
        server.answers['coding/jobs/a/unarchive'] = ({}, 500);
        await showList(t);
        await t.tap(row(strings.archived));
        await t.pumpAndSettle();
        await act(t, 'Task a', strings.sessionActions, strings.restore);
        expect(find.text(strings.requestFailed), findsOneWidget);
        expect(tree().find('a').archivedAt, stamp);
        await showList(t);
        expect(row('Task a'), findsOneWidget);
        expect(row('Task b'), findsNothing);
      });

      testWidgets('an approval shows at once and comes back when it fails',
          (t) async {
        server.jobs['a'] = {
          ...job('a', status: 'review'),
          'review': {'version': 3}
        };
        await launch(t, language: language);
        await open(t, 'Task a');
        final button = find.widgetWithText(FilledButton, strings.approve);
        server.answers['coding/review'] = ({}, 503);
        hold('/review');
        await t.tap(button);
        await t.pumpAndSettle();
        expect(find.text(strings.approved), findsOneWidget);
        expect(button, findsNothing);
        await release(t);
        expect(find.text(strings.approved), findsNothing);
        expect(button, findsOneWidget);
        expect(find.text(strings.requestFailed), findsOneWidget);
        expect(sent('review'), 1);

        // The next try first reads whether the result still waits.
        server.answers.clear();
        effects['/review'] = () =>
            server.jobs['a']!['review'] = {'version': 3, 'cleared': true};
        final before = reads('a');
        await t.tap(button);
        await t.pumpAndSettle();
        expect(find.text(strings.approved), findsOneWidget);
        expect(find.text(strings.requestFailed), findsNothing);
        expect(sent('review'), 2);
        expect(reads('a'), before + 2);
      });
    });
  }

  testWidgets('an approval whose answer got lost is not sent again',
      (t) async {
    for (final id in ['a', 'b']) {
      server.jobs[id] = {
        ...job(id, status: 'review'),
        'review': {'version': 3}
      };
    }
    void lose(String id) => effects['/review'] =
        () => server.jobs[id]!['review'] = {'version': 3, 'cleared': true};
    server.answers['coding/review'] = ({}, 503);
    await launch(t);
    final button = find.widgetWithText(FilledButton, 'Approve');

    // The next read already shows that the server has it.
    await open(t, 'Task a');
    lose('a');
    await t.tap(button);
    await t.pumpAndSettle();
    expect(find.text('Approved'), findsOneWidget);
    expect(find.textContaining('Request failed'), findsNothing);
    expect(sent('review'), 1);

    // Without that read, the person can try again.
    await open(t, 'Task b');
    lose('b');
    server.unreadable = true;
    await t.tap(button);
    await t.pumpAndSettle();
    expect(find.textContaining('Request failed'), findsOneWidget);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(button, findsOneWidget);
    expect(sent('review'), 2);
    server.unreadable = false;
    await t.tap(button);
    await t.pumpAndSettle();
    expect(find.text('Approved'), findsOneWidget);
    expect(find.textContaining('Request failed'), findsNothing);
    expect(sent('review'), 2);
  });

  testWidgets('every session keeps what was not sent', (t) async {
    await launch(t);
    await open(t, 'Task a');
    await t.enterText(find.byType(TextField), 'For a');
    await open(t, 'Task b');
    expect(typed(t), '');
    await t.enterText(find.byType(TextField), 'For b');
    await t.tap(find.byTooltip('New session'));
    await t.pumpAndSettle();
    expect(typed(t), '');
    await t.enterText(find.byType(TextField), 'For later');
    // Another new session is empty too, and the first one stays.
    await t.tap(find.byTooltip('New session'));
    await t.pumpAndSettle();
    expect(typed(t), '');
    expect(tree().subprojects.where((p) => p.name.isEmpty), hasLength(2));
    await open(t, 'Task a');
    expect(typed(t), 'For a');
    await open(t, 'Task b');
    expect(typed(t), 'For b');
    box.receive({'id': 'n', 'projectId': 'b'}, opened: true);
    await t.pumpAndSettle();
    expect(typed(t), 'For b');

    // A session that another device deleted waits until it opens.
    server.jobs.remove('a');
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await open(t, 'Task a');
    expect(bar('New session'), findsOneWidget);
    expect(typed(t), 'For a');
    expect(tree().all.any((p) => p.id == 'a'), isFalse);
  });

  testWidgets('every session keeps its files', (t) async {
    await launch(t,
        demo: Project('root', '',
            subprojects: [Project('a', 'Task a'), Project('b', 'Task b')]),
        file: const Asset('f', 'plan.pdf', '/plan.pdf', 512, 'application/pdf'));
    await open(t, 'Task a');
    await t.tap(find.byTooltip('Attach'));
    await t.pumpAndSettle();
    final chip = find.widgetWithText(InputChip, 'plan.pdf');
    expect(chip, findsOneWidget);
    await open(t, 'Task b');
    expect(chip, findsNothing);
    await open(t, 'Task a');
    expect(chip, findsOneWidget);
  });

  testWidgets('every session keeps its place', (t) async {
    server.jobs['a'] = longJob('a', 40);
    await launch(t);
    await open(t, 'Task a');
    const list = PageStorageKey('chat:a');
    double place() => t
        .state<ScrollableState>(find
            .descendant(
                of: find.byKey(list), matching: find.byType(Scrollable))
            .first)
        .position
        .pixels;
    expect(place(), 0);
    await t.drag(find.byKey(list), const Offset(0, 500));
    await t.pumpAndSettle();
    final before = place();
    expect(before, greaterThan(300));

    await open(t, 'Task b');
    expect(find.text('Answer b'), findsOneWidget);
    await open(t, 'Task a');
    expect(place(), before);
    await openSettings(t);
    await goBack(t);
    expect(place(), before);
    expect(find.text('Answer a'), findsNothing);

    // A notification is about the newest message.
    box.receive({'id': 'n', 'projectId': 'a'}, opened: true);
    await t.pumpAndSettle();
    expect(find.text('Answer a'), findsOneWidget);
  });

  testWidgets('a session of 500 messages only builds what is near the screen',
      (t) async {
    final read = readAside;
    addTearDown(() => readAside = read);
    var aside = 0;
    readAside = (answer) async {
      aside++;
      return jsonDecode(
          answer is String ? answer : utf8.decode(answer as List<int>));
    };
    final more = ' with **bold** words' * 12;
    server.jobs['a'] = longJob('a', 249, more: more);
    await launch(t);
    await open(t, 'Task a');
    expect(find.text('Answer a'), findsOneWidget);
    expect(aside, greaterThan(0));
    expect(find.byType(MessageView, skipOffstage: false).evaluate().length,
        lessThan(20));

    // A notification reads the open session once. The answers that were
    // there are not read as Markdown again.
    final last = find.byWidgetPredicate(
        (widget) => widget is MarkdownView && widget.text == 'Answer a');
    final widget = t.widget(last), before = reads('a');
    server.jobs['a'] = {
      ...longJob('a', 249, more: more),
      'chat_messages': ['Next question'],
      'report': 'Next answer'
    };
    (server.jobs['a']!['chat_history'] as List).add({
      'messages': ['Question a'],
      'report': 'Answer a'
    });
    box.receive({'id': 'n', 'projectId': 'a'});
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Next answer'), findsOneWidget);
    expect(reads('a'), before + 1);
    expect(identical(t.widget(last), widget), isTrue);
  });

  testWidgets('a notification for another session reads the list', (t) async {
    await launch(t);
    int lists() => server.to('GET', 'state').length;
    // Right after a read of the list, the next one is 5 seconds away.
    final before = lists();
    while (lists() == before) {
      await t.pump(const Duration(milliseconds: 100));
    }
    server.jobs['c'] = job('c');
    box.receive({'id': 'n', 'projectId': 'c'});
    await t.pump(const Duration(milliseconds: 50));
    expect(lists(), before + 2);
    expect(tree().find('c').name, 'Task c');
    // The same notification again is not news.
    box.receive({'id': 'n', 'projectId': 'c'});
    await t.pump(const Duration(milliseconds: 50));
    expect(lists(), before + 2);
  });

  testWidgets('a notification behind Settings reads only the list', (t) async {
    await launch(t);
    await open(t, 'Task a');
    await openSettings(t);
    int lists() => server.to('GET', 'state').length;
    final before = lists(), read = reads('a');
    while (lists() == before) {
      await t.pump(const Duration(milliseconds: 100));
    }
    box.receive({'id': 'n', 'projectId': 'a'});
    await t.pump(const Duration(milliseconds: 50));
    expect(lists(), before + 2);
    expect(reads('a'), read);
    await goBack(t);
    expect(reads('a'), read + 1);
  });

  /// Makes the job [next] a turn of the session that starts with [first].
  void chain(String first, String next) {
    server.jobs[first]!['chat_next'] = next;
    for (final id in [first, next]) {
      server.jobs[id]!.addAll({
        'chat_jobs': [first, next],
        'chat_title': 'Task $first'
      });
    }
  }

  testWidgets('the turns of a session share one row under its first name',
      (t) async {
    chain('a', 'b');
    server.jobs['c'] = job('c', day: '19');
    await launch(t);
    expect(bar('Task a'), findsOneWidget);
    expect(find.text('Answer b'), findsOneWidget);
    await showList(t);
    expect(row('Task a'), findsOneWidget);
    expect(row('Task b'), findsNothing);
    expect(row('Task c'), findsOneWidget);

    // Deleting the session deletes its turns, the newest one first.
    effects['jobs/b/delete'] = () => server.jobs.remove('b');
    effects['jobs/a/delete'] = () => server.jobs.remove('a');
    await act(t, 'Task a', 'Session actions', 'Delete');
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect([
      for (final call in server.calls)
        if (call.url.path.endsWith('/delete')) call.url.path
    ], [
      '/api/coding/jobs/b/delete',
      '/api/coding/jobs/a/delete'
    ]);
    expect(tree().all.any((p) => p.id == 'a' || p.id == 'b'), isFalse);
    expect(bar('Task c'), findsOneWidget);
  });

  testWidgets('a reply stays in the row of its session', (t) async {
    server.jobs.remove('b');
    server.continued = 'b';
    effects['jobs/a/messages'] = () {
      server.jobs['b'] = job('b', day: '21');
      chain('a', 'b');
    };
    await launch(t);
    await t.enterText(find.byType(TextField), 'Lets do A');
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await t.pumpAndSettle();
    expect(sent('jobs/a/messages'), 1);
    expect(find.text('Answer b'), findsOneWidget);
    expect(bar('Task a'), findsOneWidget);
    await showList(t);
    expect(row('Task a'), findsOneWidget);
    expect(row('Task b'), findsNothing);
  });

  testWidgets('a session deletes all its turns before the list has the new one',
      (t) async {
    server.jobs.remove('b');
    server.continued = 'b';
    await launch(t);
    // The list stays as it was before the reply.
    server.answers['coding/state'] = (
      {
        'jobs': [job('a')]
      },
      200
    );
    effects['jobs/a/messages'] = () {
      server.jobs['b'] = job('b', day: '21');
      chain('a', 'b');
    };
    await t.enterText(find.byType(TextField), 'Lets do A');
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await t.pumpAndSettle();
    expect(find.text('Answer b'), findsOneWidget);
    await act(t, 'Task a', 'Session actions', 'Delete');
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect((sent('jobs/b/delete'), sent('jobs/a/delete')), (1, 1));
  });

  testWidgets('a spinner waits for 200 ms', (t) async {
    await t.pumpWidget(const Later(SizedBox(key: ValueKey('wait'))));
    final spinner = find.byKey(const ValueKey('wait'));
    await t.pump(const Duration(milliseconds: 199));
    expect(spinner, findsNothing);
    await t.pump(const Duration(milliseconds: 1));
    expect(spinner, findsOneWidget);
  });

  test('only a large answer is read on another thread', () async {
    final read = readAside;
    addTearDown(() => readAside = read);
    var aside = 0;
    readAside = (answer) {
      aside++;
      return read(answer);
    };
    var text = 'ñ';
    final worker = Worker(origin,
        token: 'session',
        client: MockClient((_) async =>
            http.Response.bytes(utf8.encode(jsonEncode({'text': text})), 200)));
    addTearDown(worker.client.close);
    expect(await worker.request('/coding/state'), {'text': text});
    expect(aside, 0);
    text = 'ñ' * largeAnswer;
    expect(await worker.request('/coding/state'), {'text': text});
    expect(aside, 1);
  });
}

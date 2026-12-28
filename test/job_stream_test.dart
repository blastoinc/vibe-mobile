import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/coding.dart';
import 'package:vibe_mobile/core/i18n/date_time_format.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/job_stream.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';

import 'coding_chat_test.dart' show FakeCoding, origin;
import 'domain_test.dart' show FakePush;

/// The Coding routes with an event stream for each session.
class LiveCoding extends FakeCoding {
  final streams = <StreamController<List<int>>>[];
  bool streaming = true;

  http.Client get client => MockClient.streaming((request, body) async {
        final r = http.Request(request.method, request.url)
          ..headers.addAll(request.headers)
          ..bodyBytes = await body.toBytes();
        if (streaming && r.url.path.endsWith('/stream')) {
          calls.add(r);
          final stream = StreamController<List<int>>();
          streams.add(stream);
          return http.StreamedResponse(stream.stream, 200,
              headers: {'content-type': 'text/event-stream; charset=utf-8'});
        }
        final answer = await call(r);
        return http.StreamedResponse(
            Stream.value(answer.bodyBytes), answer.statusCode,
            headers: answer.headers);
      });

  void say(String text) => streams.last.add(utf8.encode(text));

  /// Changes a job and tells the stream.
  void change(String id, Json data) {
    jobs[id] = {...jobs[id]!, ...data};
    say('event: job\ndata: ${jsonEncode(jobs[id])}\n\n');
  }
}

void main() {
  late LiveCoding server;
  setUpAll(initializeDates);
  setUp(() => server = LiveCoding()
    ..listing = true
    ..jobs['a'] = {
      'task_id': 'a',
      'title': 'Task a',
      'status': 'running',
      'chat_messages': ['Add a cart']
    });

  // An open session that runs shows a spinner, so it never settles.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> launch(WidgetTester t, {String language = 'en'}) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    // The ring of a running session stands still, so that frames settle.
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    SharedPreferences.setMockInitialValues(
        {'active': origin, 'preferred_language': language});
    final box = Inbox(await SharedPreferences.getInstance(), FakePush());
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) =>
            Worker(url, token: 'session', client: server.client)));
    await settle(t);
  }

  Future<void> soon(WidgetTester t) async {
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> wait(WidgetTester t, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await t.pump(const Duration(seconds: 1));
    }
  }

  /// The latest session is open already.
  Future<void> open(WidgetTester t, String title) async {
    if (find.widgetWithText(AppBar, title).evaluate().isNotEmpty) return;
    await t.tap(find.byIcon(Icons.menu));
    await settle(t);
    await t.tap(find.text(title));
    await settle(t);
  }

  Future<void> phone(WidgetTester t, String state) =>
      t.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/lifecycle',
          const StringCodec().encodeMessage('AppLifecycleState.$state'),
          (_) {});

  int reads() => server.to('GET', 'jobs/a').length;
  int lists() => server.to('GET', 'state').length;

  test('a finished text stays until the next one starts', () {
    String? next(String? last, Json job) =>
        CodingSession.read({'task_id': 'a', 'status': 'running', ...job})
            .writing(last);
    Json said(String text) => {
          'events': [
            {'type': 'message', 'summary': 'Earlier'},
            {'type': 'assistant_message', 'summary': text},
            {'type': 'command', 'summary': 'npm test'},
            {'type': 'message'}
          ]
        };
    expect(next(null, {}), isNull);
    // Texts from before the session was opened do not show.
    expect(next(null, said('Hello')), isNull);
    expect(next(null, {'partial': 'I add'}), 'I add');
    expect(next('I add', {}), 'I add');
    expect(next('I add', said('I add a cart.')), 'I add a cart.');
    expect(next('I add a cart.', {'partial': 'Now'}), 'Now');
    expect(next('Now', said('Done with that.')), 'Done with that.');
    // Blasto Core shortens a long text once it is finished.
    final long = 'word ' * 600;
    expect(next(long, said('${long.substring(0, 1900)}…')), long);
    expect(next('I add', {'status': 'completed', 'partial': 'I'}), isNull);
  });

  testWidgets('a stream arrives in pieces and connects again', (t) async {
    final seen = <String>[];
    var ends = 0;
    final stream = JobStream(
        Worker(origin, token: 'session', client: server.client), 'a b',
        onJob: (session) => seen.add(session.partial), onEnd: () => ends++);
    await t.pump();
    final call = server.calls.single;
    // The session goes to the workspace in a header, never in the URL.
    expect('${call.url}',
        '$origin/api/coding/jobs/a%20b/stream?project=default');
    expect(call.headers['Authorization'], 'Bearer session');
    expect(stream.open, isFalse);
    for (final byte in utf8.encode('retry: 1000\n\n: waiting\n\nevent: job\n'
        'data: {"task_id":"a b","partial":"¡Añadiendo!"}\n\n')) {
      server.streams.last.add([byte]);
    }
    await t.pump();
    expect(seen, ['¡Añadiendo!']);
    expect(stream.open, isTrue);

    server.streams.last.close();
    await t.pump(const Duration(seconds: 1));
    expect(server.streams, hasLength(1));
    await t.pump(const Duration(seconds: 1));
    expect(server.streams, hasLength(2));
    expect(ends, 0);

    // A comment proves that the server is there, and silence that it is not.
    await t.pump(const Duration(seconds: 20));
    server.say(': waiting\n\n');
    await t.pump(const Duration(seconds: 20));
    expect(ends, 0);
    await t.pump(const Duration(seconds: 5));
    expect(ends, 1);
    expect(server.streams.last.hasListener, isFalse);
    await t.pump(const Duration(minutes: 1));
    expect(server.streams, hasLength(2));
  });

  for (final language in ['en', 'es']) {
    testWidgets('a running session shows what it writes in $language',
        (t) async {
      await launch(t, language: language);
      await open(t, 'Task a');
      server.change('a', {'partial': 'Adding the'});
      await settle(t);
      expect(find.text('Adding the'), findsOneWidget);

      final before = (reads(), lists());
      for (var i = 0; i < 3; i++) {
        server.say(': waiting\n\n');
        await wait(t, 10);
      }
      expect(server.streams, hasLength(1));
      expect((reads(), lists()), (before.$1, before.$2 + 2));

      server.change('a', {'partial': 'Adding the cart'});
      await soon(t);
      expect(find.text('Adding the'), findsNothing);
      final text = find.text('Adding the cart');
      expect(text, findsOneWidget);
      expect(
          find.ancestor(
              of: text,
              matching: find.byWidgetPredicate((widget) =>
                  widget is Semantics && widget.properties.liveRegion == true)),
          findsNothing);

      server.change('a', {
        'partial': null,
        'events': [
          {'type': 'message', 'summary': 'Adding the cart now.'}
        ]
      });
      await soon(t);
      expect(find.text('Adding the cart now.'), findsOneWidget);

      server.change('a', {'status': 'completed', 'report': 'All done.'});
      await t.pumpAndSettle();
      expect(find.text('Adding the cart now.'), findsNothing);
      expect(find.text('All done.'), findsOneWidget);
      expect(server.streams.single.hasListener, isFalse);
      expect(lists(), before.$2 + 3);
      await wait(t, 10);
      expect(server.streams, hasLength(1));
      // The list showed the new status, so the session was read once more.
      expect(reads(), before.$1 + 1);
    });
  }

  testWidgets('the stream follows the session into its next job', (t) async {
    await launch(t);
    await open(t, 'Task a');
    server.jobs['b'] = {
      'task_id': 'b',
      'title': 'Task a',
      'status': 'running',
      'chat_messages': ['And a checkout']
    };
    server.change('a', {'status': 'completed', 'chat_next': 'b'});
    server.say('event: end\ndata: {"reason":"settled"}\n\n');
    await settle(t);
    expect(find.text('And a checkout'), findsOneWidget);
    expect(server.streams, hasLength(2));
    expect(server.to('GET', 'jobs/b/stream'), hasLength(1));
    expect(server.streams.first.hasListener, isFalse);
  });

  testWidgets('a session without a stream is read again', (t) async {
    server.streaming = false;
    await launch(t);
    await open(t, 'Task a');
    final before = reads();
    await wait(t, 10);
    expect(reads(), before + 5);
    expect(server.to('GET', 'jobs/a/stream'), hasLength(1));
    server.jobs['a']!['partial'] = 'Adding the cart';
    await wait(t, 30);
    expect(find.text('Adding the cart'), findsOneWidget);
    expect(server.to('GET', 'jobs/a/stream'), hasLength(2));
  });

  testWidgets('a stream that ends is replaced after a pause', (t) async {
    await launch(t);
    await open(t, 'Task a');
    server.change('a', {});
    await settle(t);
    final before = reads();
    server.say('event: end\ndata: {"reason":"error"}\n\n');
    await wait(t, 3);
    expect(reads(), before);
    await wait(t, 2);
    expect(reads(), before + 1);
    expect(server.streams, hasLength(1));
    await wait(t, 2);
    expect(server.streams, hasLength(2));
    server.change('a', {});
    await wait(t, 1);
    final after = reads();
    await wait(t, 10);
    expect(reads(), after);
  });

  testWidgets('large changes arrive in order and none is lost at the end',
      (t) async {
    final read = readAside, waiting = <Completer<void>>[];
    addTearDown(() => readAside = read);
    await launch(t);
    await open(t, 'Task a');
    readAside = (answer) async {
      if (answer is! String) {
        return jsonDecode(utf8.decode(answer as List<int>));
      }
      final gate = Completer<void>();
      waiting.add(gate);
      await gate.future;
      return jsonDecode(answer);
    };
    Future<void> next() async {
      waiting.removeLast().complete();
      await soon(t);
    }

    server.change('a', {'extra': 'x' * largeAnswer, 'partial': 'One'});
    server.change('a', {'partial': 'Two'});
    server.change('a', {'partial': 'Three'});
    await soon(t);
    expect(waiting, hasLength(1));
    expect(find.text('One'), findsNothing);
    await next();
    expect(find.text('One'), findsOneWidget);
    // Only the newest of those that waited is read.
    expect(waiting, hasLength(1));
    await next();
    expect(find.text('Three'), findsOneWidget);
    expect(waiting, isEmpty);

    server.change('a',
        {'status': 'completed', 'partial': null, 'report': 'All done.'});
    server.say('event: end\ndata: {"reason":"settled"}\n\n');
    await soon(t);
    expect(find.text('All done.'), findsNothing);
    await next();
    expect(find.text('All done.'), findsOneWidget);
    expect(server.streams.single.hasListener, isFalse);
  });

  testWidgets('nothing is followed out of sight', (t) async {
    server.jobs['b'] = {
      'task_id': 'b',
      'title': 'Task b',
      'status': 'completed',
      'report': 'Done b'
    };
    await launch(t);
    await open(t, 'Task a');
    server.change('a', {});
    await settle(t);
    await phone(t, 'paused');
    await t.pump();
    expect(server.streams.single.hasListener, isFalse);
    final asleep = server.calls.length;
    await wait(t, 60);
    expect(server.calls, hasLength(asleep));

    await phone(t, 'resumed');
    await settle(t);
    expect(server.streams, hasLength(2));
    server.change('a', {'partial': 'Adding the cart'});
    await settle(t);
    expect(find.text('Adding the cart'), findsOneWidget);

    await open(t, 'Task b');
    expect(find.text('Done b'), findsOneWidget);
    expect(find.text('Adding the cart'), findsNothing);
    expect(server.streams.last.hasListener, isFalse);

    await open(t, 'Task a');
    expect(server.streams, hasLength(3));
    await t.pumpWidget(const SizedBox());
    expect(server.streams.last.hasListener, isFalse);
  });

  testWidgets('nothing is followed behind another page of the app', (t) async {
    server.jobs['a']!['repo'] = 'blastoinc/vibe';
    server.answers['coding/github/pulls'] = ([], 200);
    await launch(t);
    await open(t, 'Task a');
    Future<void> settings() async {
      await t.tap(find.byIcon(Icons.menu));
      await settle(t);
      await t.tap(find.byIcon(Icons.settings_outlined));
      await settle(t);
    }

    Future<void> repository() async {
      await t.tap(find.textContaining('vibe · main'));
      await settle(t);
    }

    for (final (page, text) in [
      (settings, 'Adding the cart'),
      (repository, 'Adding the checkout')
    ]) {
      server.change('a', {});
      await settle(t);
      final streams = server.streams.length;
      await page();
      expect(find.byType(BackButton), findsOneWidget);
      expect(server.streams.last.hasListener, isFalse);

      // The list goes on, and what it says does not read the session.
      final before = (reads(), lists());
      server.jobs['a']!['status'] = 'waiting';
      await wait(t, 10);
      server.jobs['a']!.addAll({'status': 'running', 'partial': text});
      await wait(t, 10);
      await phone(t, 'paused');
      await phone(t, 'resumed');
      await settle(t);
      expect(reads(), before.$1);
      expect(lists(), greaterThan(before.$2 + 3));
      expect(server.streams, hasLength(streams));

      await t.tap(find.byType(BackButton));
      await settle(t);
      expect(find.text(text), findsOneWidget);
      expect(reads(), before.$1 + 1);
      expect(server.streams, hasLength(streams + 1));
      server.change('a', {'partial': '$text now'});
      await settle(t);
      expect(find.text('$text now'), findsOneWidget);
    }
  });

  testWidgets('a full-screen page stops the reads, and a sheet does not',
      (t) async {
    server.jobs['a'] = {
      'task_id': 'a',
      'title': 'Task a',
      'status': 'needs_human',
      'human_question': {
        'question': 'Which one?',
        'options': ['A', 'B']
      },
      'pr_url': 'https://github.com/blastoinc/vibe/pull/7'
    };
    await launch(t);
    await open(t, 'Task a');
    // An open pull request is read again every 10 seconds.
    var before = reads();
    await t.tap(find.byTooltip('Accounts'));
    await wait(t, 10);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(reads(), before + 1);
    await t.tapAt(const Offset(10, 10));
    await settle(t);
    expect(find.byType(BottomSheet), findsNothing);

    await t.tap(find.text('Choose an option'));
    await wait(t, 3);
    before = reads();
    await wait(t, 30);
    expect(reads(), before);
    await t.tap(find.byType(BackButton));
    await settle(t);
    expect(reads(), before + 1);
    await wait(t, 10);
    expect(reads(), before + 2);
  });

  testWidgets('a session is followed again after the license is renewed',
      (t) async {
    await launch(t);
    await open(t, 'Task a');
    server.answers['coding/state'] = ({'code': 'LICENSE_SUSPENDED'}, 402);
    await wait(t, 10);
    expect(find.text('License suspended'), findsOneWidget);
    expect(server.streams.single.hasListener, isFalse);

    server.answers
      ..remove('coding/state')
      ..['app-switcher'] = (
        {
          'api_version': '1',
          'switcher': {
            'current_app': 'vibe',
            'revision': 1,
            'entitled_apps': <Object>[]
          }
        },
        200
      );
    final before = reads();
    await t.tap(find.text('Retry'));
    await settle(t);
    expect(find.text('License suspended'), findsNothing);
    expect(reads(), before + 1);
    expect(server.streams, hasLength(2));
  });

  testWidgets('the text waits while a person reads further up', (t) async {
    server.jobs['a']!['chat_history'] = [
      for (var i = 0; i < 30; i++)
        {
          'messages': ['Ask $i'],
          'report': 'Reply $i'
        }
    ];
    await launch(t);
    await open(t, 'Task a');
    server.change('a', {'partial': 'One'});
    await settle(t);
    final list = find.ancestor(
        of: find.text('One'), matching: find.byType(ListView));
    await t.drag(list, const Offset(0, 100));
    await settle(t);
    final place = t.getTopLeft(find.text('Reply 29'));
    server.change('a', {'partial': 'One\n\nTwo'});
    await settle(t);
    expect(find.text('One'), findsOneWidget);
    expect(find.text('Two'), findsNothing);
    expect(t.getTopLeft(find.text('Reply 29')), place);

    // Back at the end, the rest shows without another change.
    await t.drag(list, const Offset(0, -200));
    await settle(t);
    expect(find.text('Two'), findsOneWidget);
    server.change('a', {'partial': 'One two three'});
    await settle(t);
    expect(find.text('One two three'), findsOneWidget);
  });
}

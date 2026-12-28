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
import 'package:vibe_mobile/chat.dart';
import 'package:vibe_mobile/coding.dart';
import 'package:vibe_mobile/coding_view.dart';
import 'package:vibe_mobile/core/i18n/date_time_format.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/saved_sessions.dart';
import 'package:vibe_mobile/server.dart';

import 'coding_chat_test.dart' show FakeCoding, origin;
import 'core_sso_test.dart' as sso;
import 'domain_test.dart' show FakePush;
import 'helpers.dart';

Json account(String id, String name,
        {String refresh = '', String identity = ''}) =>
    {
      'id': id,
      'blastoUrl': origin,
      'email': '$name@example.com',
      'displayName': name,
      'accessToken': 'token-$id',
      'refreshToken': refresh,
      'idToken': identity,
      'expiresAt': '2026-01-01T12:00:00Z',
      'addedAt': '2026-01-01T11:00:00Z',
    };

Json job(String id, String title, {String day = '20'}) => {
      'task_id': id,
      'title': title,
      'status': 'completed',
      'updated_at': '2026-12-${day}T12:00:00Z',
      'chat_messages': ['Question $id'],
      'report': 'Answer $id',
    };

/// Passes requests on. A request can only be sent once, so this sends a copy.
Future<http.Response> Function(http.Request) through(http.Client client) =>
    (r) async => http.Response.fromStream(
        await client.send(http.Request(r.method, r.url)
          ..followRedirects = r.followRedirects
          ..headers.addAll(r.headers)
          ..bodyBytes = r.bodyBytes));

String tree(Map<String, String> sessions) =>
    jsonEncode(Project('root', '', subprojects: [
      for (final MapEntry(:key, :value) in sessions.entries) Project(key, value)
    ]));

void main() {
  late Inbox box;
  late FakeCoding server;
  late Directory folder;
  late SavedSessions copies;

  /// Holds every answer of the server until it completes.
  Completer<void>? gate;

  setUpAll(initializeDates);
  setUp(() {
    server = FakeCoding()..listing = true;
    folder = Directory.systemTemp.createTempSync('launch');
    copies = SavedSessions(folder.path);
    gate = null;
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Future<void> save(Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    box = Inbox(await SharedPreferences.getInstance(), FakePush());
  }

  Map<String, Object> accounts(List<Json> list,
          {String? active, String language = 'en'}) =>
      {
        'active': origin,
        'preferred_language': language,
        'blasto_accounts_v1': jsonEncode(
            {'activeAccountId': active ?? list.first['id'], 'accounts': list}),
      };

  Future<void> launch(WidgetTester t,
      {Future<http.Response> Function(http.Request)? answer}) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(VibeApp(box, () async => null,
        copies: copies,
        browse: (_) async => true,
        factory: (url) => Worker(url, client: MockClient((r) async {
              final reply = (answer ?? server.call)(r);
              await gate?.future;
              return reply;
            }))));
    await t.pumpAndSettle();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  }

  Future<void> confirm(WidgetTester t) async {
    gate!.complete();
    gate = null;
    await t.pumpAndSettle();
  }

  /// Leaves the app and comes back, as the phone tells it.
  Future<void> background(WidgetTester t) async {
    for (final state in ['paused', 'resumed']) {
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/lifecycle',
          const StringCodec().encodeMessage('AppLifecycleState.$state'),
          (_) {});
    }
    await t.pumpAndSettle();
  }

  bool signed(http.Request r) => r.headers.containsKey('Authorization');
  Finder row(String title) => find.widgetWithText(ListTile, title);
  Finder bar(String title) => find.widgetWithText(AppBar, title);

  List<String> coding() => [
        for (final r in server.calls)
          if (r.url.path.startsWith('/api/coding/')) r.url.path.substring(12)
      ];

  void bootstrap({String? open}) => server.answers['coding/bootstrap'] = (
        {
          'projects': {
            'projects': [
              {'id': 'default', 'repos': <String>[]}
            ]
          },
          'state': {'jobs': server.jobs.values.toList()},
          'job': open == null ? null : server.jobs[open],
        },
        200
      );

  test('a copy keeps the newest whole turns and nothing to act on', () {
    final session = CodingSession.read({
      ...job('a', 'Task a'),
      'status': 'running',
      'partial': 'Half an answer',
      'provider': 'claude',
      'resolved': {'model': 'opus', 'family': 'Claude', 'speed': 'deep'},
      'chat_history': [
        for (var i = 0; i < 30; i++)
          {
            'messages': ['Ask $i'],
            'attachments': [
              [
                {'id': 'f$i', 'name': 'plan$i.pdf'}
              ]
            ],
            'report': 'Reply $i',
            'status': 'finished',
          }
      ],
      'chat_queue': [
        {'id': 'q', 'text': 'Queued'}
      ],
      'review': {'version': 'v1'},
      'pr_url': 'https://github.com/blastoinc/vibe/pull/7',
    });
    final text = jsonEncode(session.copy);
    for (final part in ['Half', 'Queued', 'v1', 'pull/7', 'running']) {
      expect(text, isNot(contains(part)));
    }
    final copy = CodingSession.read(jsonDecode(text));
    expect(copy.id, 'a');
    expect(copy.job.title, 'Task a');
    expect(copy.model, session.model);
    expect(copy.live, isFalse);
    expect(copy.history, hasLength(9));
    final strings = lookupAppLocalizations(const Locale('en'));
    List<String> shown(CodingSession session) => [
          for (final message in sessionMessages(strings, session, 'Claude'))
            '${message.text} ${message.files.map((file) => file.name)}'
        ];
    expect(shown(copy), hasLength(keptMessages));
    expect(shown(copy), shown(session).take(keptMessages));

    // A turn is never cut in the middle.
    expect(
        CodingSession.read({
          'task_id': 'b',
          'chat_messages': ['x' * (keptCharacters + 1)],
        }).copy,
        isNull);
    List<String> asks(int count) => [for (var i = 0; i < count; i++) 'Ask $i'];
    for (final (count, kept) in [
      (keptMessages, isNotNull),
      (keptMessages + 1, isNull)
    ]) {
      expect(
          CodingSession.read({'task_id': 'd', 'chat_messages': asks(count)})
              .copy,
          kept);
    }
    expect(CodingSession.read({'task_id': 'c'}).copy, isNull);
  });

  test('copies belong to one account and one workspace', () {
    copies.write('a1', origin, '[{"task_id":"a"}]');
    copies.write('a2', origin, '[{"task_id":"b"}]');
    expect(copies.read('a1', origin).single['task_id'], 'a');
    expect(copies.read('a1', 'https://vibe.example.com'), isEmpty);
    copies.forget('a1');
    expect(copies.read('a1', origin), isEmpty);
    expect(copies.read('a2', origin).single['task_id'], 'b');
    copies.prune(['a1']);
    expect(copies.read('a2', origin), isEmpty);
    copies.write('a1', origin, 'not JSON');
    expect(copies.read('a1', origin), isEmpty);
    // Nobody can read the names of accounts in the folder.
    copies.write('session:ada@example.com', origin, '[]');
    expect(
        folder.listSync(recursive: true).where((f) => f.path.contains('ada')),
        isEmpty);
  });

  for (final language in ['en', 'es']) {
    final strings = lookupAppLocalizations(Locale(language));

    group('launch in $language', () {
      testWidgets('saved sessions show before any answer', (t) async {
        for (final (id, day) in [('a', '20'), ('b', '21')]) {
          server.jobs[id] = job(id, 'Task $id', day: day);
        }
        bootstrap(open: 'b');
        await save({
          ...accounts([account('a1', 'Ada')], language: language),
          'tree:$origin|a1': tree({'b': 'Task b', 'a': 'Task a'}),
          'coding-listed:$origin|a1': ['b', 'a'],
          'lists-by-account': true,
        });
        gate = Completer();
        await launch(t);
        await openSessions(t);
        double top(String title) => t.getTopLeft(row(title)).dy;
        expect(top('Task b'), lessThan(top('Task a')));
        // The list can only be read, and nothing goes out for the account.
        final menus = find.widgetWithIcon(IconButton, Icons.more_horiz);
        expect(menus, findsNWidgets(2));
        for (final menu in t.widgetList<IconButton>(menus)) {
          expect(menu.onPressed, isNull);
        }
        expect(server.calls, isNotEmpty);
        expect(server.calls.where(signed), isEmpty);
        expect(server.calls.where((r) => r.url.path.contains('coding')),
            isEmpty);

        await confirm(t);
        expect(top('Task b'), lessThan(top('Task a')));
        final reads = server.calls
            .where((r) => r.url.path.startsWith('/api/coding/'))
            .toList();
        expect(reads.single.url.path, '/api/coding/bootstrap');
        expect(reads.single.headers['Authorization'], 'Bearer token-a1');
        expect(t.takeException(), isNull);
      });

      testWidgets('the latest session opens on its own', (t) async {
        for (final (id, day) in [('a', '20'), ('b', '21'), ('c', '22')]) {
          server.jobs[id] = job(id, 'Task $id', day: day);
        }
        server.jobs['c']!['archived_at'] = '2026-12-23T12:00:00Z';
        server.jobs['d'] = {
          ...job('d', 'Task d', day: '23'),
          'review': {'trashed': true}
        };
        bootstrap(open: 'b');
        final both = [account('a1', 'Ada'), account('a2', 'Bob')];
        final bob = FakeCoding()
          ..listing = true
          ..jobs['x'] = job('x', 'Plan of Bob');
        await save(accounts(both, language: language));
        await launch(t,
            answer: (r) => (r.headers['Authorization'] == 'Bearer token-a2'
                    ? bob
                    : server)
                .call(r));
        expect(bar('Task b'), findsOneWidget);
        expect(find.text('Answer b'), findsOneWidget);
        // It came with the list, so nothing else was asked for.
        expect(coding(), ['bootstrap']);
        expect(server.to('GET', 'bootstrap').single.url.queryParameters,
            {'project': 'default', 'include_archived': '1'});

        await openSettings(t);
        await t.ensureVisible(find.text('Bob'));
        await t.tap(find.text('Bob'));
        await t.pumpAndSettle();
        expect(bar('Plan of Bob'), findsOneWidget);
        expect(find.text('Answer x'), findsOneWidget);
      });

      testWidgets('the last session shows until the server names the latest',
          (t) async {
        for (final (id, day) in [('a', '20'), ('b', '21')]) {
          server.jobs[id] = job(id, 'Task $id', day: day);
        }
        bootstrap(open: 'b');
        await save({
          ...accounts([account('a1', 'Ada')], language: language),
          'tree:$origin|a1': tree({'a': 'Task a'}),
          'coding-listed:$origin|a1': ['a'],
          'lists-by-account': true,
        });
        copies.write('a1', origin, jsonEncode([server.jobs['a']]));
        final slow = Completer<void>();
        gate = Completer();
        await launch(t, answer: (r) async {
          final reply = await server.call(r);
          if (r.url.path.startsWith('/api/coding/')) await slow.future;
          return reply;
        });
        // Nothing said shows before the account is confirmed.
        expect(bar('Task a'), findsOneWidget);
        expect(find.byType(ChatOutline), findsOneWidget);
        expect(find.text('Answer a'), findsNothing);
        expect(server.calls.where(signed), isEmpty);

        await confirm(t);
        expect(find.byType(ChatOutline), findsNothing);
        expect(find.text('Answer a'), findsOneWidget);

        slow.complete();
        await t.pumpAndSettle();
        expect(bar('Task b'), findsOneWidget);
        expect(find.text('Answer b'), findsOneWidget);
        expect(find.text('Answer a'), findsNothing);
        expect(coding(), ['bootstrap']);
      });

      testWidgets('what someone begins at launch stays', (t) async {
        server.jobs['b'] = job('b', 'Task b');
        await save(accounts([account('a1', 'Ada')], language: language));
        for (final typing in [true, false]) {
          // The server does not know a session that has no message yet.
          bootstrap(open: typing ? 'b' : null);
          gate = Completer();
          await launch(t);
          if (typing) {
            await t.enterText(find.byType(TextField), 'Keep me');
          } else {
            await t.tap(find.byTooltip(strings.newSession));
          }
          await t.pump();
          await confirm(t);
          expect(find.text('Keep me'), typing ? findsOneWidget : findsNothing);
          expect(bar('Task b'), findsNothing);
          expect(find.text('Answer b'), findsNothing);
          await openSessions(t);
          expect(row('Task b'), findsOneWidget);
          await close(t);
          // So that the next start is a first visit again.
          await box.prefs.remove('coding-listed:$origin|a1');
        }
      });

      testWidgets('typed words stay while the account is checked', (t) async {
        await save(accounts([account('a1', 'Ada')], language: language));
        gate = Completer();
        await launch(t);
        await t.enterText(find.byType(TextField), 'Keep me');
        await t.pump();
        await t.tap(find.byTooltip(strings.send));
        await t.pumpAndSettle();
        expect(server.calls.where(signed), isEmpty);
        await confirm(t);
        expect(find.text('Keep me'), findsOneWidget);
        expect(server.to('POST', 'tasks/submit'), isEmpty);
        await t.tap(find.byTooltip(strings.send));
        // The ring of a running session never settles.
        for (var i = 0; i < 8; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(server.to('POST', 'tasks/submit'), hasLength(1));
        await close(t);
      });

      testWidgets('a notification opens its session after the check',
          (t) async {
        for (final id in ['a', 'b']) {
          server.jobs[id] = job(id, 'Task $id');
        }
        bootstrap(open: 'a');
        await save({
          ...accounts([account('a1', 'Ada')], language: language),
          'tree:$origin|a1': tree({'a': 'Task a', 'b': 'Task b'}),
          'lists-by-account': true,
        });
        gate = Completer();
        await launch(t);
        // Pages other than the session wait for the account too.
        box.receive({'id': 'n', 'projectId': 'a', 'tab': 'settings'},
            opened: true);
        await t.pumpAndSettle();
        expect(find.text('Task a'), findsOneWidget);
        expect(find.byType(BackButton), findsNothing);
        box.receive({'id': 'm', 'projectId': 'a', 'tab': 'workspace'},
            opened: true);
        await confirm(t);
        expect(find.text('Answer a'), findsOneWidget);
        final start = server.to('GET', 'bootstrap').single;
        expect(start.url.queryParameters,
            {'project': 'default', 'include_archived': '1', 'job': 'a'});
        expect(server.to('GET', 'jobs/a'), isEmpty);
      });

      testWidgets('opened sessions show at once until sign-out', (t) async {
        server.jobs['a'] = job('a', 'Task a');
        await save(accounts([account('a1', 'Ada')], language: language));
        await launch(t);
        expect(find.text('Answer a'), findsOneWidget);
        await background(t);
        await close(t);

        server.calls.clear();
        gate = Completer();
        await launch(t);
        await openSessions(t);
        await t.tap(row('Task a'));
        await t.pumpAndSettle();
        expect(find.text('Answer a'), findsOneWidget);
        expect(server.calls.where(signed), isEmpty);
        await confirm(t);
        expect(find.text('Answer a'), findsOneWidget);

        await openSettings(t);
        await t.ensureVisible(find.text(strings.signOut));
        await t.tap(find.text(strings.signOut));
        await t.pumpAndSettle();
        expect(find.text(strings.coreSignIn), findsOneWidget);
        expect(copies.read('a1', origin), isEmpty);
      });

      for (final (way, label) in [
        ('switching accounts', 'Bob'),
        ('adding an account', strings.addAnotherAccount),
        ('changing the workspace', strings.workspace),
      ]) {
        testWidgets('opened sessions stay after $way', (t) async {
          final both = [account('a1', 'Ada'), account('a2', 'Bob')];
          final ada = FakeCoding()
            ..listing = true
            ..jobs['a'] = job('a', 'Task a');
          Future<http.Response> answer(http.Request r) =>
              (r.headers['Authorization'] == 'Bearer token-a1' ? ada : server)
                  .call(r);
          await save(accounts(both, language: language));
          await launch(t, answer: answer);
          expect(find.text('Answer a'), findsOneWidget);
          expect(copies.read('a1', origin), isEmpty);
          await openSettings(t);
          await t.ensureVisible(find.text(label));
          await t.tap(find.text(label));
          await t.pumpAndSettle();
          expect(copies.read('a1', origin).single['task_id'], 'a');
          await close(t);

          await box.prefs.setString('blasto_accounts_v1',
              jsonEncode({'activeAccountId': 'a1', 'accounts': both}));
          ada.calls.clear();
          gate = Completer();
          await launch(t, answer: answer);
          await openSessions(t);
          await t.tap(row('Task a'));
          await t.pumpAndSettle();
          expect(find.text('Answer a'), findsOneWidget);
          expect(ada.calls, isEmpty);
          await confirm(t);
        });
      }

      testWidgets('switching to a refused account only deletes its copies',
          (t) async {
        final core = sso.Fake()..tokenError = 'invalid_grant';
        server.jobs['a'] = job('a', 'Task a');
        await save(accounts([
          account('a1', 'Ada'),
          account('a2', 'Bob', refresh: 'refresh-0', identity: sso.idToken())
        ], language: language));
        copies.write('a2', origin, '[{"task_id":"b"}]');
        final other = through(core.client);
        await launch(t,
            answer: (r) => r.headers['Authorization'] == 'Bearer token-a1'
                ? server.call(r)
                : other(r));
        expect(find.text('Answer a'), findsOneWidget);
        await openSettings(t);
        await t.tap(find.text('Bob'));
        await t.pumpAndSettle();
        expect(find.text(strings.coreSignIn), findsOneWidget);
        expect(copies.read('a2', origin), isEmpty);
        expect(copies.read('a1', origin).single['task_id'], 'a');
      });

      testWidgets('an account that Core refuses goes to sign-in', (t) async {
        final core = sso.Fake()..tokenError = 'invalid_grant';
        await save({
          ...accounts([
            account('a1', 'Ada', refresh: 'refresh-0', identity: sso.idToken())
          ], language: language),
          'tree:$origin|a1': tree({'a': 'Task a'}),
          'lists-by-account': true,
        });
        copies.write('a1', origin, '[{"task_id":"a"}]');
        gate = Completer();
        await launch(t, answer: through(core.client));
        await openSessions(t);
        expect(find.text('Task a'), findsOneWidget);
        await confirm(t);
        expect(find.text(strings.coreSignIn), findsOneWidget);
        expect(find.text('Task a'), findsNothing);
        expect(core.requests.where(signed), isEmpty);
        expect(copies.read('a1', origin), isEmpty);
      });

      testWidgets('accounts never see the sessions of each other', (t) async {
        final people = {
          'a1': FakeCoding()
            ..listing = true
            ..jobs['a'] = job('a', 'Plan of Ada'),
          'a2': FakeCoding()
            ..listing = true
            ..jobs['b'] = job('b', 'Plan of Bob'),
        };
        Future<http.Response> answer(http.Request r) {
          final id = r.headers['Authorization']?.split('-').last;
          return (people[id] ?? server).call(r);
        }

        final both = [account('a1', 'Ada'), account('a2', 'Bob')];
        await save({
          ...accounts(both, language: language),
          // An older version kept one list for both.
          'tree:$origin': tree({'x': 'Plan of nobody'}),
        });
        await launch(t, answer: answer);
        await openSessions(t);
        expect(row('Plan of Ada'), findsOneWidget);
        expect(find.text('Plan of nobody'), findsNothing);
        await close(t);

        await box.prefs.setString('blasto_accounts_v1',
            jsonEncode({'activeAccountId': 'a2', 'accounts': both}));
        gate = Completer();
        await launch(t, answer: answer);
        await openSessions(t);
        expect(find.text('Plan of Ada'), findsNothing);
        await confirm(t);
        expect(find.text('Plan of Bob'), findsOneWidget);
        expect(find.text('Plan of Ada'), findsNothing);
      });
    });
  }

  testWidgets('one account takes over the list of an older version',
      (t) async {
    await save({
      ...accounts([account('a1', 'Ada')]),
      'tree:$origin': tree({'mine': 'My notes'}),
    });
    await launch(t);
    await openSessions(t);
    expect(find.text('My notes'), findsOneWidget);
  });

  testWidgets('a session that went on in a new job opens there', (t) async {
    server.jobs['next'] = job('next', 'Task a', day: '21');
    bootstrap(open: 'next');
    await save({
      ...accounts([account('a1', 'Ada')]),
      'tree:$origin|a1': tree({'a': 'Task a'}),
      'coding-listed:$origin|a1': ['a'],
      'lists-by-account': true,
    });
    await launch(t);
    expect(find.text('Answer next'), findsOneWidget);
    expect(coding(), ['bootstrap']);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await openSessions(t);
    expect(row('Task a'), findsOneWidget);
  });

  testWidgets('a last session that was archived elsewhere does not open',
      (t) async {
    for (final typing in [false, true]) {
      server.jobs['a'] = {
        ...job('a', 'Task a'),
        'archived_at': '2026-12-25T12:00:00Z'
      };
      bootstrap();
      await save({
        ...accounts([account('a1', 'Ada')]),
        'tree:$origin|a1': tree({'a': 'Task a'}),
        'coding-listed:$origin|a1': ['a'],
        'lists-by-account': true,
      });
      gate = Completer();
      await launch(t);
      expect(bar('Task a'), findsOneWidget);
      if (typing) await t.enterText(find.byType(TextField), 'Keep me');
      await confirm(t);
      // What was typed moves to a new session.
      expect(bar(typing ? 'New session' : 'My project'), findsOneWidget);
      expect(find.text('Keep me'), typing ? findsOneWidget : findsNothing);
      expect(find.text('Answer a'), findsNothing);
      await close(t);
    }
  });

  testWidgets('a last session that is gone gives way to a new one', (t) async {
    bootstrap();
    await save({
      ...accounts([account('a1', 'Ada')]),
      'tree:$origin|a1': tree({'a': 'Task a'}),
      'coding-listed:$origin|a1': ['a'],
      'lists-by-account': true,
    });
    await launch(t);
    expect(bar('My project'), findsOneWidget);
    expect(find.byType(ChatOutline), findsNothing);
    await openSessions(t);
    expect(find.text('Task a'), findsNothing);
  });

  testWidgets('a server without one answer is asked for each part', (t) async {
    server.jobs['a'] = job('a', 'Task a');
    await save(accounts([account('a1', 'Ada')]));
    await launch(t);
    for (final part in ['bootstrap', 'state', 'projects']) {
      expect(server.to('GET', part), hasLength(1));
    }
    expect(server.to('GET', 'jobs/a'), hasLength(1));
    expect(find.text('Answer a'), findsOneWidget);
    await openSessions(t);
    expect(row('Task a'), findsOneWidget);
  });

  testWidgets('a part that is missing is asked for again', (t) async {
    server.jobs['a'] = job('a', 'Task a');
    server.answers['coding/bootstrap'] = (
      {'projects': <String, Object>{}, 'state': null, 'job': null},
      200
    );
    await save(accounts([account('a1', 'Ada')]));
    await launch(t);
    expect(server.to('GET', 'state'), hasLength(1));
    expect(server.to('GET', 'projects'), isEmpty);
    expect(server.to('GET', 'jobs/a'), hasLength(1));
    expect(find.text('Answer a'), findsOneWidget);
    await openSessions(t);
    expect(row('Task a'), findsOneWidget);
  });
}

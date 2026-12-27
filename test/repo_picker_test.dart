import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/repo_picker.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/source.dart';

const origin = 'https://vibe.blasto.dev';

const listed = [
  {
    'full_name': 'blastoinc/vibe',
    'name': 'vibe',
    'owner': {'login': 'blastoinc'},
    'private': true,
    'html_url': 'https://github.com/blastoinc/vibe',
    'default_branch': 'main'
  },
  {
    'full_name': 'blastoinc/core',
    'name': 'core',
    'owner': 'blastoinc',
    'private': false,
    'html_url': 'https://github.com/blastoinc/core',
    'default_branch': 'master'
  }
];

http.Response jsonResponse(Object data, [int status = 200]) =>
    http.Response(jsonEncode(data), status,
        headers: {'content-type': 'application/json'});

Worker worker(Future<http.Response> Function(http.Request) handle) {
  final api = Worker(origin, token: 'session', client: MockClient(handle));
  addTearDown(api.client.close);
  return api;
}

Future<void> pumpPicker(WidgetTester tester, Worker? api,
    {String language = 'en',
    String initial = '',
    ValueChanged<String>? onChanged}) async {
  await tester.pumpWidget(MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
          body: Padding(
              padding: const EdgeInsets.all(16),
              child: RepoPicker(
                  worker: api,
                  project: 'root',
                  initialValue: initial,
                  onChanged: onChanged)))));
  await tester.pumpAndSettle();
}

void main() {
  test('repository payloads ignore unknown fields and default missing ones', () {
    final repo = GithubRepo.read({
      'full_name': 'blastoinc/vibe',
      'private': true,
      'extra': true,
    });
    expect(repo.fullName, 'blastoinc/vibe');
    expect(repo.private, isTrue);
    expect(repo.defaultBranch, isEmpty);
    expect(
        GithubRepo.read({'name': 'bots', 'owner': 'blastoinc'}).fullName,
        'blastoinc/bots');
    expect(GithubRepo.tryList(listed)!.map((item) => item.fullName),
        ['blastoinc/vibe', 'blastoinc/core']);
    expect(GithubRepo.tryList({'repos': listed})!.first.private, isTrue);
    expect(GithubRepo.tryList({'schedules': []}), isNull);
    final created = GithubRepo.fromCreate({
      'repo': {
        'full_name': 'blastoinc/notes',
        'name': 'notes',
        'owner': 'blastoinc',
        'private': true,
        'html_url': 'https://github.com/blastoinc/notes',
        'default_branch': 'main'
      },
      'full_name': 'blastoinc/notes',
      'private': true,
      'html_url': 'https://github.com/blastoinc/notes'
    });
    expect(created.fullName, 'blastoinc/notes');
    expect(created.private, isTrue);
  });

  test('lists coding repositories and falls back to the GitHub route', () async {
    final paths = <String>[];
    final api = worker((r) async {
      paths.add('${r.method} ${r.url.path}');
      expect(r.headers['Authorization'], 'Bearer session');
      if (r.url.path == '/api/coding/github/repos') {
        expect(r.url.queryParameters['project'], 'root');
        return jsonResponse(listed);
      }
      return http.Response('', 404);
    });
    final repos = await api.githubRepos(project: 'root');
    expect(repos!.map((item) => item.fullName),
        ['blastoinc/vibe', 'blastoinc/core']);
    expect(paths, ['GET /api/coding/github/repos']);

    paths.clear();
    final fallback = worker((r) async {
      paths.add('${r.method} ${r.url.path}');
      if (r.url.path == '/api/coding/github/repos') {
        return http.Response('', 404);
      }
      return jsonResponse({'repos': listed});
    });
    expect((await fallback.githubRepos())!.last.private, isFalse);
    expect(paths, [
      'GET /api/coding/github/repos',
      'GET /api/github/repos',
    ]);
  });

  test('creates a private repository and reads the 201 payload', () async {
    late http.Request request;
    final api = worker((r) async {
      request = r;
      return jsonResponse({
        'repo': {
          'full_name': 'blastoinc/notes',
          'name': 'notes',
          'owner': 'blastoinc',
          'private': true,
          'html_url': 'https://github.com/blastoinc/notes',
          'default_branch': 'main'
        },
        'full_name': 'blastoinc/notes',
        'private': true,
        'html_url': 'https://github.com/blastoinc/notes'
      }, 201);
    });
    final created = await api.createGithubRepo(
        name: 'notes', org: 'blastoinc', private: true);
    expect(request.method, 'POST');
    expect(request.url.path, '/api/coding/github/repos');
    expect(jsonDecode(request.body), {
      'name': 'notes',
      'org': 'blastoinc',
      'private': true,
      'auto_init': true
    });
    expect(created.fullName, 'blastoinc/notes');
  });

  testWidgets('search, privacy labels and create select the new repository',
      (t) async {
    String? selected;
    final calls = <http.Request>[];
    final api = worker((r) async {
      calls.add(r);
      if (r.method == 'POST') {
        return jsonResponse({
          'repo': {
            'full_name': 'blastoinc/notes',
            'name': 'notes',
            'owner': 'blastoinc',
            'private': true,
            'html_url': 'https://github.com/blastoinc/notes',
            'default_branch': 'main'
          },
          'full_name': 'blastoinc/notes',
          'private': true,
          'html_url': 'https://github.com/blastoinc/notes'
        }, 201);
      }
      return jsonResponse(listed);
    });
    await pumpPicker(t, api, onChanged: (value) => selected = value);
    await t.tap(find.byIcon(Icons.arrow_drop_down));
    await t.pumpAndSettle();
    expect(find.text('blastoinc/vibe'), findsOneWidget);
    expect(find.text('Private'), findsWidgets);
    expect(find.text('Public'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, 'core');
    await t.pumpAndSettle();
    expect(find.text('blastoinc/vibe'), findsNothing);
    expect(find.text('blastoinc/core'), findsOneWidget);
    await t.tap(find.text('Create new repository'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Repository name'), 'notes');
    await t.enterText(
        find.widgetWithText(TextField, 'Organization (optional)'), 'blastoinc');
    await t.tap(find.widgetWithText(FilledButton, 'Create new repository'));
    await t.pumpAndSettle();
    expect(selected, 'blastoinc/notes');
    expect(find.text('blastoinc/notes'), findsOneWidget);
    expect(calls.where((r) => r.method == 'POST'), hasLength(1));
  });

  testWidgets('manual entry remains when GitHub is unavailable', (t) async {
    String? selected;
    await pumpPicker(t, null, onChanged: (value) => selected = value);
    expect(find.byType(TextFormField), findsOneWidget);
    await t.enterText(find.byType(TextFormField), 'blastoinc/vibe');
    expect(selected, 'blastoinc/vibe');

    final api = worker((_) async => http.Response('', 404));
    await pumpPicker(t, api, language: 'es');
    expect(find.byType(TextFormField), findsOneWidget);
    expect(find.text('propietario/repositorio'), findsOneWidget);
  });

  testWidgets('source control dialog uses the picker', (t) async {
    RepoBinding? bound;
    final api = worker((r) async {
      if (r.url.path.endsWith('/github/repos')) return jsonResponse(listed);
      return jsonResponse([]);
    });
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: SourceView(
                worker: api,
                project: 'root',
                binding: const RepoBinding(VcsProvider.github, 'blastoinc/vibe',
                    others: ['blastoinc/core', 'blastoinc/bots']),
                onOpen: (_) {},
                onBind: (value) => bound = value))));
    await t.pumpAndSettle();
    await t.tap(find.text('blastoinc/vibe'));
    await t.pumpAndSettle();
    await t.tap(find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byIcon(Icons.arrow_drop_down)));
    await t.pumpAndSettle();
    await t.tap(find.text('blastoinc/core'));
    await t.pumpAndSettle();
    expect(
        t
            .widget<TextFormField>(find.descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(TextFormField)))
            .controller!
            .text,
        'master');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(bound!.repo, 'blastoinc/core');
    expect(bound!.defaultBranch, 'master');
    expect(bound!.others, ['blastoinc/bots']);
  });

  testWidgets('an old Bitbucket binding asks for a GitHub repository',
      (t) async {
    RepoBinding? bound;
    final paths = <String>[];
    final api = worker((r) async {
      paths.add(r.url.path);
      return jsonResponse(listed);
    });
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: SourceView(
                worker: api,
                project: 'root',
                binding:
                    const RepoBinding(VcsProvider.bitbucket, 'blastoinc/vibe'),
                onOpen: (_) {},
                onBind: (value) => bound = value))));
    await t.pumpAndSettle();
    expect(find.textContaining('listed for GitHub repositories'),
        findsOneWidget);
    expect(paths, isEmpty);
    await t.tap(find.text('blastoinc/vibe'));
    await t.pumpAndSettle();
    await t.tap(find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byIcon(Icons.arrow_drop_down)));
    await t.pumpAndSettle();
    await t.tap(find.text('blastoinc/core'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(bound!.provider, VcsProvider.github);
    expect(bound!.repo, 'blastoinc/core');
  });
}

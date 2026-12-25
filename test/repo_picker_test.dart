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

http.Response jsonBody(Object data, [int status = 200]) =>
    http.Response(jsonEncode(data), status,
        headers: {'content-type': 'application/json'});

Worker worker(Future<http.Response> Function(http.Request) handle) {
  final api = Worker('https://vibe.blasto.dev',
      token: 'session', client: MockClient(handle));
  addTearDown(api.client.close);
  return api;
}

Future<void> pumpPicker(WidgetTester tester, Widget child,
    {String language = 'en'}) async {
  await tester.pumpWidget(MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child)));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('GitHub repo parsing ignores unknown fields and missing values', () {
    expect(GitHubRepo.read('blastoinc/vibe').fullName, 'blastoinc/vibe');
    final repo = GitHubRepo.read({
      'full_name': 'blastoinc/core',
      'private': true,
      'owner': {'login': 'blastoinc'},
      'extra': true,
    });
    expect(repo.owner, 'blastoinc');
    expect(repo.private, isTrue);
    expect(repo.defaultBranch, isEmpty);
    expect(repo.hasDefaultBranch, isFalse);
    expect(
        GitHubRepo.read(
                {'full_name': 'blastoinc/core', 'default_branch': 'develop'})
            .hasDefaultBranch,
        isTrue);
    expect(
        GitHubRepo.list({
          'items': [
            {'name': 'vibe', 'owner': 'blastoinc', 'private': false},
            'skip',
            {'full_name': ''}
          ]
        }).single.fullName,
        'blastoinc/vibe');
    expect(
        GitHubRepo.read({
          'repo': {'full_name': 'blastoinc/bots'}
        }).fullName,
        'blastoinc/bots');
  });

  test('lists coding repos and falls back to /api/github/repos', () async {
    final paths = <String>[];
    final api = worker((r) async {
      paths.add('${r.method} ${r.url.path}');
      expect(r.headers['Authorization'], 'Bearer session');
      if (r.url.path == '/api/coding/github/repos') {
        return http.Response('', 404);
      }
      return jsonBody([
        {
          'full_name': 'blastoinc/vibe',
          'private': true,
          'default_branch': 'main'
        }
      ]);
    });
    final repos = await api.githubRepos(project: 'p1');
    expect(repos.single.fullName, 'blastoinc/vibe');
    expect(repos.single.private, isTrue);
    expect(paths, [
      'GET /api/coding/github/repos',
      'GET /api/github/repos',
    ]);
  });

  test('creates a private repository and reads the 201 payload', () async {
    late http.Request posted;
    final api = worker((r) async {
      posted = r;
      return jsonBody({
        'repo': {
          'full_name': 'blastoinc/mobile',
          'name': 'mobile',
          'owner': 'blastoinc',
          'private': true,
          'html_url': 'https://github.com/blastoinc/mobile',
          'default_branch': 'main'
        },
        'full_name': 'blastoinc/mobile',
        'private': true,
        'html_url': 'https://github.com/blastoinc/mobile'
      }, 201);
    });
    final created =
        await api.createGithubRepo(name: 'mobile', org: 'blastoinc');
    expect(created.fullName, 'blastoinc/mobile');
    expect(created.private, isTrue);
    expect(posted.method, 'POST');
    expect(posted.url.path, '/api/coding/github/repos');
    expect(jsonDecode(posted.body), {
      'name': 'mobile',
      'org': 'blastoinc',
      'private': true,
      'auto_init': true,
    });
  });

  testWidgets('search, visibility labels, create and select', (t) async {
    final calls = <http.Request>[];
    var selected = '';
    final api = worker((r) async {
      calls.add(r);
      if (r.method == 'POST') {
        return jsonBody({
          'repo': {
            'full_name': 'blastoinc/fresh',
            'name': 'fresh',
            'owner': 'blastoinc',
            'private': true,
            'html_url': 'https://github.com/blastoinc/fresh',
            'default_branch': 'main'
          },
          'full_name': 'blastoinc/fresh',
          'private': true,
          'html_url': 'https://github.com/blastoinc/fresh'
        }, 201);
      }
      return jsonBody([
        {'full_name': 'blastoinc/vibe', 'private': true},
        {'full_name': 'blastoinc/core', 'private': false},
      ]);
    });
    await pumpPicker(
        t,
        RepoPicker(
            worker: api,
            project: 'p1',
            labelText: 'Repository',
            onChanged: (value) => selected = value));
    await t.tap(find.byKey(repoPickerFieldKey));
    await t.pumpAndSettle();
    expect(find.text('blastoinc/vibe'), findsOneWidget);
    expect(find.text('Private'), findsOneWidget);
    expect(find.text('Public'), findsOneWidget);
    await t.enterText(find.byKey(repoPickerSearchKey), 'core');
    await t.pumpAndSettle();
    expect(find.text('blastoinc/vibe'), findsNothing);
    expect(find.text('blastoinc/core'), findsOneWidget);
    await t.tap(find.text('blastoinc/core'));
    await t.pumpAndSettle();
    expect(selected, 'blastoinc/core');

    selected = '';
    await t.tap(find.byKey(repoPickerFieldKey));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(repoPickerCreateKey));
    await t.tap(find.byKey(repoPickerCreateKey));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(repoPickerCreateNameKey));
    await t.enterText(find.byKey(repoPickerCreateNameKey), 'fresh');
    await t.enterText(find.byKey(repoPickerCreateOrgKey), 'blastoinc');
    await t.ensureVisible(find.byKey(repoPickerCreateSubmitKey));
    await t.tap(find.byKey(repoPickerCreateSubmitKey));
    await t.pumpAndSettle();
    expect(selected, 'blastoinc/fresh');
    expect(calls.last.method, 'POST');
    expect(jsonDecode(calls.last.body)['private'], isTrue);
    expect(jsonDecode(calls.last.body)['auto_init'], isTrue);
  });

  testWidgets('manual entry works offline and when GitHub is disconnected',
      (t) async {
    var selected = '';
    await pumpPicker(
        t,
        RepoPicker(
            labelText: 'Repository', onChanged: (value) => selected = value));
    await t.enterText(find.byKey(repoPickerManualKey), 'blastoinc/vibe');
    expect(selected, 'blastoinc/vibe');

    selected = '';
    final api =
        worker((r) async => http.Response('{"error":"no github"}', 403));
    await pumpPicker(
        t,
        RepoPicker(
            worker: api,
            labelText: 'Repository',
            onChanged: (value) => selected = value));
    await t.tap(find.byKey(repoPickerFieldKey));
    await t.pumpAndSettle();
    expect(find.text('GitHub is not connected. Enter owner/repo.'),
        findsOneWidget);
    await t.enterText(find.byKey(repoPickerManualKey), 'blastoinc/vibe');
    await t.tap(find.text('Use this repository'));
    await t.pumpAndSettle();
    expect(selected, 'blastoinc/vibe');
  });

  testWidgets('optional picker can clear a repository', (t) async {
    var selected = 'blastoinc/vibe';
    final api = worker((r) async => jsonBody([
          {'full_name': 'blastoinc/vibe', 'private': true}
        ]));
    await pumpPicker(
        t,
        RepoPicker(
            worker: api,
            allowEmpty: true,
            value: selected,
            labelText: 'Repository',
            onChanged: (value) => selected = value));
    await t.tap(find.byKey(repoPickerFieldKey));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(repoPickerClearKey));
    await t.tap(find.byKey(repoPickerClearKey));
    await t.pumpAndSettle();
    expect(selected, isEmpty);
  });

  testWidgets('source dialog shows the selected default branch', (t) async {
    RepoBinding? saved;
    final api = worker((r) async {
      if (r.url.path.contains('/github/repos')) {
        return jsonBody([
          {
            'full_name': 'blastoinc/core',
            'private': false,
            'default_branch': 'develop'
          }
        ]);
      }
      return jsonBody({'pipelines': [], 'pulls': []});
    });
    await pumpPicker(
        t,
        SourceView(
            worker: api,
            project: 'p1',
            binding: const RepoBinding(VcsProvider.github, 'blastoinc/vibe',
                defaultBranch: 'main'),
            onBind: (binding) => saved = binding));
    await t.tap(find.text('blastoinc/vibe'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(repoPickerFieldKey));
    await t.pumpAndSettle();
    await t.tap(find.text('blastoinc/core'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'develop'), findsOneWidget);
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(saved?.repo, 'blastoinc/core');
    expect(saved?.defaultBranch, 'develop');
  });

  testWidgets('Spanish picker copy and source dialog use the picker',
      (t) async {
    final api = worker((r) async {
      if (r.url.path.contains('/github/repos')) {
        return jsonBody([
          {'full_name': 'blastoinc/vibe', 'private': true}
        ]);
      }
      return jsonBody({'pipelines': [], 'pulls': []});
    });
    await pumpPicker(
        t,
        SourceView(
            worker: api,
            project: 'p1',
            binding: const RepoBinding(VcsProvider.github, 'blastoinc/vibe'),
            onBind: (_) {}),
        language: 'es');
    await t.tap(find.text('blastoinc/vibe'));
    await t.pumpAndSettle();
    expect(find.byType(RepoPicker), findsOneWidget);
    await t.tap(find.byKey(repoPickerFieldKey));
    await t.pumpAndSettle();
    expect(find.text('Buscar repositorios'), findsOneWidget);
    expect(find.text('+ Crear repositorio nuevo'), findsOneWidget);
    expect(find.text('Privado'), findsOneWidget);
  });
}

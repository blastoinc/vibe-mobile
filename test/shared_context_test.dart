import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/server.dart';

void main() {
  test('legacy projects and versioned capabilities', () {
    final old = Project.read({'id': 'p', 'name': 'Project'});
    expect(old.linkedBotThreads, isEmpty);
    expect(old.syncedContextEntries, isEmpty);
    final capabilities = ServerCapabilities.read({
      'api_version': '2026-12-22',
      'service': 'vibe',
      'capabilities': {
        'shared_projects': true,
        'bidirectional_context_sync': true,
        'storage_backends': {
          'database': ['local', 'd1', 'hyperdrive'],
          'object_storage': ['r2', 'gcs']
        }
      }
    });
    expect(capabilities.apiVersion, '2026-12-22');
    expect(capabilities.service, 'vibe');
    expect(capabilities.sharedProjects, isTrue);
    expect(capabilities.bidirectionalContextSync, isTrue);
    expect(capabilities.databaseProviders, ['local', 'd1', 'hyperdrive']);
    expect(capabilities.objectStorageProviders, ['r2', 'gcs']);
  });

  test('mixed thread formats and context survive tree edits', () {
    final project = Project.read({
      'id': 'p',
      'name': 'Project',
      'linked_threads': [
        'first',
        {
          'thread_id': 'second',
          'bot_id': 'b',
          'bot_name': 'Planner',
          'updated_at': 'yesterday'
        }
      ],
      'context_entries': [
        {
          'id': '1',
          'thread_id': 'second',
          'bot_id': 'b',
          'origin': 'bots',
          'author': 'Ann',
          'summary': 'Done',
          'kind': 'task',
          'details': 'Ready',
          'created_at': 'today'
        }
      ]
    })
        .add('p', child: Project('c', 'Child'))
        .bind('p', const RepoBinding(VcsProvider.github, 'blastoinc/vibe'))
        .remove('c');
    final saved = Project.read(jsonDecode(jsonEncode(project)));
    expect(saved.linkedBotThreads.first.threadId, 'first');
    expect(saved.linkedBotThreads.last.botName, 'Planner');
    expect(saved.linkedBotThreads.last.updatedAt, 'yesterday');
    final entry = saved.syncedContextEntries.single;
    expect(entry.origin, ContextOrigin.bots);
    expect(entry.threadId, 'second');
    expect(entry.details, 'Ready');
    expect(entry.author, 'Ann');
    expect(entry.createdAt, 'today');
  });

  test('remote provider fields round trip without raw credentials', () {
    for (final db in [
      {'provider': 'local', 'path': 'data'},
      {'provider': 'd1', 'binding': 'DB', 'database_id': 'db-1'},
      {
        'provider': 'hyperdrive',
        'binding': 'DB',
        'hyperdrive_id': 'hd',
        'connection_env': 'CONNECTION'
      }
    ]) {
      for (final objects in [
        {'provider': 'local'},
        {'provider': 'r2', 'binding': 'FILES', 'bucket': 'assets'},
        {
          'provider': 's3',
          'bucket': 'files',
          'region': 'us-east-1',
          'prefix': 'vibe/',
          'endpoint': 'https://objects.example.com',
          'access_key_env': 'ACCESS',
          'secret_key_env': 'SECRET'
        },
        {
          'provider': 'azure_blob',
          'account': 'acct',
          'container': 'files',
          'credential_env': 'AZURE'
        },
        {
          'provider': 'gcs',
          'project_id': 'app',
          'bucket': 'files',
          'credential_env': 'GCS'
        }
      ]) {
        final config = RemoteStorageConfig.read({
          'database': db,
          'object_storage': {...objects, 'secret_key': 'discard'}
        });
        expect(config.valid, isTrue);
        expect(config.toJson(), {'database': db, 'object_storage': objects});
      }
    }
    expect(StorageField.endpoint.validate('https://user:pass@host'), isNotNull);
    expect(
        StorageField.endpoint.validate('https://host/?token=value'), isNotNull);
    expect(StorageField.credentialEnv.validate('KEY=value'), isNotNull);
    const invalid = RemoteStorageConfig(database: DatabaseProvider.d1);
    expect(invalid.valid, isFalse);
    expect(invalid.toJson, throwsFormatException);
    expect(
        StorageTestResult.read({
          'ok': true,
          'checks': ['Ready']
        }).checks,
        ['Ready']);
  });

  test('authenticated API, missing capabilities and storage validation',
      () async {
    final calls = <String>[];
    final worker = Worker('https://vibe.blasto.dev', token: 'session',
        client: MockClient((r) async {
      expect(r.headers['Authorization'], 'Bearer session');
      calls.add('${r.method} ${r.url.path}');
      if (r.url.path.endsWith('capabilities')) {
        return http.Response('Missing', 404);
      }
      if (r.url.path.endsWith('test')) {
        return http.Response(
            '{"ok":false,"message":"Check fields","checks":[{"field":"database.binding","ok":false}]}',
            400);
      }
      if (r.url.path.endsWith('context')) {
        if (r.method == 'GET') {
          return http.Response('{"context_entries":[]}', 200);
        }
        expect(jsonDecode(r.body)['origin'], 'vibe');
        return http.Response('{"entry":{"id":"server"}}', 201);
      }
      if (r.method == 'PUT') {
        expect(jsonDecode(r.body), const RemoteStorageConfig().toJson());
      }
      return http.Response(
          '{"config":{"database":{"provider":"local"},"object_storage":{"provider":"local"}}}',
          200);
    }));
    final caps = await worker.fetchCapabilities();
    expect(caps.sharedProjects, isFalse);
    expect(caps.apiVersion, isEmpty);
    expect((await worker.fetchProjectContext('p')).threads, isEmpty);
    final entry = await worker.postProjectContext(
        'p', const SharedContextEntry('1', 'Note'));
    expect(entry.id, 'server');
    final config = await worker.fetchStorageConfig();
    await worker.updateStorageConfig(config);
    final result = await worker.testStorageConfig(config);
    expect(result.ok, isFalse);
    expect(result.summary, 'Check fields');
    expect(result.checks.single, contains('database.binding'));
    expect(calls, [
      'GET /api/vibe/capabilities',
      'GET /api/vibe/projects/p/context',
      'POST /api/vibe/projects/p/context',
      'GET /api/storage/config',
      'PUT /api/storage/config',
      'POST /api/storage/test'
    ]);
  });
}

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vibe_mobile/collaboration.dart';
import 'package:vibe_mobile/server.dart';

void main() {
  test('missing fields and unknown roles default to read-only access', () {
    final share = ProjectShare.read({'user_id': 12, 'role': 'unknown'});
    expect(share.userId, '12');
    expect(share.role, ProjectRole.viewer);
    expect(share.toJson().containsKey('email'), isFalse);
    final project = SharedProjectSummary.read({'id': 'p'});
    expect(project.name, 'p');
    expect(project.role, ProjectRole.viewer);
    expect(project.workspaceId, isEmpty);
    expect(ProjectRole.values.where((r) => r.canContribute),
        [ProjectRole.collaborator, ProjectRole.editor, ProjectRole.admin]);
    expect(ProjectRole.values.where((r) => r.canEdit),
        [ProjectRole.editor, ProjectRole.admin]);
    expect(ProjectRole.values.where((r) => r.canManageShares),
        [ProjectRole.admin]);
  });

  test('shares and shared projects round-trip server fields', () {
    final share = {
      'id': 's',
      'project_id': 'p',
      'user_id': 'u',
      'email': 'sam@blasto.dev',
      'display_name': 'Sam',
      'role': 'editor',
      'granted_by': 'owner',
      'created_at': '2026-01-01'
    };
    final project = {
      'id': 'p',
      'name': 'Blasto Core',
      'owner_user_id': 'owner',
      'workspace_id': 'w',
      'role': 'editor',
      'shared_at': '2026-01-01'
    };
    expect(ProjectShare.read(share).toJson(), share);
    expect(SharedProjectSummary.read(project).toJson(), project);
  });

  test('legacy activity defaults and marked-only filtering', () {
    final old = VibeActivityEntry.read({'kind': 'unknown', 'message': 'Hi'});
    expect(old.kind, ActivityKind.update);
    expect(old.author.kind, AuthorKind.human);
    expect(old.tags, isEmpty);
    expect(old.visible(), isTrue);
    expect(old.visible(markedOnly: true), isFalse);
    expect(activityMark(false, label: 'old'), {'marked': false});
    expect(activityMark(true, label: '  '), {'marked': true});
    final data = {
      'id': 'a',
      'project_id': 'p',
      'workspace_id': 'w',
      'kind': 'review',
      'author': {'kind': 'bot', 'id': 'u', 'name': 'Review', 'bot_id': 'b'},
      'message': 'Ready',
      'target_ref': 'PR 7',
      'created_at': '2026-01-01',
      ...activityMark(true, label: ' Check ', tags: ['ci'])
    };
    final entry = VibeActivityEntry.read(jsonDecode(jsonEncode(data)));
    expect(entry.author.kind, AuthorKind.bot);
    expect(entry.visible(markedOnly: true), isTrue);
    expect(entry.markLabel, 'Check');
    expect(entry.toJson(), data);
  });

  test('project requests preserve identity, paths, methods and payloads',
      () async {
    final calls = <http.Request>[];
    final worker = Worker('https://vibe.blasto.dev',
        token: 'session',
        userId: 'u',
        workspaceId: 'w', client: MockClient((r) async {
      calls.add(r);
      if (r.method != 'GET') return http.Response('', 204);
      return http.Response(
          switch (r.url.path) {
            '/api/projects/shared' => '[{"id":"p"}]',
            '/api/projects/p/shares' => '{"shares":[{"user_id":"sam"}]}',
            _ => '{"entries":[{"marked":true}]}'
          },
          200);
    }));
    addTearDown(worker.client.close);
    expect((await worker.sharedProjects()).single.id, 'p');
    expect((await worker.shares('p')).single.userId, 'sam');
    await worker.addShare('p',
        email: 'sam@blasto.dev', role: ProjectRole.editor);
    await worker.removeShare('p', 'a/b');
    expect(
        (await worker.activity('p', markedOnly: true)).single.marked, isTrue);
    await worker.postActivity('p', 'Ready');
    await worker.markActivity('p', '1', true, label: 'Check', tags: ['ci']);
    for (final r in calls) {
      expect(r.headers['Authorization'], 'Bearer session');
      expect(r.headers['X-Blasto-User-Id'], 'u');
      expect(r.headers['X-Blasto-Workspace-Id'], 'w');
    }
    expect(
        calls.map((r) =>
            '${r.method} ${r.url.toString().substring(worker.origin.length)}'),
        [
          'GET /api/projects/shared',
          'GET /api/projects/p/shares',
          'POST /api/projects/p/shares',
          'DELETE /api/projects/p/shares/a%2Fb',
          'GET /api/projects/p/activity?marked=true',
          'POST /api/projects/p/activity',
          'PATCH /api/projects/p/activity/1/mark'
        ]);
    expect(jsonDecode(calls[2].body),
        {'email': 'sam@blasto.dev', 'role': 'editor'});
    expect(jsonDecode(calls[5].body), {'kind': 'update', 'message': 'Ready'});
    expect(jsonDecode(calls.last.body), {
      'marked': true,
      'mark_label': 'Check',
      'tags': ['ci']
    });
    expect(Worker(worker.origin, client: worker.client).headers, isEmpty);
  });
}

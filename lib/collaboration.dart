import 'domain.dart';

enum ProjectRole {
  viewer,
  collaborator,
  editor,
  admin;

  bool get canContribute => this != viewer;
  bool get canEdit => this == editor || this == admin;
  bool get canManageShares => this == admin;
}

enum ActivityKind { update, milestone, review, alert, decision }

enum AuthorKind { human, bot }

T _parse<T extends Enum>(List<T> values, Object? name) =>
    values.firstWhere((v) => v.name == name, orElse: () => values.first);

String _id(Object? value) => value?.toString() ?? '';

class ProjectShare {
  ProjectShare.read(Json j)
      : id = _id(j['id']),
        projectId = _id(j['project_id']),
        userId = _id(j['user_id']),
        email = j['email'],
        displayName = j['display_name'],
        role = _parse(ProjectRole.values, j['role']),
        grantedBy = _id(j['granted_by']),
        createdAt = j['created_at'] ?? '';

  final String id, projectId, userId, grantedBy, createdAt;
  final String? email, displayName;
  final ProjectRole role;

  Json toJson() => {
        'id': id,
        'project_id': projectId,
        'user_id': userId,
        if (email != null) 'email': email,
        if (displayName != null) 'display_name': displayName,
        'role': role.name,
        'granted_by': grantedBy,
        'created_at': createdAt
      };
}

class SharedProjectSummary {
  SharedProjectSummary.read(Json j)
      : id = _id(j['id']),
        name = j['name'] ?? _id(j['id']),
        ownerUserId = _id(j['owner_user_id']),
        workspaceId = _id(j['workspace_id']),
        role = _parse(ProjectRole.values, j['role']),
        sharedAt = j['shared_at'] ?? '';

  final String id, name, ownerUserId, workspaceId, sharedAt;
  final ProjectRole role;

  Json toJson() => {
        'id': id,
        'name': name,
        'owner_user_id': ownerUserId,
        'workspace_id': workspaceId,
        'role': role.name,
        'shared_at': sharedAt
      };
}

class ActivityAuthor {
  const ActivityAuthor(
      {this.kind = AuthorKind.human, this.id = '', this.name = '', this.botId});

  factory ActivityAuthor.read(Json j) => ActivityAuthor(
      kind: _parse(AuthorKind.values, j['kind']),
      id: _id(j['id']),
      name: j['name'] ?? '',
      botId: j['bot_id']?.toString());

  final AuthorKind kind;
  final String id, name;
  final String? botId;

  Json toJson() => {
        'kind': kind.name,
        'id': id,
        'name': name,
        if (botId != null) 'bot_id': botId
      };
}

class VibeActivityEntry {
  VibeActivityEntry.read(Json j)
      : id = _id(j['id']),
        projectId = _id(j['project_id']),
        workspaceId = _id(j['workspace_id']),
        kind = _parse(ActivityKind.values, j['kind']),
        author = ActivityAuthor.read(j['author'] is Json ? j['author'] : {}),
        message = j['message'] ?? '',
        tags = List.unmodifiable(j['tags'] is List
            ? (j['tags'] as List).whereType<String>()
            : <String>[]),
        marked = j['marked'] == true,
        markLabel = j['mark_label'],
        targetRef = j['target_ref'],
        createdAt = j['created_at'] ?? '';

  final String id, projectId, workspaceId, message, createdAt;
  final ActivityKind kind;
  final ActivityAuthor author;
  final List<String> tags;
  final bool marked;
  final String? markLabel, targetRef;

  bool visible({bool markedOnly = false}) => !markedOnly || marked;

  Json toJson() => {
        'id': id,
        'project_id': projectId,
        'workspace_id': workspaceId,
        'kind': kind.name,
        'author': author.toJson(),
        'message': message,
        'tags': tags,
        'marked': marked,
        if (markLabel != null) 'mark_label': markLabel,
        if (targetRef != null) 'target_ref': targetRef,
        'created_at': createdAt
      };
}

Json activityMark(bool marked, {String? label, List<String>? tags}) => {
      'marked': marked,
      if (marked && label != null && label.trim().isNotEmpty)
        'mark_label': label.trim(),
      if (tags != null) 'tags': tags
    };

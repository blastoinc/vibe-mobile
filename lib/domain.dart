import 'dart:math';

enum FlowMode { chat, code, voice }

class Model {
  const Model(this.id, this.speed);
  final String id, speed;
  String get family => id.split('/').first;
}

const models = [
  Model('claude/haiku', 'fast'),
  Model('claude/sonnet', 'standard'),
  Model('claude/opus', 'deep'),
  Model('codex/gpt-6-luna', 'fast'),
  Model('codex/gpt-6.2-sol', 'deep'),
  Model('gemini/flash-lite', 'fast'),
  Model('gemini/flash', 'standard'),
  Model('gemini/pro', 'deep')
];
const voices = [
  Model('openai/gpt-realtime-mini', 'fast'),
  Model('openai/gpt-realtime', 'standard'),
  Model('gemini/gemini-live-2.5-flash-native-audio', 'fast'),
  Model('elevenlabs/eleven_flash_v2_5', 'fast'),
  Model('elevenlabs/eleven_multilingual_v2', 'standard'),
  Model('elevenlabs/eleven_v3', 'deep')
];

class Selection {
  const Selection(this.model, this.auto);
  final Model model;
  final bool auto;
  String get details =>
      '${model.family} · ${model.speed} · ${auto ? "auto" : "manual"}';
  String get label => '${model.id} · $details';
}

Selection resolve(FlowMode flow, {Model? override, bool voice = false}) =>
    Selection(
        override ??
            (voice ? voices.first : models[flow == FlowMode.code ? 1 : 0]),
        override == null);

String newId() => List.generate(
    16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
final _random = Random.secure();
typedef Json = Map<String, dynamic>;

class Asset {
  const Asset(this.id, this.name, this.path, this.size, this.mime);
  final String id, name, path, mime;
  final int size;
  String get type => ['image', 'audio', 'video'].contains(mime.split('/').first)
      ? mime.split('/').first
      : 'file';
  String get bytes {
    double value = size.toDouble();
    for (final unit in ['B', 'KB', 'MB', 'GB', 'TB']) {
      if (value < 1024 || unit == 'TB') {
        return '${value.toStringAsFixed(unit == "B" ? 0 : 1)} $unit';
      }
      value /= 1024;
    }
    throw StateError('Invalid size');
  }

  Json toJson() =>
      {'id': id, 'name': name, 'path': path, 'size': size, 'mime': mime};
  factory Asset.read(Json j) =>
      Asset(j['id'], j['name'], j['path'], j['size'], j['mime']);
}

enum VcsProvider {
  github('GitHub'),
  bitbucket('Bitbucket'),
  origin('Origin (Cursor/Grok)');

  const VcsProvider(this.label);
  final String label;
}

enum RepositoryStatus {
  unknown,
  missing,
  blastoOnly,
  specOnly,
  blastoAndSpec;

  static RepositoryStatus read(Json data) {
    final blasto = data['blasto_status'] == 'present';
    return switch (data['spec_status']) {
      'present' => blasto ? blastoAndSpec : specOnly,
      'missing' => blasto ? blastoOnly : missing,
      _ => unknown,
    };
  }
}

class RepoBinding {
  const RepoBinding(this.provider, this.repo, {this.defaultBranch = 'main'});
  final VcsProvider provider;
  final String repo, defaultBranch;
  bool get valid =>
      defaultBranch.trim().isNotEmpty &&
      RegExp(r'^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$')
          .hasMatch(repo);
  Json toJson() =>
      {'provider': provider.name, 'repo': repo, 'defaultBranch': defaultBranch};
  factory RepoBinding.read(Json j) =>
      RepoBinding(VcsProvider.values.byName(j['provider']), j['repo'],
          defaultBranch: j['defaultBranch']);
}

class CodingJob {
  const CodingJob(this.id, this.title, {this.archivedAt});
  final String id, title;
  final String? archivedAt;
  bool get archived => archivedAt != null && archivedAt!.isNotEmpty;

  factory CodingJob.read(Json j) {
    final id = _text(j['task_id'] ?? j['id']);
    final title = _text(j['title'] ?? j['name']);
    final stamp = j['archived_at'];
    return CodingJob(id, title.isEmpty ? id : title,
        archivedAt: stamp is String && stamp.isNotEmpty ? stamp : null);
  }
}

List<CodingJob> codingJobsFrom(Json data) => [
      for (final item in _list(data['jobs']).whereType<Json>())
        if (CodingJob.read(item).id.isNotEmpty) CodingJob.read(item)
    ];

String _repoText(Object? value) => value is String ? value : '';

String _repoOwner(Object? value) {
  if (value is String) return value;
  if (value is Json) {
    return _repoText(value['login']).isNotEmpty
        ? _repoText(value['login'])
        : _repoText(value['name']);
  }
  return '';
}

class GithubRepo {
  const GithubRepo(
      {required this.fullName,
      this.name = '',
      this.owner = '',
      this.private = false,
      this.htmlUrl = '',
      this.defaultBranch = ''});
  final String fullName, name, owner, htmlUrl, defaultBranch;
  final bool private;

  factory GithubRepo.read(Json j) {
    final owner = _repoOwner(j['owner']);
    final name = _repoText(j['name']);
    final full = _repoText(j['full_name']).isNotEmpty
        ? _repoText(j['full_name'])
        : owner.isNotEmpty && name.isNotEmpty
            ? '$owner/$name'
            : '';
    return GithubRepo(
        fullName: full,
        name: name.isNotEmpty ? name : full.split('/').last,
        owner: owner.isNotEmpty ? owner : full.split('/').first,
        private: j['private'] == true,
        htmlUrl: _repoText(j['html_url']),
        defaultBranch: _repoText(j['default_branch']));
  }

  factory GithubRepo.fromCreate(Json data) {
    final nested = data['repo'];
    final repo = GithubRepo.read({
      ...data,
      if (nested is Json) ...nested,
    });
    final full = repo.fullName.isNotEmpty
        ? repo.fullName
        : _repoText(data['full_name']);
    return GithubRepo(
        fullName: full,
        name: repo.name,
        owner: repo.owner,
        private: nested is Json
            ? nested['private'] == true || data['private'] == true
            : data['private'] != false,
        htmlUrl: repo.htmlUrl.isNotEmpty
            ? repo.htmlUrl
            : _repoText(data['html_url']),
        defaultBranch:
            repo.defaultBranch.isEmpty ? 'main' : repo.defaultBranch);
  }

  /// Null means the payload is not a repository list.
  static List<GithubRepo>? tryList(Object? body) {
    final items = switch (body) {
      List list => list,
      Json map when map['repos'] is List => map['repos'] as List,
      Json map when map['items'] is List => map['items'] as List,
      Json map when map['repositories'] is List => map['repositories'] as List,
      _ => null,
    };
    if (items == null) return null;
    return [
      for (final item in items)
        if (item is Json)
          GithubRepo.read(item)
        else if (item is String && item.contains('/'))
          GithubRepo(
              fullName: item,
              name: item.split('/').last,
              owner: item.split('/').first)
    ].where((repo) => repo.fullName.contains('/')).toList();
  }
}

class Project {
  Project(this.id, this.name,
      {this.binding,
      this.archivedAt,
      Iterable<Project> subprojects = const [],
      Iterable<Asset> assets = const [],
      Iterable<LinkedBotThread> linkedBotThreads = const [],
      Iterable<SharedContextEntry> syncedContextEntries = const [],
      Iterable<String> references = const []})
      : linkedBotThreads = List.unmodifiable(linkedBotThreads),
        syncedContextEntries = List.unmodifiable(syncedContextEntries),
        subprojects = List.unmodifiable(subprojects),
        assets = List.unmodifiable(assets),
        references = List.unmodifiable(references);
  final String id, name;
  final String? archivedAt;
  final RepoBinding? binding;
  final List<Project> subprojects;
  final List<Asset> assets;
  final List<String> references;
  final List<LinkedBotThread> linkedBotThreads;
  final List<SharedContextEntry> syncedContextEntries;
  bool get archived => archivedAt != null && archivedAt!.isNotEmpty;
  Iterable<Project> get all sync* {
    yield this;
    for (final child in subprojects) {
      yield* child.all;
    }
  }

  Project find(String key) => all.firstWhere((p) => p.id == key);
  Iterable<String> get ids =>
      all.expand((p) => [p.id, ...p.assets.map((a) => a.id)]);
  Project add(String parent, {Project? child, Asset? asset}) {
    find(parent);
    if ((child == null) == (asset == null)) {
      throw ArgumentError('Choose one item');
    }
    final seen = ids.toSet();
    for (final key in child?.ids ?? [asset!.id]) {
      if (!seen.add(key)) throw ArgumentError('Duplicate ID');
    }
    Project visit(Project p) => Project(p.id, p.name,
        binding: p.binding,
        archivedAt: p.archivedAt,
        subprojects: [
          ...p.subprojects.map(visit),
          if (p.id == parent && child != null) child
        ],
        assets: [...p.assets, if (p.id == parent && asset != null) asset],
        linkedBotThreads: p.linkedBotThreads,
        syncedContextEntries: p.syncedContextEntries,
        references: p.references);
    return visit(this);
  }

  Project bind(String key, RepoBinding? binding) {
    find(key);
    if (binding != null && !binding.valid) {
      throw ArgumentError('Invalid repository or branch');
    }
    Project visit(Project p) => Project(p.id, p.name,
        binding: p.id == key ? binding : p.binding,
        archivedAt: p.archivedAt,
        subprojects: p.subprojects.map(visit),
        assets: p.assets,
        linkedBotThreads: p.linkedBotThreads,
        syncedContextEntries: p.syncedContextEntries,
        references: p.references);
    return visit(this);
  }

  Project rename(String key, String name) {
    find(key);
    Project visit(Project p) => Project(p.id, p.id == key ? name : p.name,
        binding: p.binding,
        archivedAt: p.archivedAt,
        subprojects: p.subprojects.map(visit),
        assets: p.assets,
        linkedBotThreads: p.linkedBotThreads,
        syncedContextEntries: p.syncedContextEntries,
        references: p.references);
    return visit(this);
  }

  Project archive(String key, String? archivedAt) {
    find(key);
    Project visit(Project p) => Project(p.id, p.name,
        binding: p.binding,
        archivedAt: p.id == key ? archivedAt : p.archivedAt,
        subprojects: p.subprojects.map(visit),
        assets: p.assets,
        linkedBotThreads: p.linkedBotThreads,
        syncedContextEntries: p.syncedContextEntries,
        references: p.references);
    return visit(this);
  }

  Project remove(String key) {
    if (key == id) throw ArgumentError('Cannot remove root');
    final removed = {
      key,
      for (final p in all)
        if (p.id == key) ...p.ids
    };
    Project visit(Project p) => Project(p.id, p.name,
        binding: p.binding,
        archivedAt: p.archivedAt,
        subprojects: p.subprojects.where((c) => c.id != key).map(visit),
        assets: p.assets.where((a) => a.id != key),
        linkedBotThreads: p.linkedBotThreads,
        syncedContextEntries: p.syncedContextEntries,
        references: p.references.where((r) => !removed.contains(r)));
    return visit(this);
  }

  Json toJson() => {
        'id': id,
        'name': name,
        if (binding != null) 'binding': binding,
        if (archived) 'archived_at': archivedAt,
        'subprojects': subprojects,
        'assets': assets,
        if (linkedBotThreads.isNotEmpty) 'linked_threads': linkedBotThreads,
        if (syncedContextEntries.isNotEmpty)
          'context_entries': syncedContextEntries,
        'references': references
      };
  factory Project.read(Json j) {
    final shared = ProjectContext.read(j);
    return Project(j['id'], j['name'],
        linkedBotThreads: shared.threads,
        syncedContextEntries: shared.entries,
        binding: j['binding'] == null ? null : RepoBinding.read(j['binding']),
        archivedAt: j['archived_at'] is String &&
                (j['archived_at'] as String).isNotEmpty
            ? j['archived_at'] as String
            : null,
        subprojects: _list(j['subprojects']).cast<Json>().map(Project.read),
        assets: _list(j['assets']).cast<Json>().map(Asset.read),
        references: _list(j['references']).cast<String>());
  }
}

Json _map(dynamic value) => value is Json ? value : {};
List _list(dynamic value) => value is List ? value : const [];
String _text(dynamic value) => value?.toString() ?? '';

class ServerCapabilities {
  const ServerCapabilities(
      {this.apiVersion = '',
      this.service = 'vibe',
      this.sharedProjects = false,
      this.bidirectionalContextSync = false,
      this.databaseProviders = const ['local'],
      this.objectStorageProviders = const ['local']});
  final String apiVersion, service;
  final bool sharedProjects, bidirectionalContextSync;
  final List<String> databaseProviders, objectStorageProviders;

  factory ServerCapabilities.read(Json j) {
    final c = j['capabilities'] is Json ? _map(j['capabilities']) : j;
    final storage = _map(c['storage_backends']);
    List<String> providers(String key) {
      final values = storage[key] ?? c['${key}_providers'];
      return values is List
          ? values.whereType<String>().toList()
          : const ['local'];
    }

    return ServerCapabilities(
        apiVersion: _text(j['api_version']),
        service: j['service'] ?? 'vibe',
        sharedProjects: c['shared_projects'] == true,
        bidirectionalContextSync: c['bidirectional_context_sync'] == true,
        databaseProviders: providers('database'),
        objectStorageProviders: providers('object_storage'));
  }
}

class LinkedBotThread {
  const LinkedBotThread(this.threadId,
      {this.botId = '', this.botName = '', this.updatedAt = ''});
  final String threadId, botId, botName, updatedAt;
  factory LinkedBotThread.read(Json j) => LinkedBotThread(_text(j['thread_id']),
      botId: _text(j['bot_id']),
      botName: _text(j['bot_name']),
      updatedAt: _text(j['updated_at']));
  Json toJson() => {
        'thread_id': threadId,
        'bot_id': botId,
        'bot_name': botName,
        'updated_at': updatedAt
      };
}

enum ContextOrigin { bots, vibe }

class SharedContextEntry {
  const SharedContextEntry(this.id, this.summary,
      {this.origin = ContextOrigin.vibe,
      this.botId = '',
      this.threadId = '',
      this.author = 'You',
      this.kind = 'note',
      this.details = '',
      this.createdAt = ''});
  final String id, botId, threadId, author, kind, summary, details, createdAt;
  final ContextOrigin origin;
  factory SharedContextEntry.read(Json j) => SharedContextEntry(
      _text(j['id']), _text(j['summary']),
      origin: j['origin'] == 'bots' ? ContextOrigin.bots : ContextOrigin.vibe,
      botId: _text(j['bot_id']),
      threadId: _text(j['thread_id']),
      author: _text(j['author']),
      kind: j['kind'] ?? 'note',
      details: _text(j['details']),
      createdAt: _text(j['created_at']));
  Json toJson() => {
        'id': id,
        'origin': origin.name,
        if (botId.isNotEmpty) 'bot_id': botId,
        if (threadId.isNotEmpty) 'thread_id': threadId,
        'author': author,
        'kind': kind,
        'summary': summary,
        'details': details,
        if (createdAt.isNotEmpty) 'created_at': createdAt
      };
}

class ProjectContext {
  const ProjectContext(this.threads, this.entries);
  final List<LinkedBotThread> threads;
  final List<SharedContextEntry> entries;
  factory ProjectContext.read(Json j) {
    final entries = _list(
            j['context_entries'] ?? j['synced_context_entries'] ?? j['entries'])
        .whereType<Json>()
        .map(SharedContextEntry.read)
        .toList();
    final threads = <String, LinkedBotThread>{};
    for (final raw in _list(j['linked_threads'] ?? j['linked_bot_threads'])) {
      final thread = raw is String
          ? LinkedBotThread(raw,
              botId: _text(j['bot_id']), botName: _text(j['bot_name']))
          : LinkedBotThread.read(_map(raw));
      if (thread.threadId.isNotEmpty) threads[thread.threadId] = thread;
    }
    for (final e in entries.reversed) {
      if (e.threadId.isNotEmpty &&
          (threads[e.threadId]?.botId.isEmpty ?? true)) {
        threads[e.threadId] = LinkedBotThread(e.threadId,
            botId: e.botId,
            botName: threads[e.threadId]?.botName ?? '',
            updatedAt: threads[e.threadId]?.updatedAt ?? e.createdAt);
      }
    }
    return ProjectContext(threads.values.toList(), entries);
  }
}

enum StorageField {
  binding('binding', 'Binding'),
  databaseId('database_id', 'Database ID'),
  hyperdriveId('hyperdrive_id', 'Hyperdrive ID'),
  connectionEnv('connection_env', 'Connection env var', optional: true),
  bucket('bucket', 'Bucket'),
  region('region', 'Region'),
  account('account', 'Account'),
  container('container', 'Container'),
  projectId('project_id', 'Project ID'),
  credentialEnv('credential_env', 'Credential env var'),
  accessKeyEnv('access_key_env', 'Access key env var'),
  secretKeyEnv('secret_key_env', 'Secret key env var'),
  endpoint('endpoint', 'Endpoint', optional: true),
  prefix('prefix', 'Prefix', optional: true),
  path('path', 'Server path', optional: true);

  const StorageField(this.key, this.label, {this.optional = false});
  final String key, label;
  final bool optional;

  String? validate(String value) {
    if (value.isEmpty) return optional ? null : 'Required';
    if (this == binding || key.endsWith('_env')) {
      return RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(value)
          ? null
          : 'Use a name only';
    }
    if (this == endpoint) {
      final uri = Uri.tryParse(value);
      return uri != null &&
              ['http', 'https'].contains(uri.scheme) &&
              uri.host.isNotEmpty &&
              !RegExp(r'[?#@\s\\]').hasMatch(value)
          ? null
          : 'Enter a URL without credentials or query';
    }
    if (this == prefix || this == path) {
      return RegExp(r'[?&#=\r\n]|://').hasMatch(value) ? 'Invalid path' : null;
    }
    return RegExp(r'^[\w.-]+$').hasMatch(value)
        ? null
        : 'Use letters, numbers, dots, underscores or dashes';
  }
}

enum DatabaseProvider {
  local('Local', [StorageField.path]),
  d1('Cloudflare D1', [StorageField.binding, StorageField.databaseId]),
  hyperdrive('Cloudflare Hyperdrive', [
    StorageField.binding,
    StorageField.hyperdriveId,
    StorageField.connectionEnv
  ]);

  const DatabaseProvider(this.label, this.fields);
  final String label;
  final List<StorageField> fields;
}

enum ObjectStorageProvider {
  local('local', 'Local', [StorageField.path]),
  r2('r2', 'Cloudflare R2', [StorageField.binding, StorageField.bucket]),
  s3('s3', 'S3-compatible', [
    StorageField.bucket,
    StorageField.region,
    StorageField.accessKeyEnv,
    StorageField.secretKeyEnv
  ]),
  azureBlob('azure_blob', 'Azure Blob Storage', [
    StorageField.account,
    StorageField.container,
    StorageField.credentialEnv
  ]),
  gcs('gcs', 'Google Cloud Storage (GCS)', [
    StorageField.bucket,
    StorageField.projectId,
    StorageField.credentialEnv
  ]);

  const ObjectStorageProvider(this.key, this.label, this._fields);
  final String key, label;
  final List<StorageField> _fields;
  List<StorageField> get fields => [
        ..._fields,
        if (this != local) ...[StorageField.endpoint, StorageField.prefix]
      ];
}

typedef StorageValues = Map<StorageField, String>;

class RemoteStorageConfig {
  const RemoteStorageConfig(
      {this.database = DatabaseProvider.local,
      this.objectStorage = ObjectStorageProvider.local,
      this.databaseValues = const {},
      this.objectValues = const {}});
  final DatabaseProvider database;
  final ObjectStorageProvider objectStorage;
  final StorageValues databaseValues, objectValues;

  RemoteStorageConfig copy() => RemoteStorageConfig(
      database: database,
      objectStorage: objectStorage,
      databaseValues: {...databaseValues},
      objectValues: {...objectValues});

  factory RemoteStorageConfig.read(Json j) {
    final config = j['config'] is Json ? _map(j['config']) : j;
    final db = _map(config['database']),
        objects = _map(config['object_storage']);
    final database =
        DatabaseProvider.values.asNameMap()[db['provider'] ?? 'local'];
    final storage = ObjectStorageProvider.values
        .where((v) => v.key == (objects['provider'] ?? 'local'))
        .firstOrNull;
    if (database == null || storage == null) {
      throw const FormatException('Unsupported server provider');
    }
    StorageValues values(Json section, List<StorageField> fields) => {
          for (final f in fields)
            if (section[f.key] is String && f.validate(section[f.key]) == null)
              f: section[f.key] as String
        };
    return RemoteStorageConfig(
        database: database,
        objectStorage: storage,
        databaseValues: values(db, database.fields),
        objectValues: values(objects, storage.fields));
  }

  bool get valid =>
      database.fields
          .every((f) => f.validate(databaseValues[f] ?? '') == null) &&
      objectStorage.fields
          .every((f) => f.validate(objectValues[f] ?? '') == null);

  Json toJson() {
    if (!valid) throw const FormatException('Invalid storage fields');
    Json section(
            String provider, List<StorageField> fields, StorageValues values) =>
        {
          'provider': provider,
          for (final f in fields)
            if ((values[f] ?? '').isNotEmpty) f.key: values[f]
        };
    return {
      'database': section(database.name, database.fields, databaseValues),
      'object_storage':
          section(objectStorage.key, objectStorage.fields, objectValues)
    };
  }
}

class StorageTestResult {
  const StorageTestResult(this.ok, this.summary, this.checks);
  final bool ok;
  final String summary;
  final List<String> checks;
  factory StorageTestResult.read(Json j) {
    final checks = _list(j['checks']);
    final ok = j['ok'] == true &&
        !checks.whereType<Json>().any((c) => c['ok'] == false);
    return StorageTestResult(
        ok,
        j['summary'] ??
            j['message'] ??
            (ok ? 'Server checks passed' : 'Server checks failed'),
        [
          for (final c in checks)
            if (c is String)
              c
            else if (c is Json)
              '${c['field'] ?? c['name'] ?? 'Check'} · ${c['ok'] == true ? 'Passed' : 'Failed'}'
        ]);
  }
}

enum StepStatus { complete, pending, optional }

class SetupStep {
  const SetupStep(this.id, this.title, this.description,
      [this.status = StepStatus.pending]);
  final String id, title, description;
  final StepStatus status;

  factory SetupStep.read(Json data, SetupStep fallback) => SetupStep(
      data['id'] is String ? data['id'] : fallback.id,
      data['title'] is String ? data['title'] : fallback.title,
      data['description'] is String
          ? data['description']
          : fallback.description,
      switch (data['status']) {
        'complete' => StepStatus.complete,
        'optional' => StepStatus.optional,
        _ => StepStatus.pending,
      });

  Json toJson() => {
        'id': id,
        'title': title,
        'description': description,
        'status': status.name
      };
}

class Walkthrough {
  const Walkthrough(
      {this.steps = defaults, this.dismissed = false, this.ruleExample});
  final Json? ruleExample;
  final List<SetupStep> steps;
  final bool dismissed;
  static const defaults = [
    SetupStep('vibe', 'Connect Blasto Vibe',
        'Enter your workspace URL and test the connection.'),
    SetupStep('account', 'Sign in', 'Use your account or a session token.'),
    SetupStep('verify', 'Verify email', 'Confirm the token from your inbox.'),
    SetupStep('core', 'Pair Blasto Core',
        'Ask your admin to connect the workspace to Blasto Core.'),
    SetupStep('email', 'Set up Cloudflare Email',
        'Check the sender and send a test email.'),
    SetupStep('bots', 'Connect Blasto Bots',
        'Enable automation for your workspace.', StepStatus.optional),
  ];

  factory Walkthrough.read(Json data) {
    final raw = data['steps'];
    final items = raw is List ? raw.whereType<Json>().toList() : <Json>[];
    final remaining = defaults.toList();
    final steps = <SetupStep>[];
    for (final item in items.take(defaults.length)) {
      final fallback = remaining.firstWhere((s) => s.id == item['id'],
          orElse: () => remaining.first);
      remaining.remove(fallback);
      steps.add(SetupStep.read(item, fallback));
    }
    return Walkthrough(
        ruleExample: data['rule_example'] is Json ? data['rule_example'] : null,
        dismissed: data['dismissed'] == true,
        steps: [...steps, ...remaining]);
  }

  Json toJson() =>
      {'dismissed': dismissed, 'steps': steps.map((s) => s.toJson()).toList()};
}

class EmailPreferences {
  EmailPreferences(Json data) {
    for (final entry in data.entries) {
      if (entry.value is bool) {
        categories[entry.key] = locked(entry.key) || entry.value == true;
      }
    }
    for (final key in ['security', 'passwordReset']) {
      if (!categories.keys.any((k) => requiredCategory(k) == key)) {
        categories[key] = true;
      }
    }
  }

  final categories = <String, bool>{};

  static String? requiredCategory(String key) =>
      switch (key.toLowerCase().replaceAll(RegExp('[^a-z]'), '')) {
        'security' || 'securityalerts' || 'securitynotifications' => 'security',
        'reset' || 'passwordreset' || 'passwordresets' => 'passwordReset',
        _ => null,
      };

  static bool locked(String key) => requiredCategory(key) != null;

  Json toJson() => {
        for (final entry in categories.entries)
          entry.key: locked(entry.key) || entry.value
      };
}

class EmailStatus {
  const EmailStatus({this.configured = false, this.enabled = false, this.from});
  final bool configured, enabled;
  final String? from;

  factory EmailStatus.read(Json data) => EmailStatus(
      configured: data['configured'] == true,
      enabled: data['enabled'] == true ||
          (data['enabled'] == null && data['configured'] == true),
      from: data['from'] is String ? data['from'] : null);

  Json toJson() => {'configured': configured, 'enabled': enabled, 'from': from};
}

// Preserve additive server fields on round trips.
abstract class ServerRecord {
  ServerRecord(Json data) : fields = Map.unmodifiable(data);
  final Json fields;
  String get id => fields['id'] ?? '';
  Json toJson() => {...fields};
}

class SystemContextEntry extends ServerRecord {
  SystemContextEntry.read(super.data);
  static const categories = [
    'background',
    'interest',
    'preference',
    'convention',
    'project_learning',
    'goal',
  ];
  String get content => fields['content'];
  String get category => fields['category'];
  bool get pinned => fields['pinned'] == true;
  bool get active => fields['active'] != false;
  String get sourceService => fields['source_service'] ?? '';
  String? get sourceRef => fields['source_ref'];
  num? get confidence => fields['confidence'];
  String? get updatedAt => fields['updated_at'];
  int? get version => fields['version'];
}

class StructuredQuestion extends ServerRecord {
  StructuredQuestion.read(dynamic raw, [String fallback = 'question'])
      : super(
          raw is String
              ? {'id': fallback, 'question': raw}
              : {'id': fallback, ...raw as Json},
        );
  String get prompt => fields['prompt'] ?? fields['question'];
  String get inputType => fields['input_type'] ?? 'text';
  bool get allowCustom => fields['allow_custom'] == true;
  bool get text =>
      !['select', 'multiselect'].contains(inputType) || options.isEmpty;
  late final List<Json> options = [
    for (final o in fields['options'] ?? [])
      o is String ? {'value': o, 'label': o} : o as Json,
  ];
  String label(dynamic value) {
    for (final o in options) {
      if (o['value'] == value) return o['label'] ?? '$value';
    }
    return '$value';
  }

  Json answer(List selected, String custom) {
    final note = custom.trim();
    return {
      'question_id': id,
      'answer': [...selected.map(label), if (note.isNotEmpty) note].join(', '),
      if (!text) 'selected': selected,
      if (note.isNotEmpty && !text) 'custom': note,
    };
  }

  Json initial([dynamic saved]) {
    final value = saved ?? fields['default_value'];
    if (value is Map) {
      if (value.containsKey('value')) {
        final initialValue = initial(value['value']);
        if (allowCustom && value['custom'] is String) {
          return answer(initialValue['selected'] ?? [], value['custom']);
        }
        return initialValue;
      }
      if (value['selected'] == null) {
        return initial(value['answer'] ?? value['custom'] ?? '');
      }
      final selected = value['selected'];
      return answer(
          selected is List ? selected : [selected], value['custom'] ?? '');
    }
    if (text) return answer([], value?.toString() ?? '');
    final values = value is List
        ? value
        : value == null
            ? [
                for (final o in options)
                  if (o['recommended'] == true) o['value'],
              ]
            : [value];
    final chosen = values.where((v) => options.any((o) => o['value'] == v));
    return answer(
      inputType == 'select' ? chosen.take(1).toList() : chosen.toList(),
      allowCustom ? values.where((v) => !chosen.contains(v)).join(', ') : '',
    );
  }
}

class IdeaGeneratorSession extends ServerRecord {
  IdeaGeneratorSession.read(Json data)
      : super({...?data['session'] as Json?, ...data}..remove('session'));
  StructuredQuestion? get nextQuestion => fields['next_question'] == null
      ? null
      : StructuredQuestion.read(fields['next_question']);
  List<Json> get ideas =>
      List<Json>.from(fields['ideas'] ?? fields['items'] ?? []);
}

class WorksheetSection extends ServerRecord {
  WorksheetSection.read(super.data);
  String get title => fields['title'];
  late final questions = [
    for (final (i, q) in (fields['questions'] as List).indexed)
      StructuredQuestion.read(q, '$id-$i'),
  ];
}

class PlanningWorksheet extends ServerRecord {
  PlanningWorksheet.read(super.data);
  String get title => fields['title'];
  late String status = fields['status'] ?? 'draft';
  late final sections = [
    for (final s in fields['sections']) WorksheetSection.read(s),
  ];
  Iterable<StructuredQuestion> get questions =>
      sections.expand((s) => s.questions);
  late final Json answers = {
    for (final q in questions) q.id: q.initial(fields['answers']?[q.id]),
  };
  // Keep the mobile answer fields for older servers.
  Json get requestAnswers => {
        for (final q in questions)
          q.id: {
            ...answers[q.id] as Json,
            'value': q.text
                ? answers[q.id]['answer']
                : q.inputType == 'multiselect'
                    ? answers[q.id]['selected']
                    : (answers[q.id]['selected'] as List).firstOrNull ?? '',
          },
      };
  int get answered =>
      questions.where((q) => answers[q.id]['answer'] != '').length;
  @override
  Json toJson() =>
      {...fields, 'kind': 'worksheet', 'status': status, 'answers': answers};
}

String exportWorksheetMarkdown(PlanningWorksheet sheet) {
  final out = StringBuffer('# ${sheet.title}\n');
  void summary(ServerRecord item) {
    if (item.fields['summary'] != null) {
      out.writeln('\n${item.fields['summary']}');
    }
  }

  summary(sheet);
  for (final section in sheet.sections) {
    out.writeln('\n## ${section.title}');
    summary(section);
    for (final q in section.questions) {
      final answer = sheet.answers[q.id]['answer'];
      out.writeln(
        '\n**${q.prompt}**\n\n${answer == '' ? 'Unanswered' : answer}',
      );
      if (q.fields['note'] != null) out.writeln('\n> ${q.fields['note']}');
    }
  }
  return out.toString();
}

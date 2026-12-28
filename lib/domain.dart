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

/// Vibe works with GitHub. Sessions saved by older versions can name another.
enum VcsProvider { github, bitbucket, origin }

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
  const RepoBinding(this.provider, this.repo,
      {this.defaultBranch = 'main', this.others = const []});
  final VcsProvider provider;
  final String repo, defaultBranch;

  /// More repositories of the session, after the main one.
  final List<String> others;
  List<String> get repos => [repo, ...others];
  static final _name =
      RegExp(r'^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$');
  static bool named(String repo) => _name.hasMatch(repo);
  bool get valid => defaultBranch.trim().isNotEmpty && repos.every(named);
  Json toJson() => {
        'provider': provider.name,
        'repo': repo,
        'defaultBranch': defaultBranch,
        if (others.isNotEmpty) 'others': others
      };
  factory RepoBinding.read(Json j) =>
      RepoBinding(VcsProvider.values.byName(j['provider']), j['repo'],
          defaultBranch: j['defaultBranch'],
          others: _list(j['others']).whereType<String>().toList());
}

class CodingJob {
  const CodingJob(this.id, this.title,
      {this.archivedAt, this.status = '', this.active, this.trashed = false});
  final String id, title, status;
  final String? archivedAt;

  /// When the job last changed, or started.
  final DateTime? active;
  final bool trashed;
  bool get archived => archivedAt != null && archivedAt!.isNotEmpty;

  CodingJob archive(String? archivedAt) => CodingJob(id, title,
      archivedAt: archivedAt, status: status, active: active, trashed: trashed);

  factory CodingJob.read(Json j) {
    final id = _text(j['task_id'] ?? j['id']);
    final named = _text(j['title'] ?? j['name']);
    // A task without a title is named after the first line of its prompt.
    final title = named.isEmpty || named == id
        ? _text(j['prompt']).trim().split('\n').first.trim()
        : named;
    final stamp = j['archived_at'], review = j['review'];
    final trashed = review is Json ? review['trashed'] : null;
    return CodingJob(id, title.isEmpty ? id : title,
        archivedAt: stamp is String && stamp.isNotEmpty ? stamp : null,
        status: _text(j['status']),
        active: DateTime.tryParse(_text(j['updated_at'])) ??
            DateTime.tryParse(_text(j['created_at'])),
        trashed: trashed != null && trashed != false);
  }
}

List<CodingJob> codingJobsFrom(Json data) => [
      for (final item in _list(data['jobs']).whereType<Json>())
        if (CodingJob.read(item).id.isNotEmpty) CodingJob.read(item)
    ];

/// The sessions of a project as the server lists them.
class CodingState {
  const CodingState(this.jobs,
      {this.paused = false,
      this.saved = false,
      this.lost = false,
      this.synced});
  final List<CodingJob> jobs;

  /// Nobody starts waiting work until someone resumes it.
  final bool paused;

  /// This is the copy that Vibe saved at [synced].
  final bool saved;
  final DateTime? synced;

  /// Vibe has only the copy because it cannot reach Blasto Core.
  final bool lost;

  /// Null when the answer has no list, as from a server without Coding.
  static CodingState? read(Json j, {bool saved = false, bool lost = false}) =>
      j['jobs'] is! List
          ? null
          : CodingState(codingJobsFrom(j),
              paused: j['paused'] == true,
              saved: saved,
              lost: lost,
              synced: DateTime.tryParse(_text(j['synced_at'])));
}

/// A problem already worded for the person who uses the app.
class ExplainedError implements Exception {
  const ExplainedError(this.message);
  final String message;
}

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
      Iterable<String> references = const []})
      : subprojects = List.unmodifiable(subprojects),
        assets = List.unmodifiable(assets),
        references = List.unmodifiable(references);
  final String id, name;
  final String? archivedAt;
  final RepoBinding? binding;
  final List<Project> subprojects;
  final List<Asset> assets;
  final List<String> references;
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
        'references': references
      };
  factory Project.read(Json j) {
    return Project(j['id'], j['name'],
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

List _list(dynamic value) => value is List ? value : const [];
String _text(dynamic value) => value?.toString() ?? '';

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

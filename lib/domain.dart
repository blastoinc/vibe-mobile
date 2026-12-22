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

class Project {
  Project(this.id, this.name,
      {this.binding,
      Iterable<Project> subprojects = const [],
      Iterable<Asset> assets = const [],
      Iterable<String> references = const []})
      : subprojects = List.unmodifiable(subprojects),
        assets = List.unmodifiable(assets),
        references = List.unmodifiable(references);
  final String id, name;
  final RepoBinding? binding;
  final List<Project> subprojects;
  final List<Asset> assets;
  final List<String> references;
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
        subprojects: [
          ...p.subprojects.map(visit),
          if (p.id == parent && child != null) child
        ],
        assets: [...p.assets, if (p.id == parent && asset != null) asset],
        references: p.references);
    return visit(this);
  }

  Project bind(String key, RepoBinding binding) {
    find(key);
    if (!binding.valid) throw ArgumentError('Invalid repository or branch');
    Project visit(Project p) => Project(p.id, p.name,
        binding: p.id == key ? binding : p.binding,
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
        subprojects: p.subprojects.where((c) => c.id != key).map(visit),
        assets: p.assets.where((a) => a.id != key),
        references: p.references.where((r) => !removed.contains(r)));
    return visit(this);
  }

  Json toJson() => {
        'id': id,
        'name': name,
        if (binding != null) 'binding': binding,
        'subprojects': subprojects,
        'assets': assets,
        'references': references
      };
  factory Project.read(Json j) => Project(j['id'], j['name'],
      binding: j['binding'] == null ? null : RepoBinding.read(j['binding']),
      subprojects: (j['subprojects'] as List).cast<Json>().map(Project.read),
      assets: (j['assets'] as List).cast<Json>().map(Asset.read),
      references: (j['references'] as List).cast<String>());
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
  const Walkthrough({this.steps = defaults, this.dismissed = false});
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
        dismissed: data['dismissed'] == true, steps: [...steps, ...remaining]);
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

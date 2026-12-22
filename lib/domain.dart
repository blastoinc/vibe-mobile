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

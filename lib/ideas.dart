import 'package:flutter/material.dart';

import 'domain.dart';
import 'questions.dart';
import 'server.dart';

const _demo = [
  {
    'id': 'audience',
    'question': 'Who are you building for?',
    'input_type': 'select',
    'options': ['Students', 'Small teams', 'Creators'],
    'allow_custom': true,
  },
  {
    'id': 'tools',
    'question': 'What would help them?',
    'input_type': 'multiselect',
    'options': ['Reminders', 'Shared lists', 'Progress tracking'],
    'allow_custom': true,
  },
];

class IdeaGenerator extends StatefulWidget {
  const IdeaGenerator(this.api, {super.key, this.onBrief});
  final ValueChanged<String>? onBrief;
  final Worker? api;
  @override
  State<IdeaGenerator> createState() => _IdeaGeneratorState();
}

class _IdeaGeneratorState extends State<IdeaGenerator> with RequestState {
  static const path = '/idea-generator/sessions';
  Worker? get api => widget.api;
  IdeaGeneratorSession? session;
  List<String> starters = [];
  String get url => '$path/${Uri.encodeComponent(session!.id)}';
  StructuredQuestion? question;
  Json answer = {};
  final profile = <String>[];
  List<Json> ideas = [];
  final feedback = <String, String>{};
  @override
  void initState() {
    super.initState();
    start();
  }

  void start() => run(() async {
        session = IdeaGeneratorSession.read(
          await api?.request(path, data: {}) ??
              {'id': 'demo', 'next_question': _demo.first},
        );
        final presets = session!.fields['starter_presets'];
        starters = presets is List ? presets.whereType<String>().toList() : [];
        next();
      });
  void next() {
    question = session!.nextQuestion;
    answer = question?.initial() ?? {};
    ideas = session!.ideas;
  }

  void submit() => run(() async {
        final data = await api?.request('$url/answer', data: answer);
        profile.add(answer['answer']);
        session = IdeaGeneratorSession.read({
          'id': session!.id,
          ...?data,
          if (api == null && profile.length < _demo.length)
            'next_question': _demo[profile.length],
        });
        next();
      });
  void generate() => run(() async {
        final data = await api?.request('$url/generate', data: {});
        ideas = data != null
            ? IdeaGeneratorSession.read(data).ideas
            : [
                for (final (name, pitch) in [
                  ('Daily Compass', 'Plan a focused day'),
                  ('Milestone Map', 'Break a goal into weekly steps'),
                  ('Team Pulse', 'Share a short daily check-in'),
                ])
                  {
                    'id': name,
                    'title': name,
                    'pitch': '$pitch for ${profile.first}.',
                    'target_user': profile.first,
                    'core_features': profile.last,
                    'recommended_stack': 'Flutter',
                    'platform': 'Mobile',
                    'mvp_scope': '$pitch on one screen.',
                    'why_it_fits': 'Supports ${profile.last}.',
                  },
              ];
        if (ideas.isEmpty) {
          throw const FormatException('No ideas returned. Try again.');
        }
      });
  void refine(Json idea) => run(() async {
        final String id = idea['id'];
        final note = feedback[id]!.trim();
        final data = await api?.request(
          '$url/refine',
          data: {'idea_id': id, 'feedback': note},
        );
        final updated = data == null
            ? {'mvp_scope': note}
            : data['idea'] ??
                data['refined_idea'] ??
                IdeaGeneratorSession.read(data)
                    .ideas
                    .where((i) => i['id'] == id)
                    .firstOrNull ??
                data;
        ideas[ideas.indexOf(idea)] = {...idea, ...updated as Json};
        feedback.remove(id);
      });
  void create(Json idea, [String? starter]) => run(() async {
        final data = await api?.request(
          '$url/create-project',
          data: {
            'idea_id': idea['id'],
            'project_name': idea['title'],
            if (starter != null) 'starter_preset': starter
          },
        );
        final project = data?['project'] ?? data;
        final String id =
            api == null ? newId() : project['id'] ?? project['project_id'];
        if (mounted) {
          if (starter != null && project['starter_brief'] is String) {
            widget.onBrief?.call(project['starter_brief']);
          }
          Navigator.pop(
              context, Project(id, project?['name'] ?? idea['title']));
        }
      });
  String display(dynamic value) => value is List ? value.join(', ') : '$value';
  Widget card(Json idea) {
    final String id = idea['id'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(idea['title'], style: Theme.of(context).textTheme.titleLarge),
            Text(idea['pitch'] ?? ''),
            for (final key in [
              'target_user',
              'core_features',
              'recommended_stack',
              'platform',
              'mvp_scope',
              'why_it_fits',
            ])
              if (idea[key] != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    '${key.replaceAll('_', ' ').toUpperCase()}\n${display(idea[key])}',
                  ),
                ),
            TextFormField(
              key: ObjectKey(idea),
              decoration: InputDecoration(
                labelText: strings.refinementFeedback,
              ),
              onChanged: (s) => setState(() => feedback[id] = s),
            ),
            TextButton(
              onPressed: (feedback[id] ?? '').trim().isEmpty
                  ? null
                  : () => refine(idea),
              child: Text(strings.refine),
            ),
            for (final id in starters)
              if (id == 'blasto' || id == 'guardrail')
                ActionChip(
                    label: Text(id == 'blasto'
                        ? strings.starterBlasto
                        : strings.starterGuardrail),
                    onPressed: () => create(idea, id)),
            FilledButton(
              onPressed: () => create(idea),
              child: Text(strings.createVibeProject),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => page(
        'Vibe Idea Generator',
        api == null,
        [
          if (session == null && !busy)
            FilledButton(onPressed: start, child: Text(strings.retry)),
          if (question != null) ...[
            QuestionField(
              question!,
              answer,
              (v) => setState(() => answer = v),
              key: ValueKey(profile.length),
            ),
            FilledButton(
              onPressed: answer['answer'] == '' ? null : submit,
              child: Text(strings.continueAction),
            ),
          ] else if (session != null && ideas.isEmpty)
            FilledButton(
                onPressed: generate, child: Text(strings.generateIdeas)),
          ...ideas.map(card),
        ],
      );
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'domain.dart';
import 'questions.dart';
import 'server.dart';

const _template = {
  'kind': 'worksheet',
  'title': 'Project plan',
  'summary': 'Choose the first release scope.',
  'sections': [
    {
      'id': 'scope',
      'title': 'Scope',
      'questions': [
        {
          'id': 'platform',
          'prompt': 'Where should we launch?',
          'input_type': 'select',
          'options': [
            {'value': 'web', 'label': 'Web', 'recommended': true},
            'Mobile',
          ],
          'allow_custom': true,
        },
        {
          'id': 'features',
          'prompt': 'What should we include?',
          'input_type': 'multiselect',
          'options': ['Search', 'Sharing', 'Notifications'],
          'default_value': ['Search'],
          'allow_custom': true,
        },
      ],
    },
    {
      'id': 'release',
      'title': 'Release',
      'questions': [
        {
          'id': 'goal',
          'prompt': 'How will we measure success?',
          'input_type': 'text',
          'note': 'Choose one measurable outcome.',
        },
      ],
    },
  ],
};

class Worksheets extends StatefulWidget {
  const Worksheets(this.api, this.demo, {super.key});
  final Worker? api;
  final List<Json> demo;
  @override
  State<Worksheets> createState() => _WorksheetsState();
}

class _WorksheetsState extends State<Worksheets> with RequestState {
  List<Json> items = [];
  Worker? get api => widget.api;
  @override
  void initState() {
    super.initState();
    run(load);
  }

  Future<void> load() async {
    final result = await api?.request('/worksheets');
    items = List<Json>.from(
      result?['worksheets'] ?? result?['items'] ?? widget.demo,
    );
  }

  String topic = '';
  bool existing = false;

  void open([Json? item]) => run(() async {
        final result = item == null
            ? await api?.request('/worksheets', data: {
                  ..._template,
                  'topic': topic.trim().isEmpty
                      ? strings.newWorksheet
                      : topic.trim(),
                  'existing_repo': existing
                }) ??
                {..._template, 'id': newId()}
            : await api?.request(
                  '/worksheets/${Uri.encodeComponent(item['id'])}',
                ) ??
                item;
        final sheet = PlanningWorksheet.read(result['worksheet'] ?? result);
        if (api == null && item == null) widget.demo.add(sheet.toJson());
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => WorksheetScreen(api, sheet)),
        );
        if (api == null) {
          widget.demo[widget.demo.indexWhere((s) => s['id'] == sheet.id)] =
              sheet.toJson();
        }
        await load();
      });
  @override
  Widget build(BuildContext context) =>
      page('Planning worksheets', api == null, [
        if (api != null) ...[
          TextField(
              decoration: InputDecoration(labelText: strings.specProjectName),
              onChanged: (value) => topic = value),
          SwitchListTile(
              title: Text(strings.specExisting),
              value: existing,
              onChanged: (value) => setState(() => existing = value)),
        ],
        FilledButton.icon(
          onPressed: open,
          icon: const Icon(Icons.add),
          label: Text(strings.newWorksheet),
        ),
        for (final item in items)
          ListTile(
            title: Text(item['title']),
            subtitle: Text(item['status'] ?? 'Draft'),
            onTap: () => open(item),
          ),
        TextButton(onPressed: () => run(load), child: Text(strings.refresh)),
      ]);
}

class WorksheetScreen extends StatefulWidget {
  const WorksheetScreen(this.api, this.sheet, {super.key});
  final Worker? api;
  final PlanningWorksheet sheet;
  @override
  State<WorksheetScreen> createState() => _WorksheetScreenState();
}

class _WorksheetScreenState extends State<WorksheetScreen> with RequestState {
  PlanningWorksheet get sheet => widget.sheet;
  late final keys = {for (final s in sheet.sections) s: GlobalKey()};
  bool get submitted => sheet.status == 'submitted';
  void submit() => run(() async {
        await widget.api?.request(
          '/worksheets/${Uri.encodeComponent(sheet.id)}/submit',
          data: {'answers': sheet.requestAnswers},
        );
        sheet.status = 'submitted';
      });
  void jump(WorksheetSection section) {
    FocusScope.of(context).unfocus();
    Scrollable.ensureVisible(keys[section]!.currentContext!,
        duration: const Duration(milliseconds: 250));
  }

  @override
  Widget build(BuildContext context) {
    final count = sheet.questions.length;
    return page(sheet.title, widget.api == null, [
      if (sheet.fields['summary'] != null) Text(sheet.fields['summary']),
      Text('${sheet.answered} of $count answered'),
      LinearProgressIndicator(value: count == 0 ? 0 : sheet.answered / count),
      Wrap(
        spacing: 8,
        children: [
          for (final s in sheet.sections)
            ActionChip(
              label: Text(s.title),
              onPressed: () => jump(s),
            ),
        ],
      ),
      for (final s in sheet.sections) ...[
        Padding(
          key: keys[s],
          padding: const EdgeInsets.only(top: 20),
          child: Text(s.title, style: Theme.of(context).textTheme.titleLarge),
        ),
        if (s.fields['summary'] != null) Text(s.fields['summary']),
        for (final q in s.questions)
          QuestionField(
            q,
            sheet.answers[q.id],
            (a) => setState(() {
              sheet.answers[q.id] = a;
              sheet.status = 'draft';
            }),
            key: ValueKey(q.id),
          ),
      ],
      FilledButton(
        onPressed: submitted || sheet.answered == 0 ? null : submit,
        child: Text(submitted ? 'Submitted' : 'Submit & Apply Decisions'),
      ),
      if (widget.api != null && sheet.questions.any((q) => q.id == 'language'))
        TextButton.icon(
          icon: const Icon(Icons.copy),
          label: Text(strings.copyBlastoSpec),
          onPressed: () => run(() async {
            final result = await widget.api!.request(
              '/worksheets/${Uri.encodeComponent(sheet.id)}/export',
              data: {'answers': sheet.requestAnswers},
            );
            final spec = result['blastospec'];
            if (spec is! Json) throw const FormatException();
            await Clipboard.setData(ClipboardData(
                text: const JsonEncoder.withIndent('  ').convert(spec)));
            if (mounted) notice(strings.copiedBlastoSpec);
          }),
        ),
      TextButton.icon(
        icon: const Icon(Icons.copy),
        onPressed: () => run(() async {
          await Clipboard.setData(
            ClipboardData(text: exportWorksheetMarkdown(sheet)),
          );
          notice('Markdown copied');
        }),
        label: Text(strings.copyMarkdown),
      ),
    ], actions: [
      PopupMenuButton<WorksheetSection>(
          tooltip: strings.jumpToSection,
          icon: const Icon(Icons.toc),
          onSelected: jump,
          itemBuilder: (_) => [
                for (final s in sheet.sections)
                  PopupMenuItem(value: s, child: Text(s.title))
              ])
    ]);
  }
}

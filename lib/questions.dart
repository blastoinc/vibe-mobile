import 'package:flutter/material.dart';

import 'l10n/app_localizations.dart';
import 'domain.dart';

mixin RequestState<T extends StatefulWidget> on State<T> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  bool busy = false;
  void notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      notice(
        e is FormatException
            ? e.message
            : 'Blasto Vibe could not complete the request. Try again.',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget page(
    String title,
    bool demo,
    List<Widget> children, {
    List<Widget>? actions,
  }) =>
      Scaffold(
        appBar: AppBar(title: Text(title), actions: actions),
        body: SafeArea(
          child: Column(
            children: [
              if (demo) Text(strings.offlinePreview),
              if (busy) const LinearProgressIndicator(),
              Expanded(
                child: AbsorbPointer(
                  absorbing: busy,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}

class QuestionField extends StatelessWidget {
  const QuestionField(this.question, this.value, this.change, {super.key});
  final StructuredQuestion question;
  final Json value;
  final ValueChanged<Json> change;
  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final q = question;
    final selected = value['selected'] as List? ?? [];
    final custom = q.text ? value['answer'] : value['custom'] ?? '';
    void choose(List values) => change(q.answer(values, custom));
    String title(Json option) =>
        q.label(option['value']) +
        (option['recommended'] == true ? ' · Recommended' : '');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(q.prompt, style: Theme.of(context).textTheme.titleMedium),
            if (q.fields['note'] != null) Text(q.fields['note']),
            const SizedBox(height: 8),
            if (!q.text && q.inputType == 'select') ...[
              DropdownButton<Object>(
                isExpanded: true,
                value: selected.firstOrNull,
                hint: Text(strings.chooseOption),
                items: [
                  for (final o in q.options)
                    DropdownMenuItem<Object>(
                      value: o['value'],
                      child: Text(
                        title(o),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => choose([v]),
              ),
              for (final o in q.options)
                if (selected.contains(o['value']) && o['description'] != null)
                  Text(o['description']),
              if (q.allowCustom && selected.isNotEmpty)
                TextButton(
                  onPressed: () => choose([]),
                  child: Text(strings.clearSelection),
                ),
            ] else if (!q.text)
              for (final o in q.options)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(title(o)),
                  subtitle:
                      o['description'] == null ? null : Text(o['description']),
                  value: selected.contains(o['value']),
                  onChanged: (on) => choose(
                    on!
                        ? [...selected, o['value']]
                        : ([...selected]..remove(o['value'])),
                  ),
                ),
            if (q.text || q.allowCustom)
              TextFormField(
                initialValue: custom,
                maxLines: null,
                decoration: InputDecoration(
                  labelText: q.text ? 'Your answer' : 'Custom answer or notes',
                ),
                onChanged: (s) => change(q.answer(selected, s)),
              ),
          ],
        ),
      ),
    );
  }
}

class Clarifications extends StatefulWidget {
  const Clarifications(this.questions, {super.key});
  final List questions;
  @override
  State<Clarifications> createState() => _ClarificationsState();
}

class _ClarificationsState extends State<Clarifications> with RequestState {
  late final questions = [
    for (final (i, q) in widget.questions.indexed)
      StructuredQuestion.read(q, 'q$i'),
  ];
  late final answers = [for (final q in questions) q.initial()];
  @override
  Widget build(BuildContext context) => page('Clarifying questions', false, [
        for (final (i, q) in questions.indexed)
          QuestionField(q, answers[i], (a) => setState(() => answers[i] = a)),
        FilledButton(
          onPressed: answers.any((a) => a['answer'] == '')
              ? null
              : () => Navigator.pop(context, answers),
          child: Text(strings.useAnswers),
        ),
      ]);
}

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'core/i18n/date_time_format.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'repo_picker.dart';
import 'schedule.dart';
import 'server.dart';

class ScheduleEditor extends StatefulWidget {
  const ScheduleEditor(this.api,
      {super.key, required this.project, this.schedule});
  final Worker api;
  final ScheduleProject project;
  final Schedule? schedule;

  @override
  State<ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<ScheduleEditor> {
  final form = GlobalKey<FormState>();
  AppLocalizations get strings => AppLocalizations.of(context)!;
  Schedule? get schedule => widget.schedule;
  late String name, prompt, repo, taskKind;
  late String frequency, time, zone, interval, event;
  late final String? originalKind;
  late final bool useSeconds;
  late final Json originalTrigger;
  bool busy = false;
  Object? error;

  @override
  void initState() {
    super.initState();
    final s = schedule;
    name = s?.name ?? '';
    prompt = s?.prompt ?? '';
    repo = s?.repo ?? widget.project.repo;
    taskKind = switch (s?.task['kind']) {
      'research' => 'research',
      'plan' => 'plan',
      _ => 'code',
    };
    originalKind = s == null ? null : taskKind;
    final t = s?.trigger;
    frequency = t?.kind == 'event' || t?.kind == 'interval' ? t!.kind : 'daily';
    time = t != null && t.validTime ? t.time : '09:00';
    zone = t?.timezone ?? 'UTC';
    final seconds = t?.seconds ?? 0;
    useSeconds = seconds % 60 != 0;
    interval = useSeconds
        ? seconds.toString()
        : seconds > 0
            ? (seconds ~/ 60).toString()
            : '60';
    event = t?.eventType ?? '';
    originalTrigger = trigger();
  }

  Json trigger() => switch (frequency) {
        'daily' => {'kind': frequency, 'time': time, 'timezone': zone.trim()},
        'interval' => {
            'kind': frequency,
            'every_seconds': num.parse(interval) * (useSeconds ? 1 : 60)
          },
        _ => {
            'kind': frequency,
            'event_type': event.trim(),
            if (schedule?.trigger.filter.isNotEmpty == true)
              'filter': schedule!.trigger.filter,
          },
      };

  Future<void> pickTime() async {
    final parts = time.split(':');
    final value = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(
            hour: int.parse(parts.first), minute: int.parse(parts.last)));
    if (!mounted || value == null) return;
    String digits(int n) => n.toString().padLeft(2, '0');
    setState(() => time = '${digits(value.hour)}:${digits(value.minute)}');
  }

  Future<void> save() async {
    if (busy || !form.currentState!.validate()) return;
    final s = schedule;
    final next = trigger();
    final input = {
      'name': name.trim(),
      'task': {
        'prompt': prompt.trim(),
        if (taskKind != originalKind) 'kind': taskKind,
      },
      if (repo.trim() != (s?.repo ?? widget.project.repo))
        'repo': repo.trim().isEmpty ? null : repo.trim(),
      // Core recomputes the deadline whenever a trigger is supplied.
      if (s == null || !mapEquals(next, originalTrigger)) 'trigger': next,
    };
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (s == null) {
        await widget.api.createSchedule(widget.project.id, input);
      } else {
        await widget.api.updateSchedule(widget.project.id, s.id, input);
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = e;
      });
    }
  }

  String? requiredText(String? value) =>
      value == null || value.trim().isEmpty ? strings.scheduleRequired : null;

  Widget dropdown(String label, String initial, Map<String, String> options,
          ValueChanged<String> change) =>
      DropdownButtonFormField<String>(
        initialValue: initial,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final option in options.entries)
            DropdownMenuItem(value: option.key, child: Text(option.value))
        ],
        onChanged: (value) => setState(() => change(value!)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(
          title: Text(
              schedule == null ? strings.newSchedule : strings.scheduleEdit)),
      body: SafeArea(
          child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: AbsorbPointer(
            absorbing: busy,
            child: Form(
                key: form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    TextFormField(
                        initialValue: name,
                        decoration: InputDecoration(labelText: strings.name),
                        validator: requiredText,
                        onChanged: (v) => name = v),
                    TextFormField(
                        initialValue: prompt,
                        minLines: 2,
                        maxLines: 5,
                        decoration:
                            InputDecoration(labelText: strings.schedulePrompt),
                        validator: requiredText,
                        onChanged: (v) => prompt = v),
                    dropdown(
                        strings.scheduleTaskKind,
                        taskKind,
                        {
                          'code': strings.code,
                          'research': strings.scheduleResearch,
                          'plan': strings.schedulePlan
                        },
                        (v) => taskKind = v),
                    RepoPicker(
                        worker: widget.api,
                        project: widget.project.id,
                        allowEmpty: true,
                        value: repo,
                        labelText: strings.scheduleRepo,
                        hintText: strings.ownerRepo,
                        onChanged: (v) => repo = v,
                        validator: (_) => repo.trim().isEmpty ||
                                validScheduleRepo(repo.trim())
                            ? null
                            : strings.enterRepo),
                    dropdown(
                        strings.scheduleTrigger,
                        frequency,
                        {
                          'daily': strings.scheduleDaily,
                          'interval': strings.scheduleInterval,
                          'event': strings.scheduleEvent
                        },
                        (v) => frequency = v),
                    if (frequency == 'daily') ...[
                      OutlinedButton.icon(
                          onPressed: pickTime,
                          icon: const Icon(Icons.schedule),
                          label: Text(
                              '${strings.scheduleTime} · ${formatWallTime(time, strings.localeName)}')),
                      TextFormField(
                          initialValue: zone,
                          decoration: InputDecoration(
                              labelText: strings.scheduleTimezone),
                          validator: requiredText,
                          onChanged: (v) => zone = v)
                    ] else if (frequency == 'interval')
                      TextFormField(
                          key: const ValueKey('interval'),
                          initialValue: interval,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          decoration: InputDecoration(
                              labelText: useSeconds
                                  ? strings.scheduleSeconds
                                  : strings.scheduleMinutes),
                          validator: (v) {
                            final amount = num.tryParse(v ?? '');
                            return amount != null &&
                                    amount.isFinite &&
                                    amount >= (useSeconds ? 60 : 1)
                                ? null
                                : strings.scheduleIntervalError;
                          },
                          onChanged: (v) => interval = v)
                    else ...[
                      TextFormField(
                          key: const ValueKey('event'),
                          initialValue: event,
                          decoration: InputDecoration(
                              labelText: strings.scheduleEventType),
                          validator: requiredText,
                          onChanged: (v) => event = v),
                      Text(strings.scheduleEventNotice),
                    ],
                    if (error != null)
                      Text(switch (error) {
                        WorkerError(status: 400) =>
                          strings.scheduleInvalidRequest,
                        WorkerError(status: 401 || 403) =>
                          strings.scheduleForbidden,
                        _ => strings.scheduleError,
                      }),
                    if (busy) const LinearProgressIndicator(),
                    FilledButton(
                        onPressed: busy ? null : save,
                        child: Text(strings.save))
                  ],
                ))),
      )));
}

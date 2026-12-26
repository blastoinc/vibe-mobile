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
  late String? frequency;
  late String time, zone;
  late int weekday;
  late final String? originalKind;
  late Json originalTrigger;
  late final bool legacy;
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
    legacy = t != null && t.kind != 'daily' && t.kind != 'weekly';
    frequency = t == null || t.kind == 'daily'
        ? 'daily'
        : t.kind == 'weekly'
            ? 'weekly'
            : null;
    time = t != null && t.validTime ? t.time : '09:00';
    weekday = t != null && t.validWeekday ? t.weekday : DateTime.now().weekday;
    zone = t != null && t.timezone.isNotEmpty ? t.timezone : 'UTC';
    originalTrigger = storedTrigger();
    if (s == null) loadZone();
  }

  Json storedTrigger() {
    final t = schedule?.trigger;
    if (t == null) return trigger();
    if (legacy) return {'kind': t.kind};
    return {
      'kind': t.kind,
      'time': t.time,
      'timezone': t.timezone,
      if (t.kind == 'weekly') 'weekday': t.weekday,
    };
  }

  Future<void> loadZone() async {
    final next = await deviceTimeZone();
    if (!mounted) return;
    setState(() => zone = next);
  }

  Json trigger() => {
        'kind': frequency,
        'time': time,
        'timezone': zone,
        if (frequency == 'weekly') 'weekday': weekday,
      };

  String legacySummary() {
    final t = schedule!.trigger;
    final seconds = t.seconds;
    if (t.kind == 'interval' && seconds > 0) {
      return seconds % 60 == 0
          ? strings.scheduleEveryMinutes((seconds ~/ 60).toString())
          : strings.scheduleEverySeconds(seconds.toString());
    }
    if (t.kind == 'event') return strings.scheduleOnEvent(t.eventType);
    return strings.unknown;
  }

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
    setState(() {
      busy = true;
      error = null;
    });
    if (schedule == null || legacy) {
      zone = await deviceTimeZone();
      if (!mounted) return;
    }
    final s = schedule;
    final next = frequency == null ? originalTrigger : trigger();
    final input = {
      'name': name.trim(),
      'task': {
        'prompt': prompt.trim(),
        if (taskKind != originalKind) 'kind': taskKind,
      },
      if (repo.trim() != (s?.repo ?? widget.project.repo))
        'repo': repo.trim().isEmpty ? null : repo.trim(),
      // Core recomputes the deadline whenever a trigger is supplied.
      if (s == null ||
          frequency != null && !mapEquals(next, originalTrigger))
        'trigger': next,
    };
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
                        initialValue: repo,
                        labelText: strings.scheduleRepo,
                        hintText: strings.ownerRepo,
                        validator: (_) => repo.trim().isEmpty ||
                                validScheduleRepo(repo.trim())
                            ? null
                            : strings.enterRepo,
                        onChanged: (v) => repo = v),
                    if (legacy) ...[
                      Text(legacySummary()),
                      Text(strings.scheduleConvert),
                    ],
                    DropdownButtonFormField<String>(
                        initialValue: frequency,
                        decoration:
                            InputDecoration(labelText: strings.scheduleTrigger),
                        items: [
                          DropdownMenuItem(
                              value: 'daily', child: Text(strings.scheduleDaily)),
                          DropdownMenuItem(
                              value: 'weekly',
                              child: Text(strings.scheduleWeekly))
                        ],
                        onChanged: (value) =>
                            setState(() => frequency = value)),
                    if (frequency == 'weekly')
                      DropdownButtonFormField<int>(
                          initialValue: weekday,
                          decoration:
                              InputDecoration(labelText: strings.scheduleDay),
                          items: [
                            for (var day = 1; day <= 7; day++)
                              DropdownMenuItem(
                                  value: day,
                                  child: Text(formatWeekday(
                                      day, strings.localeName)))
                          ],
                          onChanged: (value) =>
                              setState(() => weekday = value!)),
                    if (frequency != null)
                      OutlinedButton.icon(
                          onPressed: pickTime,
                          icon: const Icon(Icons.schedule),
                          label: Text(
                              '${strings.scheduleTime} · ${formatWallTime(time, strings.localeName)}')),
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

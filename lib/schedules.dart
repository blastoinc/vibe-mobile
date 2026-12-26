import 'package:flutter/material.dart';

import 'core/i18n/date_time_format.dart';
import 'l10n/app_localizations.dart';
import 'markdown.dart';
import 'repo_picker.dart';
import 'schedule.dart';
import 'schedule_editor.dart';
import 'server.dart';
import 'theme.dart';

String _summary(ScheduleTrigger trigger, AppLocalizations strings) {
  final seconds = trigger.seconds;
  return switch (trigger.kind) {
    'daily' when trigger.validTime => strings.scheduleDailyAt(
        formatWallTime(trigger.time, strings.localeName), trigger.timezone),
    'weekly' when trigger.validTime => strings.scheduleWeeklyAt(
        formatWeekday(trigger.weekday, strings.localeName),
        formatWallTime(trigger.time, strings.localeName)),
    'interval' when seconds > 0 => seconds % 60 == 0
        ? strings.scheduleEveryMinutes((seconds ~/ 60).toString())
        : strings.scheduleEverySeconds(seconds.toString()),
    'event' => strings.scheduleOnEvent(trigger.eventType),
    _ => strings.unknown,
  };
}

String _error(Object error, AppLocalizations strings, {bool write = false}) =>
    switch (error) {
      WorkerError(status: 400) => strings.scheduleInvalidRequest,
      WorkerError(status: 401 || 403) => strings.scheduleForbidden,
      WorkerError(status: 404 || 503) => strings.scheduleUnavailable,
      _ => write ? strings.scheduleError : strings.scheduleLoadError,
    };

class SchedulesView extends StatefulWidget {
  const SchedulesView(this.worker, {super.key, required this.projectId});
  final Worker? worker;
  final String projectId;

  @override
  State<SchedulesView> createState() => _SchedulesViewState();
}

class _SchedulesViewState extends State<SchedulesView> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  Worker get api => widget.worker!;
  List<ScheduleProject> projects = [];
  ScheduleProject? project;
  List<Schedule> schedules = [];
  List<ScheduleRun> runs = [];
  bool busy = false, supported = false;
  Object? error;
  bool writeFailed = false;

  @override
  void initState() {
    super.initState();
    if (widget.worker != null) load();
  }

  Future<void> load(
      {ScheduleProject? selected, Future<void> Function()? change}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (change != null) {
        await change();
        if (!mounted) return;
      } else if (selected != null) {
        project = selected;
      } else {
        supported = await api.supportsSchedules();
        if (!mounted || !supported) return;
        // The local tree can include device-only projects. Never guess by name.
        final id = project?.id ?? widget.projectId;
        projects = (await api.scheduleProjects())
            .where((p) => p.id.isNotEmpty)
            .toList();
        project = projects.where((p) => p.id == id).firstOrNull;
      }
      if (!mounted || project == null) return;
      final data = await api.projectSchedules(project!.id);
      schedules = data.schedules;
      runs = data.runs;
    } catch (e) {
      error = e;
      writeFailed = change != null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit(ScheduleProject p, [Schedule? schedule]) async {
    final saved = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) =>
                ScheduleEditor(api, project: p, schedule: schedule)));
    if (mounted && saved == true) await load(selected: p);
  }

  Future<void> preset(ScheduleProject p) async {
    String? repo;
    if (p.repo.isEmpty) {
      final form = GlobalKey<FormState>();
      var value = '';
      repo = await showDialog<String>(
          context: context,
          builder: (c) => AlertDialog(
                  title: Text(strings.dailyBugReview),
                  scrollable: true,
                  content: Form(
                      key: form,
                      child: RepoPicker(
                          worker: api,
                          project: p.id,
                          labelText: strings.repository,
                          hintText: strings.ownerRepo,
                          validator: (_) => validScheduleRepo(value)
                              ? null
                              : strings.enterRepo,
                          onChanged: (s) => value = s.trim())),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: Text(strings.cancel)),
                    FilledButton(
                        onPressed: () {
                          if (form.currentState!.validate()) {
                            Navigator.pop(c, value);
                          }
                        },
                        child: Text(strings.create))
                  ]));
      if (!mounted || repo == null) return;
    }
    await load(change: () => api.dailyBugReview(p.id, repo: repo));
  }

  Future<void> remove(ScheduleProject p, Schedule schedule) async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text(strings.scheduleConfirm(title(schedule))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(strings.cancel)),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(strings.delete))
                ]));
    if (mounted && confirmed == true) {
      await load(change: () => api.deleteSchedule(p.id, schedule.id));
    }
  }

  String title(Schedule s) => s.name.isEmpty ? strings.scheduleUnnamed : s.name;

  Widget card(ScheduleProject p, Schedule s) {
    final last = s.latest(runs);
    final next = s.nextRunAt;
    final status = switch (s.status) {
      'paused' => strings.schedulePaused,
      'active' => strings.scheduleActive,
      _ => strings.unknown,
    };
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(16),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(title(s),
                        style: Theme.of(context).textTheme.titleMedium),
                    StatusPill(status, value: s.status),
                  ]),
              Text([_summary(s.trigger, strings), if (s.repo.isNotEmpty) s.repo]
                  .join(' · ')),
              const SizedBox(height: 8),
              Text(strings.scheduleNext(next == null
                  ? strings.scheduleNone
                  : formatDateTime(next.toLocal(), strings.localeName))),
              if (last == null)
                Text(strings.scheduleNever)
              else
                _RunDetails(last, latest: true),
              if (s.id.isNotEmpty)
                Wrap(children: [
                  TextButton(
                      onPressed: () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                              builder: (_) => _History(api, p.id, s))),
                      child: Text(strings.runHistory)),
                  if (p.role.canEdit) ...[
                    TextButton(
                        onPressed: () =>
                            load(change: () => api.runSchedule(p.id, s.id)),
                        child: Text(strings.runNow)),
                    TextButton(
                        onPressed: () => edit(p, s), child: Text(strings.edit)),
                    if (s.paused || s.status == 'active')
                      TextButton(
                          onPressed: () => load(
                              change: () => s.paused
                                  ? api.resumeSchedule(p.id, s.id)
                                  : api.pauseSchedule(p.id, s.id)),
                          child: Text(s.paused
                              ? strings.scheduleResume
                              : strings.schedulePause)),
                    TextButton(
                        onPressed: () => remove(p, s),
                        child: Text(strings.delete)),
                  ],
                ]),
            ])));
  }

  @override
  Widget build(BuildContext context) {
    final p = project;
    final offline = widget.worker == null;
    return Scaffold(
        appBar: AppBar(title: Text(strings.schedules), actions: [
          if (!offline)
            IconButton(
                tooltip: strings.refresh,
                onPressed: busy ? null : () => load(),
                icon: const Icon(Icons.refresh))
        ]),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(16), children: [
          if (offline)
            Text(strings.scheduleOffline)
          else if (busy)
            const LinearProgressIndicator()
          else ...[
            if (supported && projects.isNotEmpty)
              DropdownButton<ScheduleProject>(
                  isExpanded: true,
                  value: p,
                  hint: Text(strings.scheduleSelectProject),
                  items: [
                    for (final item in projects)
                      DropdownMenuItem(
                          value: item,
                          child: Text(item.name.isEmpty ? item.id : item.name,
                              overflow: TextOverflow.ellipsis))
                  ],
                  onChanged: (value) => load(selected: value)),
            if (error != null)
              Text(_error(error!, strings, write: writeFailed))
            else if (!supported)
              Text(strings.scheduleUnsupported)
            else if (projects.isEmpty)
              Text(strings.scheduleNoProjects)
            else if (p != null) ...[
              if (p.role.canEdit)
                Wrap(spacing: 8, children: [
                  FilledButton.icon(
                      onPressed: () => edit(p),
                      icon: const Icon(Icons.add),
                      label: Text(strings.newSchedule)),
                  OutlinedButton(
                      onPressed: () => preset(p),
                      child: Text(strings.dailyBugReview)),
                ]),
              const SizedBox(height: 12),
              if (schedules.isEmpty) Text(strings.scheduleEmpty),
              for (final s in schedules) card(p, s),
            ],
          ],
        ])));
  }
}

class _RunDetails extends StatelessWidget {
  const _RunDetails(this.run, {this.latest = false});
  final ScheduleRun run;
  final bool latest;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final state = switch (run.jobStatus.isEmpty ? run.status : run.jobStatus) {
      'submitted' => strings.scheduleSubmitted,
      'queued' || 'waiting' => strings.scheduleQueued,
      'running' => strings.scheduleRunning,
      'review' => strings.scheduleReview,
      'completed' || 'success' || 'succeeded' => strings.scheduleCompleted,
      'failed' => strings.scheduleFailed,
      'blocked' => strings.scheduleBlocked,
      'stopped' => strings.scheduleStopped,
      'needs_human' => strings.scheduleNeedsHuman,
      'cancelled' || 'canceled' => strings.scheduleCancelled,
      'unavailable' => strings.scheduleJobUnavailable,
      'pending' => strings.pending,
      _ => strings.unknown,
    };
    final started = run.startedAt;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(latest
                ? strings.scheduleLast(started == null
                    ? state
                    : formatDateTime(started.toLocal(), strings.localeName))
                : (started == null
                    ? ''
                    : formatDateTime(started.toLocal(), strings.localeName))),
            StatusPill(state,
                value: run.jobStatus.isEmpty ? run.status : run.jobStatus),
          ]),
      if (run.findings.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(strings.scheduleFindings,
            style: Theme.of(context).textTheme.labelLarge),
        MarkdownView(run.findings, compact: true),
      ]
    ]);
  }
}

class _History extends StatefulWidget {
  const _History(this.api, this.projectId, this.schedule);
  final Worker api;
  final String projectId;
  final Schedule schedule;

  @override
  State<_History> createState() => _HistoryState();
}

class _HistoryState extends State<_History> {
  final runs = <ScheduleRun>[];
  int? offset = 0;
  bool busy = false;
  Object? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (busy || offset == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final page = await widget.api
          .scheduleRuns(widget.projectId, widget.schedule.id, offset: offset!);
      runs.addAll(page.runs);
      offset = page.nextOffset;
    } catch (e) {
      error = e;
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    return Scaffold(
        appBar: AppBar(title: Text(strings.runHistory)),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(16), children: [
          Text(widget.schedule.name,
              style: Theme.of(context).textTheme.titleLarge),
          for (final run in runs) ...[const Divider(), _RunDetails(run)],
          if (busy)
            const LinearProgressIndicator()
          else if (error != null) ...[
            Text(_error(error!, strings)),
            TextButton(onPressed: load, child: Text(strings.retry))
          ] else if (offset != null)
            TextButton(onPressed: load, child: Text(strings.scheduleMore))
          else if (runs.isEmpty)
            Text(strings.scheduleNever),
        ])));
  }
}

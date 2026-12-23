import 'collaboration.dart';
import 'domain.dart';

String _text(Object? value) => value is String ? value : '';
Json _map(Object? value) => value is Json ? value : {};
DateTime? _date(Object? value) => DateTime.tryParse(_text(value));

bool validScheduleRepo(String value) =>
    RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(value) &&
    !value.contains('..') &&
    !value.split('/').contains('.');

class ScheduleProject {
  ScheduleProject.read(Json j)
      : id = _text(j['id']),
        name = _text(j['name']),
        repo = _text(j['repo']),
        role = ProjectRole.values.firstWhere((r) => r.name == j['role'],
            orElse: () => ProjectRole.viewer);

  final String id, name, repo;
  final ProjectRole role;
}

class ScheduleTrigger {
  ScheduleTrigger.read(Json j)
      : kind = _text(j['kind']),
        time = _text(j['time']),
        timezone = _text(j['timezone'] ?? 'UTC'),
        eventType = _text(j['event_type']),
        filter = _map(j['filter']),
        seconds = j['every_seconds'] is num
            ? j['every_seconds'] as num
            : j['every_minutes'] is num
                ? (j['every_minutes'] as num) * 60
                : 0;

  final String kind, time, timezone, eventType;
  final Json filter;
  final num seconds;

  bool get validTime => RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(time);
}

class ScheduleRun {
  ScheduleRun.read(Json j)
      : runId = _text(j['run_id']),
        scheduleId = _text(j['schedule_id']),
        jobId = _text(j['job_id']),
        triggeredBy = _text(j['triggered_by']),
        status = _text(j['status']),
        jobStatus = _text(j['job_status']),
        startedAt = _date(j['started_at']),
        error = _text(j['error']),
        findings = _text(j['findings']).trim();

  final String runId, scheduleId, jobId, triggeredBy, status, jobStatus;
  final String error, findings;
  final DateTime? startedAt;

  static List<ScheduleRun> list(Object? data) =>
      data is List ? data.whereType<Json>().map(ScheduleRun.read).toList() : [];
}

class Schedule {
  Schedule.read(Json j)
      : id = _text(j['id']),
        name = _text(j['name']),
        project = _text(j['project']),
        ownerUserId = _text(j['owner_user_id']),
        task = j['task'] is String ? {'prompt': j['task']} : _map(j['task']),
        source = _map(j['source']),
        trigger = ScheduleTrigger.read(_map(j['trigger'])),
        status = _text(j['status']),
        nextRunAt = _date(j['next_run_at']),
        createdAt = _date(j['created_at']),
        updatedAt = _date(j['updated_at']),
        lastRun = j['last_run'] is Json
            ? ScheduleRun.read(j['last_run'] as Json)
            : null;

  final String id, name, project, ownerUserId, status;
  final Json task, source;
  final ScheduleTrigger trigger;
  final DateTime? nextRunAt, createdAt, updatedAt;
  final ScheduleRun? lastRun;

  String get prompt => _text(task['prompt']);
  String get repo => _text(task['repo'] ?? source['repo']);
  String get projectId => _text(source['vibe_project_id']);
  bool get paused => status == 'paused';

  // The project response enriches recent last runs with job status and findings.
  ScheduleRun? latest(List<ScheduleRun> runs) {
    final last = lastRun;
    for (final run in runs) {
      if (run.scheduleId == id &&
          (last == null || last.runId.isEmpty || run.runId == last.runId)) {
        return run;
      }
    }
    return last == null || last.scheduleId.isEmpty || last.scheduleId == id
        ? last
        : null;
  }

  static List<Schedule> list(Object? data) =>
      data is List ? data.whereType<Json>().map(Schedule.read).toList() : [];
}

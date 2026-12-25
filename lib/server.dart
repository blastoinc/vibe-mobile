import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'collaboration.dart';
import 'core_sso.dart';
import 'domain.dart';
import 'schedule.dart';

const invalidHostMessage = 'Enter a valid HTTPS host, such as vibe.blasto.dev';
String normalize(String input) {
  final raw = input.trim();
  final value = raw.contains('://') ? raw : 'https://$raw';
  const error = FormatException(invalidHostMessage);
  if (!RegExp(r'^https?://[a-zA-Z0-9.-]+(:[0-9]+)?/*$', caseSensitive: false)
      .hasMatch(value)) {
    throw error;
  }
  final uri = Uri.tryParse(value);
  if (uri == null || uri.port < 1 || uri.port > 65535) throw error;
  final host = uri.host;
  final local = host == 'localhost' || host == '127.0.0.1';
  if (!local &&
      (uri.scheme != 'https' ||
          !host.contains('.') ||
          RegExp(r'^\d+$').hasMatch(host.split('.').last) &&
              InternetAddress.tryParse(host) == null)) {
    throw error;
  }
  if (host.length > 253 ||
      host.split('.').any((s) =>
          !RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(s))) {
    throw error;
  }
  return uri.origin;
}

class Servers {
  Servers(this.prefs);
  final SharedPreferences prefs;
  List<String> get saved => prefs.getStringList('servers') ?? [];
  String? get active => prefs.getString('active');
  bool get demo => prefs.getBool('demo') ?? false;
  Future<void> select(String input) async {
    final url = normalize(input);
    await prefs.setStringList('servers', {...saved, url}.toList());
    await prefs.setString('active', url);
    await offline(false);
  }

  Future<void> offline(bool value) => prefs.setBool('demo', value);
}

const native = MethodChannel('dev.blasto.vibe/mobile');

class Worker {
  Worker(this.origin,
      {String? token,
      this.core,
      this.userId,
      this.workspaceId,
      http.Client? client})
      : _token = token,
        client = client ?? http.Client();
  final String origin;
  String language = 'en';
  final String? _token, userId, workspaceId;

  /// Set after Blasto Core sign-in. It renews the bearer token.
  final CoreSession? core;
  String? get token => core?.accessToken ?? _token;
  final http.Client client;
  void Function(Json)? onSuspended;
  void Function(int)? onEntitlementRevision;
  void Function()? onLogout;
  bool _pairingSent = false;
  Future<Json> registerPushToken(Json device) =>
      request("/push/register", data: device);
  Future<Json> unregisterPushToken(Json device) =>
      request("/push/unregister", data: device);
  Future<bool> healthy() async {
    try {
      final response = await request('/health');
      return response['ok'] != false && response['status'] != 'error';
    } catch (_) {
      return false;
    }
  }

  /// Ends the session on the server, and with Core in every Blasto app.
  /// False means that the server did not confirm it.
  Future<bool> signOut() async {
    onLogout?.call();
    core?.close();
    try {
      await request('/auth/logout', data: {})
          .timeout(const Duration(seconds: 10));
      return true;
    } on WorkerError catch (error) {
      // Older servers have no sign-out, or already ended the session.
      return core == null && [401, 404, 405].contains(error.status);
    } catch (_) {
      return false;
    }
  }

  Map<String, String> get headers => {
        if (token != null) 'Authorization': 'Bearer $token',
        if (userId?.trim().isNotEmpty == true)
          'X-Blasto-User-Id': userId!.trim(),
        if (workspaceId?.trim().isNotEmpty == true)
          'X-Blasto-Workspace-Id': workspaceId!.trim()
      };

  String _project(String id) => '/projects/${Uri.encodeComponent(id)}';

  Future<List<T>> _list<T>(
      String path, String key, T Function(Json) read) async {
    final result = await _send(path);
    final items = result is Json ? result[key] ?? result['entries'] : result;
    return items is List ? items.whereType<Json>().map(read).toList() : [];
  }

  Future<List<ProjectShare>> shares(String id) =>
      _list('${_project(id)}/shares', 'shares', ProjectShare.read);

  Future<void> addShare(String id,
      {String? userId,
      String? email,
      String? displayName,
      ProjectRole role = ProjectRole.viewer}) async {
    if ((userId ?? '').trim().isEmpty && (email ?? '').trim().isEmpty) {
      throw ArgumentError('Enter an email or user ID');
    }
    await request('${_project(id)}/shares', data: {
      if (userId != null) 'user_id': userId.trim(),
      if (email != null) 'email': email.trim(),
      if (displayName != null) 'display_name': displayName.trim(),
      'role': role.name
    });
  }

  Future<void> removeShare(String id, String userId) async {
    await request('${_project(id)}/shares/${Uri.encodeComponent(userId)}',
        method: 'DELETE');
  }

  Future<List<SharedProjectSummary>> sharedProjects() =>
      _list('/projects/shared', 'projects', SharedProjectSummary.read);

  Future<List<VibeActivityEntry>> activity(String id,
          {bool markedOnly = false}) =>
      _list('${_project(id)}/activity${markedOnly ? "?marked=true" : ""}',
          'activity', VibeActivityEntry.read);

  Future<void> postActivity(String id, String message,
      {ActivityKind kind = ActivityKind.update,
      ActivityAuthor? author,
      List<String>? tags,
      String? targetRef}) async {
    await request('${_project(id)}/activity', data: {
      'kind': kind.name,
      'message': message,
      if (author != null) 'author': author.toJson(),
      if (tags != null) 'tags': tags,
      if (targetRef != null) 'target_ref': targetRef
    });
  }

  Future<void> markActivity(String id, String activityId, bool marked,
      {String? label, List<String>? tags}) async {
    await request(
        '${_project(id)}/activity/${Uri.encodeComponent(activityId)}/mark',
        method: 'PATCH',
        data: activityMark(marked, label: label, tags: tags));
  }

  Future<ServerCapabilities> fetchCapabilities() async =>
      ServerCapabilities.read(
          await request('/vibe/capabilities', allowMissing: true));

  Future<List<Project>> fetchSharedProjects() async {
    final data = await request('/vibe/projects', allowMissing: true);
    return (data['projects'] as List? ?? [])
        .whereType<Json>()
        .map(Project.read)
        .toList();
  }

  String _contextPath(String id) =>
      '/vibe/projects/${Uri.encodeComponent(id)}/context';

  Future<ProjectContext> fetchProjectContext(String projectId) async =>
      ProjectContext.read(await request(_contextPath(projectId)));

  Future<SharedContextEntry> postProjectContext(
      String projectId, SharedContextEntry entry) async {
    final result = await request(_contextPath(projectId), data: entry.toJson());
    if (result['ok'] == false) throw const HttpException('Note rejected');
    return SharedContextEntry.read(
        {...entry.toJson(), ...?(result['entry'] as Json?)});
  }

  Future<RemoteStorageConfig> fetchStorageConfig() async =>
      RemoteStorageConfig.read(await request('/storage/config'));

  Future<RemoteStorageConfig> updateStorageConfig(
      RemoteStorageConfig config) async {
    final result =
        await request('/storage/config', method: 'PUT', data: config.toJson());
    if (result['ok'] == false) throw const HttpException('Update rejected');
    return result.containsKey('config') || result.containsKey('database')
        ? RemoteStorageConfig.read(result)
        : config;
  }

  Future<StorageTestResult> testStorageConfig(
          RemoteStorageConfig config) async =>
      StorageTestResult.read(await request('/storage/test',
          data: config.toJson(), validation: true));

  static const codingProject = 'default';

  String _codingQuery(String project, {bool includeArchived = false}) =>
      'project=${Uri.encodeQueryComponent(project)}${includeArchived ? '&include_archived=1' : ''}';

  Future<List<CodingJob>> codingJobs(String project,
      {bool includeArchived = false}) async {
    final query = _codingQuery(project, includeArchived: includeArchived);
    try {
      return codingJobsFrom(await request('/coding/state?$query'));
    } catch (_) {
      try {
        return codingJobsFrom(
            await request('/coding/copy?$query', allowMissing: true));
      } catch (_) {
        return const [];
      }
    }
  }

  Future<CodingJob?> codingJob(String project, String id) async {
    try {
      final data = await request(
          '/coding/jobs/${Uri.encodeComponent(id)}?${_codingQuery(project)}',
          allowMissing: true);
      final job = data['job'] is Json ? data['job'] as Json : data;
      final parsed = CodingJob.read(job);
      return parsed.id.isEmpty ? null : parsed;
    } catch (_) {
      return null;
    }
  }

  Future<Json> archiveCodingJob(String project, String id) => request(
      '/coding/jobs/${Uri.encodeComponent(id)}/archive?${_codingQuery(project)}',
      data: {});

  Future<Json> unarchiveCodingJob(String project, String id) => request(
      '/coding/jobs/${Uri.encodeComponent(id)}/unarchive?${_codingQuery(project)}',
      data: {});

  Future<Json> deleteCodingJob(String project, String id) => request(
      '/coding/jobs/${Uri.encodeComponent(id)}/delete?${_codingQuery(project)}',
      data: {});

  Future<RepositoryStatus> repositoryStatus(String project, String repo) async {
    final uri = Uri(path: '/coding/repository-status', queryParameters: {
      'project': project,
      'repo': repo,
    });
    try {
      return RepositoryStatus.read(
          await request(uri.toString(), allowMissing: true));
    } catch (_) {
      return RepositoryStatus.unknown;
    }
  }

  String _githubReposPath(String path, {String? project, String? accountId}) {
    final query = Uri(queryParameters: {
      if (project?.trim().isNotEmpty == true) 'project': project!.trim(),
      if (accountId?.trim().isNotEmpty == true) 'account_id': accountId!.trim(),
    }).query;
    return query.isEmpty ? path : '$path?$query';
  }

  /// Lists GitHub repositories. Null means GitHub is unavailable.
  Future<List<GithubRepo>?> githubRepos(
      {String? project, String? accountId}) async {
    Future<List<GithubRepo>?> load(String path) async {
      try {
        return GithubRepo.tryList(await request(
            _githubReposPath(path, project: project, accountId: accountId),
            allowMissing: true));
      } catch (_) {
        return null;
      }
    }

    return await load('/coding/github/repos') ??
        await load('/github/repos');
  }

  Future<GithubRepo> createGithubRepo(
      {required String name,
      String? org,
      String? description,
      bool private = true}) async {
    final data = {
      'name': name.trim(),
      if (org?.trim().isNotEmpty == true) 'org': org!.trim(),
      if (description?.trim().isNotEmpty == true)
        'description': description!.trim(),
      'private': private,
      'auto_init': true,
    };
    Json result;
    try {
      result = await request('/coding/github/repos', data: data);
    } on WorkerError catch (error) {
      if (error.status != 404) rethrow;
      result = await request('/github/repos', data: data);
    }
    final repo = GithubRepo.fromCreate(result);
    if (!repo.fullName.contains('/')) throw const FormatException();
    return repo;
  }

  Future<Json> request(String path,
      {Json? data,
      Asset? upload,
      String? method,
      bool allowMissing = false,
      bool validation = false}) async {
    final body = await _send(path,
        data: data,
        upload: upload,
        method: method,
        allowMissing: allowMissing,
        validation: validation);
    return body is List ? {'items': body} : body as Json;
  }

  Future<Object?> _send(String path,
      {Json? data,
      Asset? upload,
      String? method,
      bool allowMissing = false,
      bool validation = false}) async {
    final session = core;
    if (session != null) await session.ensureFresh();
    final uri = Uri.parse('$origin/api$path');
    final http.BaseRequest req;
    if (upload != null) {
      req = http.MultipartRequest('POST', uri)
        ..fields.addAll(data!.cast<String, String>())
        ..files.add(
          await http.MultipartFile.fromPath(
            'file',
            upload.path,
            filename: upload.name,
          ),
        );
    } else {
      final r = http.Request(method ?? (data == null ? 'GET' : 'POST'), uri);
      if (data != null) {
        r.headers['content-type'] = 'application/json';
        r.body = jsonEncode(data);
      }
      req = r;
    }
    req.headers['Accept-Language'] = language;
    req.headers['X-API-Version'] = '2026-12-22';
    req.followRedirects = false;
    req.headers.addAll(headers);
    final response = await client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(Duration(seconds: path == '/health' ? 6 : 90));
    if (allowMissing && response.statusCode == 404) return <String, dynamic>{};
    if (validation && [400, 422].contains(response.statusCode)) {
      return {
        ...jsonDecode(utf8.decode(response.bodyBytes)) as Json,
        'ok': false
      };
    }
    if (response.statusCode == 401 && session != null) {
      try {
        // Core tells whether the person signed out in another Blasto app.
        await session.refresh();
      } on Exception {
        // The request still fails with its own status.
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (response.statusCode == 402) {
        Object? body;
        try {
          body = jsonDecode(utf8.decode(response.bodyBytes));
        } on FormatException {
          // Preserve the HTTP error for non-JSON responses.
        }
        if (body is Json && body['code'] == 'LICENSE_SUSPENDED') {
          onSuspended?.call(body);
        }
      }
      throw WorkerError(response.statusCode);
    }
    if (response.bodyBytes.isEmpty) return <String, dynamic>{};
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    if (body is Json && path != '/app-switcher' && path != '/entitlements') {
      final block = body['switcher'];
      final revision = body['entitlements_revision'] ??
          (block is Json ? block['revision'] : null);
      if (revision is int) onEntitlementRevision?.call(revision);
    }
    return body;
  }
}

class WorkerError extends HttpException {
  WorkerError(this.status) : super('Worker returned $status');
  final int status;
}

extension SetupEmailApi on Worker {
  Future<Json> _call(String path, {Json? data, String? method}) async {
    final result = await request(path, data: data, method: method);
    if (result['ok'] == false ||
        result['success'] == false ||
        result['error'] != null ||
        result['sent'] == false) {
      throw const HttpException('Request declined');
    }
    return result;
  }

  Future<Walkthrough> walkthrough() async {
    final result = await _call('/setup/walkthrough');
    final steps = result['steps'];
    if (steps is! List || steps.whereType<Json>().isEmpty) {
      throw const FormatException();
    }
    return Walkthrough.read(result);
  }

  Future<Json> saveProgress(bool dismissed) =>
      _call('/setup/walkthrough/progress', data: {'dismissed': dismissed});

  /// Records this client on Core walkthrough Step 6. Failures stay silent.
  Future<void> acknowledgePairing() async {
    if (_pairingSent || token == null) return;
    _pairingSent = true;
    try {
      await request('/setup/walkthrough/progress',
          data: {'client': 'vibe-mobile'});
    } catch (_) {
      // A missing route or network error must not block pairing or login.
    }
  }

  Future<Json> forgotPassword(String email) =>
      _call('/auth/forgot-password', data: {'email': email});
  Future<Json> resetPassword(String token, String newPassword) =>
      _call('/auth/reset-password',
          data: {'token': token, 'newPassword': newPassword});
  Future<Json> requestVerification(String email) =>
      _call('/auth/verify-email/request', data: {'email': email});
  Future<Json> confirmVerification(String token) =>
      _call('/auth/verify-email/confirm', data: {'token': token});

  Future<EmailPreferences> emailPreferences() async {
    final result = await _call('/notifications/email/preferences');
    final data = result['preferences'] ?? result;
    if (data is! Json) throw const FormatException();
    final fields = {...data}
      ..removeWhere((k, _) => k == 'ok' || k == 'success');
    if (!fields.values.any((v) => v is bool)) throw const FormatException();
    return EmailPreferences(fields);
  }

  Future<Json> savePreferences(EmailPreferences preferences) =>
      _call('/notifications/email/preferences',
          method: 'PUT', data: preferences.toJson());

  Future<EmailStatus> emailStatus() async {
    final result = await _call('/email/status');
    if (result['configured'] is! bool) throw const FormatException();
    return EmailStatus.read(result);
  }

  Future<Json> sendTestEmail(String to) =>
      _call('/email/test', data: {if (to.isNotEmpty) 'to': to});
}

extension SchedulesApi on Worker {
  Future<bool> supportsSchedules() async {
    final data = await request('/capabilities', allowMissing: true);
    final flags = data['capabilities'];
    return flags is Json &&
        flags['schedules'] == true &&
        flags['schedules_api_version'] == 'v1';
  }

  Future<List<ScheduleProject>> scheduleProjects() =>
      _list('/projects', 'projects', ScheduleProject.read);

  String _schedules(String projectId, [String? id]) {
    final path = '${_project(projectId)}/schedules';
    return id == null ? path : '$path/${Uri.encodeComponent(id)}';
  }

  Future<Json> _scheduleRequest(String path,
      {String? method, Json? data}) async {
    final result = await request(path, method: method, data: data);
    if (result['ok'] != true || result['api_version'] != 'v1') {
      throw const FormatException();
    }
    return result;
  }

  Future<List<Schedule>> listSchedules(
      {String? projectId, String? status}) async {
    final query = Uri(queryParameters: {
      if (projectId != null) 'project_id': projectId,
      if (status != null) 'status': status,
    }).query;
    final data = await _scheduleRequest(
        query.isEmpty ? '/schedules' : '/schedules?$query');
    return Schedule.list(data['schedules']);
  }

  Future<({List<Schedule> schedules, List<ScheduleRun> runs})> projectSchedules(
      String projectId) async {
    final data = await _scheduleRequest(_schedules(projectId));
    return (
      schedules: Schedule.list(data['schedules']),
      runs: ScheduleRun.list(data['runs'])
    );
  }

  Future<({List<ScheduleRun> runs, int? nextOffset})> scheduleRuns(
      String projectId, String id,
      {int offset = 0}) async {
    final data = await _scheduleRequest(
        '${_schedules(projectId, id)}/runs?offset=$offset');
    final next = data['next_offset'];
    return (
      runs: ScheduleRun.list(data['runs']),
      nextOffset: next is int && next > offset ? next : null
    );
  }

  Schedule _saved(Json data, [String? id]) {
    final row = data['schedule'];
    if (row is! Json) throw const FormatException();
    final schedule = Schedule.read(row);
    if (schedule.id.isEmpty || id != null && schedule.id != id) {
      throw const FormatException();
    }
    return schedule;
  }

  Future<Schedule> createSchedule(String projectId, Json input) async =>
      _saved(await _scheduleRequest(_schedules(projectId), data: input));

  Future<Schedule> dailyBugReview(String projectId, {String? repo}) =>
      createSchedule(projectId, {
        'preset': 'daily_bug_review',
        if (repo != null) 'repo': repo,
      });

  Future<Schedule> updateSchedule(
          String projectId, String id, Json changes) async =>
      _saved(
          await _scheduleRequest(_schedules(projectId, id),
              method: 'PATCH', data: changes),
          id);

  Future<Schedule> pauseSchedule(String projectId, String id) async => _saved(
      await _scheduleRequest('${_schedules(projectId, id)}/pause', data: {}),
      id);

  Future<Schedule> resumeSchedule(String projectId, String id) async => _saved(
      await _scheduleRequest('${_schedules(projectId, id)}/resume', data: {}),
      id);

  Future<({Schedule schedule, ScheduleRun run})> runSchedule(
      String projectId, String id) async {
    final data =
        await _scheduleRequest('${_schedules(projectId, id)}/run', data: {});
    final run = data['run'];
    if (run is! Json || run['schedule_id'] != id) throw const FormatException();
    return (schedule: _saved(data, id), run: ScheduleRun.read(run));
  }

  Future<void> deleteSchedule(String projectId, String id) async {
    final data =
        await _scheduleRequest(_schedules(projectId, id), method: 'DELETE');
    if (data['deleted'] != true || data['id'] != id) {
      throw const FormatException();
    }
  }
}

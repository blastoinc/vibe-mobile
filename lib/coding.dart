import 'dart:math' as math;

import 'attachments.dart';
import 'domain.dart';
import 'server.dart';

/// The server checks this limit again.
const maxSessionRepos = 10;

/// How much of the sessions that were opened last stays on this device.
const keptSessions = 5, keptMessages = 20, keptCharacters = 40000;

String _text(Object? value) => value is String ? value.trim() : '';
Json _map(Object? value) => value is Json ? value : const {};
List<Json> _maps(Object? value) =>
    value is List ? value.whereType<Json>().toList() : const [];
List<String> _texts(Object? value) => value is List
    ? [
        for (final item in value)
          if (_text(item).isNotEmpty) _text(item)
      ]
    : const [];

/// The events that carry text of the assistant, as on the web.
final _spoken = RegExp(
    r'^(?:assistant|message|text|reply|response)|_(?:message|text|reply)$');

bool _set(Object? value) => value != null && value != false && value != '';

/// The repositories of the project. Without any, a session can use every
/// repository of the account.
class ProjectRepos {
  const ProjectRepos([this.names = const [], this.primary = '']);
  final List<String> names;
  final String primary;

  bool has(String name) =>
      names.any((item) => item.toLowerCase() == name.toLowerCase());

  static ProjectRepos read(Json data) {
    for (final project in _maps(data['projects'])) {
      if (project['id'] == Worker.codingProject) {
        return ProjectRepos(
            _texts(project['repos']), _text(project['primary_repo']));
      }
    }
    return const ProjectRepos();
  }

  /// The saved choice without repositories that left the project.
  RepoBinding? choose(RepoBinding? saved) {
    final names = [
      if (saved != null && saved.provider == VcsProvider.github)
        for (final name in saved.repos)
          if (this.names.isEmpty || has(name)) name
    ];
    final fallback = primary.isEmpty ? this.names.firstOrNull : primary;
    if (names.isEmpty && fallback != null) names.add(fallback);
    if (names.isEmpty) return null;
    return RepoBinding(VcsProvider.github, names.first,
        defaultBranch: names.first == saved?.repo ? saved!.defaultBranch : 'main',
        others: names.skip(1).take(maxSessionRepos - 1).toList());
  }
}

/// What a person wrote, with the files of the message.
class CodingMessage {
  const CodingMessage(this.text, [this.files = const []]);
  final String text;
  final List<SentFile> files;

  static List<CodingMessage> list(Object? texts, [Object? files]) => [
        if (texts is List)
          for (final (index, text) in texts.indexed)
            if (_text(text).isNotEmpty)
              CodingMessage(
                  _text(text),
                  SentFile.list(files is List && index < files.length
                      ? files[index]
                      : null))
      ];
}

/// What people wrote in one turn, and the answer to it.
class CodingTurn {
  const CodingTurn(this.messages, this.reply,
      {this.error = '', this.status = ''});
  final List<CodingMessage> messages;
  final String reply;

  /// Why the turn failed, as Blasto Core tells it.
  final String error;

  /// How an earlier turn ended: finished, interrupted or stopped.
  final String status;

  int get count => messages.length + (reply.isEmpty ? 0 : 1);
  int get size => messages.fold(reply.length + error.length,
      (sum, message) => sum + message.text.length);
}

class QueuedMessage {
  const QueuedMessage(this.id, this.text,
      {this.failed = false, this.files = const []});
  final String id, text;
  final bool failed;
  final List<SentFile> files;
}

/// What people can do with the turn of a session.
enum SessionAction {
  pause,
  resume,
  stop;

  static List<SessionAction> of(String status) => switch (status) {
        'waiting' || 'running' => const [pause, stop],
        'paused' => const [resume, stop],
        'stopped' => const [resume],
        'needs_human' => const [stop],
        _ => const []
      };
}

/// A pull request of a session.
class SessionPull {
  const SessionPull(this.url, {this.title = '', this.status = ''});
  final Uri url;
  final String title;

  /// open, conflict, merged, closed or archived. Empty when the server says
  /// something else.
  final String status;
  String get repo => url.pathSegments.take(2).join('/');
  int get number => int.parse(url.pathSegments[3]);

  /// It can still change on GitHub.
  bool get changes => ['open', 'conflict', ''].contains(status);

  /// The linked pull request of a job comes first, then the others, once each.
  static List<SessionPull> list(Json job) {
    final linked = [
      job['pr'],
      if (!_set(job['pr_unlinked'])) job['pr_url']
    ].map(_text).where((url) => url.isNotEmpty).firstOrNull;
    final others = job['prs'];
    final known = job['merge_status'] ??
        switch (job['status']) {
          'pr' => 'open',
          'merged' || 'closed' => job['status'],
          _ => null
        };
    final found = <String, SessionPull>{};
    for (final item in [
      if (linked != null)
        {'url': linked, 'title': job['pr_title'], 'merge_status': known},
      if (others is List) ...others
    ]) {
      final Json data = item is Json ? item : {'url': item};
      final url = Uri.tryParse(_text(data['url']));
      if (url == null ||
          url.scheme != 'https' ||
          url.host != 'github.com' ||
          !RegExp(r'^/[\w.-]+/[\w.-]+/pull/[1-9]\d*/?$').hasMatch(url.path)) {
        continue;
      }
      final pull = SessionPull(url,
          title: _text(data['title']),
          status: _status(data, archived: _set(job['archived_at'])));
      final key = '${pull.repo}#${pull.number}'.toLowerCase();
      final first = found[key];
      // The newest turn may not know the status of its pull request. The list
      // does.
      found[key] = first == null
          ? pull
          : SessionPull(first.url,
              title: first.title.isEmpty ? pull.title : first.title,
              status: known == null ? pull.status : first.status);
    }
    return found.values.toList();
  }

  /// Merged or closed wins over an old conflict.
  static String _status(Json pull, {required bool archived}) {
    final status =
        _text(pull['merge_status'] ?? pull['status'] ?? pull['state'])
            .toLowerCase();
    archived = archived || _set(pull['archived']);
    if (_set(pull['merged']) || status == 'merged') return 'merged';
    if (status == 'closed') return archived ? 'archived' : 'closed';
    if (_set(pull['archived']) || status == 'archived') return 'archived';
    if (['conflict', 'conflicting'].contains(status) ||
        pull['mergeable'] == false ||
        pull['mergeable_state'] == 'dirty') {
      return 'conflict';
    }
    return ['', 'open'].contains(status) ? 'open' : '';
  }
}

/// An open pull request of a repository.
class PullRequest {
  const PullRequest(this.number, this.title,
      {this.branch = '', this.base = '', this.sha = '', this.draft = false});
  final int number;
  final String title, branch, base;

  /// The commit that a merge takes.
  final String sha;
  final bool draft;

  /// GitHub checks for conflicts and required checks when it merges.
  bool get ready => !draft && sha.isNotEmpty;

  static List<PullRequest> list(Object? data) {
    if (data is! List) throw const FormatException('No pull request list');
    return [
      for (final item in _maps(data))
        if (item['number'] case final int number
            when number > 0 && (item['state'] ?? 'open') == 'open')
          PullRequest(number, _text(item['title']),
              branch: _text(_map(item['head'])['ref']),
              base: _text(_map(item['base'])['ref']),
              sha: _text(_map(item['head'])['sha']),
              draft: item['draft'] == true)
    ];
  }
}

/// One coding job with the whole session around it.
class CodingSession {
  const CodingSession(
      {required this.job,
      this.status = '',
      this.repos = const [],
      this.history = const [],
      this.turn = const CodingTurn([], ''),
      this.queue = const [],
      this.options = const [],
      this.next,
      this.pulls = const [],
      this.pull,
      this.pullFailed = false,
      this.mergeHead = '',
      this.version,
      this.approved = false,
      this.steering = false,
      this.partial = '',
      this.said = '',
      this.model = '',
      this.family = '',
      this.speed = ''});
  final CodingJob job;
  final String status, model, family, speed;
  final List<String> repos, options;
  final List<CodingTurn> history;
  final CodingTurn turn;
  final List<QueuedMessage> queue;

  /// The job that continues this session.
  final String? next;
  final List<SessionPull> pulls;

  /// The one that the button opens: of this turn, or else the latest of the
  /// earlier turns.
  final SessionPull? pull;

  /// GitHub refused to open the pull request.
  final bool pullFailed;

  /// The commit to merge. Empty when the pull request cannot be merged here.
  final String mergeHead;

  /// The result that waits for approval. Null when nothing does.
  final Object? version;
  final bool approved;

  /// A message interrupted the turn and starts next.
  final bool steering;

  /// The text that is being written, and the last one that was finished.
  final String partial, said;

  String get id => job.id;

  /// More can appear without a new message.
  bool get live =>
      ['running', 'waiting'].contains(status) ||
      !['paused', 'stopped', 'blocked', 'needs_human'].contains(status) &&
          queue.any((item) => !item.failed);

  /// What to show of the answer before the turn ends, after [last]. A finished
  /// text stays until the next one starts.
  String? writing(String? last) {
    if (status != 'running') return null;
    if (partial.isNotEmpty) return partial;
    if (last == null || said.isEmpty) return last;
    // Blasto Core shortens long texts once they are finished.
    final start = said.substring(0, math.min(said.length, 100));
    return last.length >= said.length && last.startsWith(start) ? last : said;
  }

  /// The newest turns in the shape that [CodingSession.read] takes, or null if
  /// not even the last one fits. What people can do with the session is left
  /// out, because only the server knows that.
  Json? get copy {
    final turns = <CodingTurn>[];
    var count = 0, size = 0;
    for (final item in [turn, ...history.reversed]) {
      count += item.count;
      size += item.size;
      if (size > keptCharacters || turns.isNotEmpty && count > keptMessages) {
        break;
      }
      turns.insert(0, item);
    }
    if (count == 0 || turns.isEmpty) return null;
    List<String> texts(CodingTurn turn) =>
        [for (final message in turn.messages) message.text];
    List<List<Json>> files(CodingTurn turn) => [
          for (final message in turn.messages)
            [
              for (final file in message.files) {'id': file.id, 'name': file.name}
            ]
        ];
    return {
      'task_id': id,
      'title': job.title,
      'provider': model,
      'resolved': {'family': family, 'speed': speed},
      'chat_history': [
        for (final turn in turns.take(turns.length - 1))
          {
            'messages': texts(turn),
            'attachments': files(turn),
            'report': turn.reply,
            'error': turn.error,
            'status': turn.status
          }
      ],
      'chat_messages': texts(turns.last),
      'chat_attachments': files(turns.last),
      'report': turns.last.reply,
    };
  }

  factory CodingSession.read(Json j) {
    final resolved = _map(j['resolved']), question = _map(j['human_question']);
    final ran = _text(j['result_provider']);
    String first(List<Object?> values) =>
        values.map(_text).firstWhere((v) => v.isNotEmpty, orElse: () => '');
    final asked = j['status'] == 'needs_human';
    final repos = _texts(j['repos']), repo = _text(j['repo']);
    final status = _text(j['status']), review = _map(j['review']);
    final pulls = SessionPull.list(j);
    // The commit to merge belongs to the linked pull request alone.
    final linked =
        SessionPull.list({...j, 'prs': null}).isEmpty ? null : pulls.first;
    final mergeable = linked?.status == 'open' &&
        _set(j['id']) &&
        (j['kind'] ?? 'code') == 'code' &&
        ['review', 'completed', 'pr'].contains(status);
    final approved = _set(review['cleared']);
    final last = _maps(j['chat_history']).lastOrNull;
    return CodingSession(
        job: CodingJob.read(j),
        status: status,
        repos: repos.isEmpty && repo.isNotEmpty ? [repo] : repos,
        history: [
          for (final turn in _maps(j['chat_history']))
            CodingTurn(
                CodingMessage.list(turn['messages'], turn['attachments']),
                first([turn['report'], turn['question']]),
                error: _text(turn['error']),
                status: _text(turn['status']))
        ],
        turn: CodingTurn(
            j['chat_messages'] is List
                ? CodingMessage.list(j['chat_messages'], j['chat_attachments'])
                : CodingMessage.list([
                    j['prompt'],
                    for (final item in _maps(j['additions'])) item['text']
                  ]),
            [
              _text(j['report']),
              if (asked) ...[_text(question['question']), _text(question['context'])]
            ].where((part) => part.isNotEmpty).join('\n\n'),
            error: _text(j['error'])),
        queue: [
          for (final item in _maps(j['chat_queue']))
            QueuedMessage(_text(item['id']), _text(item['text']),
                failed: _set(item['failed']),
                files: SentFile.list(item['attachments']))
        ],
        options: asked ? _texts(question['options']) : const [],
        next: _text(j['chat_next']).isEmpty ? null : _text(j['chat_next']),
        pulls: pulls,
        pull: linked ?? pulls.lastOrNull,
        pullFailed: _set(j['pr_error']),
        mergeHead: mergeable ? _text(j['pr_head']) : '',
        version: approved || _set(review['trashed']) ? null : review['version'],
        approved: approved,
        steering: status == 'waiting' &&
            last?['status'] == 'interrupted' &&
            last?['task_id'] == j['task_id'],
        partial: _text(j['partial']),
        said: _maps(j['events'])
            .where((event) => _spoken.hasMatch(_text(event['type'])))
            .map((event) => _text(event['summary']))
            .lastWhere((text) => text.isNotEmpty, orElse: () => ''),
        model: [
          ran.isEmpty ? first([j['provider'], resolved['provider']]) : ran,
          ran.isEmpty
              ? first([resolved['model'], j['model']])
              : _text(j['result_model'])
        ].where((part) => part.isNotEmpty).join('/'),
        family: _text(resolved['family']),
        speed: _text(resolved['speed']));
  }
}

/// What the app needs to start, in one answer. A part that the server could
/// not read is null.
typedef CodingStart = ({
  ProjectRepos repos,
  CodingState? state,
  CodingSession? session
});

CodingSession? _session(Json data) {
  final job = CodingSession.read(data['job'] is Json ? data['job'] : data);
  return job.id.isEmpty ? null : job;
}

/// Coding sessions of the signed-in account, on the same routes as the web.
extension CodingApi on Worker {
  String _path(String path) =>
      '/coding/$path?project=${Uri.encodeQueryComponent(Worker.codingProject)}';
  String _job(String id, [String section = '']) =>
      _path('jobs/${Uri.encodeComponent(id)}$section');

  /// The projects, the list and one session: [id], or the one with the latest
  /// activity. Null when the server cannot answer them together.
  Future<CodingStart?> codingStart(String? id) async {
    final job = id == null ? '' : '&job=${Uri.encodeQueryComponent(id)}';
    try {
      final data = await request(
          '${_path('bootstrap')}&include_archived=1$job',
          allowMissing: true);
      if (data['projects'] is! Json) return null;
      return (
        repos: ProjectRepos.read(data['projects']),
        state: CodingState.read(_map(data['state'])),
        session: _session(_map(data['job']))
      );
    } catch (_) {
      return null;
    }
  }

  Future<ProjectRepos> projectRepos() async => ProjectRepos.read(
      await request(_path('projects'), allowMissing: true));

  /// Adds one repository to the project as the server has it now.
  Future<ProjectRepos> addProjectRepo(String name) async {
    final now = await projectRepos();
    if (now.has(name)) return now;
    final names = [...now.names, name];
    await request('/coding/projects/${Worker.codingProject}',
        method: 'PUT', data: {'repos': names});
    return ProjectRepos(names, now.primary.isEmpty ? name : now.primary);
  }

  /// Null means that the server has no such session. While Blasto Core is
  /// unreachable, this is the copy that Vibe saved.
  Future<CodingSession?> codingSession(String id) async {
    Json data;
    try {
      data = await request(_job(id), allowMissing: true);
    } on WorkerError catch (error) {
      if (!error.coreLost) rethrow;
      data = await request(
          '${_path('copy')}&job=${Uri.encodeQueryComponent(id)}',
          allowMissing: true);
      if (data['job'] is! Json) rethrow;
    }
    return _session(data);
  }

  /// Each finished turn continues in a new job. The newest has the whole
  /// session. [first] is the answer for [id] if it was already asked for.
  Future<CodingSession?> latestSession(String id,
      {Future<CodingSession?>? first}) async {
    final seen = {id};
    var job = await (first ?? codingSession(id)), next = job?.next;
    while (next != null && seen.add(next)) {
      final newer = await codingSession(next);
      if (newer == null || newer.job.archived) break;
      job = newer;
      next = newer.next;
    }
    return job;
  }

  /// Starts a session under an ID chosen here, so that a second try after a
  /// lost answer cannot start it twice.
  Future<String> startSession(String id, String text,
      {List<String> repos = const [],
      Model? model,
      List<String> files = const []}) async {
    try {
      await request(_path('tasks/submit'), data: {
        'id': id,
        'spec': text,
        'kind': 'code',
        'work_type': 'auto',
        'repo': repos.firstOrNull ?? '',
        if (repos.length > 1) 'repos': repos,
        if (model != null) ...{
          'provider': model.family == 'gemini' ? 'gemini_cli' : model.family,
          'model': model.id.substring(model.family.length + 1),
        },
        if (files.isNotEmpty) 'attachment_ids': files,
      });
    } catch (_) {
      // The server may have the session although its answer was lost.
      final started = await codingSession(id).catchError((_) => null);
      if (started == null) rethrow;
      // The names of the files stand in for a message without words.
      if (text.isNotEmpty && started.turn.messages.firstOrNull?.text != text) {
        rethrow;
      }
    }
    return id;
  }

  /// Answers a question, adds to a waiting task or sends a message. While a
  /// turn runs or is held, the server queues the message or steers with it, as
  /// the user chose in Blasto Core. Returns the job that has the message.
  Future<String> reply(CodingSession session, String text,
      {List<String> files = const []}) async {
    final section = switch (session.status) {
      'needs_human' => 'answer',
      'waiting' => 'append',
      _ => 'messages'
    };
    final data = await request(_job(session.id, '/$section'), data: {
      section == 'answer' ? 'answer' : 'text': text,
      // Only steering gets a message past a turn that failed.
      if (session.status == 'blocked') 'mode': 'steer',
      if (files.isNotEmpty) 'attachment_ids': files,
    });
    final id = _text(data['task_id']);
    return id.isEmpty ? session.id : id;
  }

  Future<void> removeQueued(String id, String message) =>
      request(_job(id, '/messages/${Uri.encodeComponent(message)}'),
          method: 'DELETE', data: {});

  /// Sends a queued message now. It interrupts a turn that runs.
  Future<void> steerQueued(String id, String message) =>
      request(_job(id, '/messages/${Uri.encodeComponent(message)}/steer'),
          data: {});

  Future<void> controlSession(String id, SessionAction action) =>
      request(_job(id, '/${action.name}'), data: {});

  /// Starts waiting work again for the whole project.
  Future<void> resumeWork() =>
      request(_path('control'), data: {'action': 'resume'});

  Future<void> approve(CodingSession session) =>
      request(_path('review'), data: {
        'action': 'approve',
        'items': [
          {'task_id': session.id, 'version': session.version}
        ]
      });

  /// Whether the result still waits for approval in the same version. The copy
  /// that Vibe saved cannot tell.
  Future<bool> stillWaits(CodingSession session) async {
    final now = _session(await request(_job(session.id)));
    return now?.version == session.version;
  }

  Future<List<PullRequest>> openPulls(String repo) async =>
      PullRequest.list((await request(
              '${_path('github/pulls')}&repo=${Uri.encodeQueryComponent(repo)}'))[
          'items']);

  /// The server checks the pull request again and squashes it. False means
  /// that GitHub did not confirm the merge.
  Future<bool> mergePull(String repo, int number, String sha) async {
    final data = await request(_path('github/pulls/merge'), data: {
      'repo': repo,
      'number': number,
      'sha': sha,
      'strategy': 'squash'
    });
    return data['merged'] == true;
  }

  /// Null when this server keeps no files, so nothing can be checked here.
  Future<AttachmentPolicy?> attachmentPolicy() async => AttachmentPolicy.read(
      await request('/attachments/policy', allowMissing: true));

  /// Uploads a file and returns it with the ID that messages use.
  Future<Asset> uploadAttachment(Asset file) async {
    final data = await request('/attachments', data: {}, upload: file);
    final id = _text(_map(data['attachment'])['id']);
    if (id.isEmpty) throw const FormatException();
    return Asset(id, file.name, file.path, file.size, file.mime);
  }
}

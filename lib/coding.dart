import 'attachments.dart';
import 'domain.dart';
import 'server.dart';

/// The server checks this limit again.
const maxSessionRepos = 10;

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

bool _set(Object? value) => value != null && value != false && value != '';

/// The repositories of the project. Without any, a session can use every
/// repository of the account.
class ProjectRepos {
  const ProjectRepos([this.names = const [], this.primary = '']);
  final List<String> names;
  final String primary;

  bool has(String name) =>
      names.any((item) => item.toLowerCase() == name.toLowerCase());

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
      this.pull,
      this.pullTitle = '',
      this.pullFailed = false,
      this.mergeHead = '',
      this.version,
      this.approved = false,
      this.steering = false,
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
  final Uri? pull;
  final String pullTitle;

  /// GitHub refused to open the pull request.
  final bool pullFailed;

  /// The commit to merge. Empty when the pull request cannot be merged here.
  final String mergeHead;

  /// The result that waits for approval. Null when nothing does.
  final Object? version;
  final bool approved;

  /// A message interrupted the turn and starts next.
  final bool steering;

  String get id => job.id;

  /// The repository and number in [pull].
  ({String repo, int number}) get pullTarget {
    final parts = pull!.pathSegments;
    return (repo: '${parts[0]}/${parts[1]}', number: int.parse(parts[3]));
  }

  /// More can appear without a new message.
  bool get live =>
      ['running', 'waiting'].contains(status) ||
      !['paused', 'stopped', 'blocked', 'needs_human'].contains(status) &&
          queue.any((item) => !item.failed);

  factory CodingSession.read(Json j) {
    final resolved = _map(j['resolved']), question = _map(j['human_question']);
    final ran = _text(j['result_provider']);
    String first(List<Object?> values) =>
        values.map(_text).firstWhere((v) => v.isNotEmpty, orElse: () => '');
    final asked = j['status'] == 'needs_human';
    final repos = _texts(j['repos']), repo = _text(j['repo']);
    final url = Uri.tryParse(
        first([j['pr'], if (!_set(j['pr_unlinked'])) j['pr_url']]));
    final pull = url != null &&
            url.scheme == 'https' &&
            url.host == 'github.com' &&
            RegExp(r'^/[\w.-]+/[\w.-]+/pull/[1-9]\d*/?$').hasMatch(url.path)
        ? url
        : null;
    final status = _text(j['status']), review = _map(j['review']);
    final state = first([
      j['merge_status'],
      switch (status) {
        'pr' => 'open',
        'merged' || 'closed' => status,
        _ => _set(j['pr_url']) && !_set(j['pr_unlinked']) ? 'open' : ''
      }
    ]);
    final mergeable = pull != null &&
        state == 'open' &&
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
        pull: pull,
        pullTitle: _text(j['pr_title']),
        pullFailed: _set(j['pr_error']),
        mergeHead: mergeable ? _text(j['pr_head']) : '',
        version: approved || _set(review['trashed']) ? null : review['version'],
        approved: approved,
        steering: status == 'waiting' &&
            last?['status'] == 'interrupted' &&
            last?['task_id'] == j['task_id'],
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

/// Coding sessions of the signed-in account, on the same routes as the web.
extension CodingApi on Worker {
  String _path(String path) =>
      '/coding/$path?project=${Uri.encodeQueryComponent(Worker.codingProject)}';
  String _job(String id, [String section = '']) =>
      _path('jobs/${Uri.encodeComponent(id)}$section');

  Future<ProjectRepos> projectRepos() async {
    final data = await request(_path('projects'), allowMissing: true);
    for (final project in _maps(data['projects'])) {
      if (project['id'] == Worker.codingProject) {
        return ProjectRepos(
            _texts(project['repos']), _text(project['primary_repo']));
      }
    }
    return const ProjectRepos();
  }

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
    final job = CodingSession.read(data['job'] is Json ? data['job'] : data);
    return job.id.isEmpty ? null : job;
  }

  /// Each finished turn continues in a new job. The newest has the whole
  /// session.
  Future<CodingSession?> latestSession(String id) async {
    final seen = {id};
    var job = await codingSession(id), next = job?.next;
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

  /// The server checks the pull request again and squashes it. False means
  /// that GitHub did not confirm the merge.
  Future<bool> mergePull(CodingSession session) async {
    final (:repo, :number) = session.pullTarget;
    final data = await request(_path('github/pulls/merge'), data: {
      'repo': repo,
      'number': number,
      'sha': session.mergeHead,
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

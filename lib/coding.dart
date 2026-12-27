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

/// What people wrote in one turn, and the answer to it.
class CodingTurn {
  const CodingTurn(this.messages, this.reply);
  final List<String> messages;
  final String reply;
}

class QueuedMessage {
  const QueuedMessage(this.id, this.text, {this.failed = false});
  final String id, text;
  final bool failed;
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

  String get id => job.id;

  /// More can appear without a new message.
  bool get live =>
      ['running', 'waiting'].contains(status) ||
      queue.any((item) => !item.failed);

  factory CodingSession.read(Json j) {
    final resolved = _map(j['resolved']), question = _map(j['human_question']);
    final ran = _text(j['result_provider']);
    String first(List<Object?> values) =>
        values.map(_text).firstWhere((v) => v.isNotEmpty, orElse: () => '');
    final asked = j['status'] == 'needs_human';
    final repos = _texts(j['repos']), repo = _text(j['repo']);
    final pull = Uri.tryParse(
        first([j['pr'], if (j['pr_unlinked'] != true) j['pr_url']]));
    return CodingSession(
        job: CodingJob.read(j),
        status: _text(j['status']),
        repos: repos.isEmpty && repo.isNotEmpty ? [repo] : repos,
        history: [
          for (final turn in _maps(j['chat_history']))
            CodingTurn(
                _texts(turn['messages']), first([turn['report'], turn['question']]))
        ],
        turn: CodingTurn(
            j['chat_messages'] is List
                ? _texts(j['chat_messages'])
                : [
                    ..._texts([j['prompt']]),
                    ..._texts([
                      for (final item in _maps(j['additions'])) item['text']
                    ])
                  ],
            [
              _text(j['report']),
              if (asked) ...[_text(question['question']), _text(question['context'])]
            ].where((part) => part.isNotEmpty).join('\n\n')),
        queue: [
          for (final item in _maps(j['chat_queue']))
            QueuedMessage(_text(item['id']), _text(item['text']),
                failed: item['failed'] != null && item['failed'] != false)
        ],
        options: asked ? _texts(question['options']) : const [],
        next: _text(j['chat_next']).isEmpty ? null : _text(j['chat_next']),
        pull: pull != null &&
                pull.scheme == 'https' &&
                pull.host == 'github.com' &&
                RegExp(r'^/[\w.-]+/[\w.-]+/pull/[1-9]\d*/?$')
                    .hasMatch(pull.path)
            ? pull
            : null,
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

  /// Null means that the server has no such session.
  Future<CodingSession?> codingSession(String id) async {
    final data = await request(_job(id), allowMissing: true);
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
      if (started?.turn.messages.firstOrNull != text) rethrow;
    }
    return id;
  }

  /// Answers a question, adds to a waiting task or sends a message. While a
  /// turn runs, the server queues the message or steers with it, as the user
  /// chose in Blasto Core. Returns the job that has the message.
  Future<String> reply(CodingSession session, String text,
      {List<String> files = const []}) async {
    final section = switch (session.status) {
      'needs_human' => 'answer',
      'waiting' => 'append',
      _ => 'messages'
    };
    final data = await request(_job(session.id, '/$section'), data: {
      section == 'answer' ? 'answer' : 'text': text,
      // Nothing runs that this could interrupt, so the message goes out now.
      if (section == 'messages' && session.status != 'running') 'mode': 'steer',
      if (files.isNotEmpty) 'attachment_ids': files,
    });
    final id = _text(data['task_id']);
    return id.isEmpty ? session.id : id;
  }

  Future<void> removeQueued(String id, String message) =>
      request(_job(id, '/messages/${Uri.encodeComponent(message)}'),
          method: 'DELETE', data: {});

  /// Uploads a file and returns it with the ID that messages use.
  Future<Asset> uploadAttachment(Asset file) async {
    final data = await request('/attachments', data: {}, upload: file);
    final id = _text(_map(data['attachment'])['id']);
    if (id.isEmpty) throw const FormatException();
    return Asset(id, file.name, file.path, file.size, file.mime);
  }
}

import 'domain.dart';

String _text(Object? value) => value is String ? value.trim() : '';
Iterable<Json> _rows(Object? value) =>
    value is List ? value.whereType<Json>() : const [];

/// A service where a project can be kept. [signup] is where a person without
/// an account gets one.
class StartService {
  const StartService(this.id, this.name, this.signup);
  final String id, name, signup;
}

class GithubAccount {
  const GithubAccount(this.id, this.label);
  final String id, label;

  static GithubAccount? tryRead(Object? value) {
    if (value is! Json || _text(value['id']).isEmpty) return null;
    return GithubAccount(_text(value['id']), _text(value['account_label']));
  }
}

/// What the server offers for a new project. Null means that it has no guided start.
class StartOptions {
  const StartOptions(this.services, this.account);
  final List<StartService> services;
  final GithubAccount? account;

  static StartOptions? tryRead(Json data) {
    final services = [
      for (final row in _rows(data['services']))
        if (_text(row['id']).isNotEmpty)
          StartService(_text(row['id']),
              _text(row['name']).isEmpty ? _text(row['id']) : _text(row['name']),
              _text(row['signup']))
    ];
    return services.isEmpty
        ? null
        : StartOptions(services, GithubAccount.tryRead(data['account']));
  }
}

/// A project that is set up, with the work that makes its first version.
class StartedProject {
  const StartedProject(this.project, this.name, this.repo, {this.job = ''});
  final String project, name, repo, job;

  factory StartedProject.read(Json data) {
    final project = _text(data['project']), repo = _text(data['repo']);
    if (project.isEmpty || repo.isEmpty) throw const FormatException();
    final name = _text(data['name']);
    return StartedProject(project, name.isEmpty ? project : name, repo);
  }

  StartedProject withJob(String job) =>
      StartedProject(project, name, repo, job: job);
}

/// The code that a person types on GitHub's own page.
class GithubCode {
  const GithubCode(this.code, this.page, this.interval, this.lifetime);
  final String code;
  final Uri page;
  final Duration interval, lifetime;

  factory GithubCode.read(Json data) {
    final code = _text(data['user_code']);
    final page = githubPage(_text(data['verification_uri']));
    if (code.isEmpty || page == null) throw const FormatException();
    int seconds(Object? value, int fallback) =>
        value is int && value > 0 ? value : fallback;
    final interval = seconds(data['interval'], 5);
    return GithubCode(
        code,
        page,
        Duration(seconds: interval < 5 ? 5 : interval),
        Duration(seconds: seconds(data['expires_in'], 900)));
  }
}

/// Only GitHub's own page may ask for the code.
Uri? githubPage(String value) {
  final page = Uri.tryParse(value);
  return page != null &&
          page.scheme == 'https' &&
          page.host == 'github.com' &&
          page.userInfo.isEmpty &&
          !page.hasPort
      ? page
      : null;
}

typedef WorkLine = ({String text, bool mine});

/// One piece of work in Blasto Core: what was asked, what came back and what happens now.
class WorkView {
  const WorkView(this.id, this.status, this.lines,
      {this.repo = '',
      this.next = '',
      this.options = const [],
      this.changes});
  final String id, status, repo;

  /// The work that goes on after this one, if any.
  final String next;

  /// Oldest first.
  final List<WorkLine> lines;

  /// Suggested answers to an open question.
  final List<String> options;

  /// The page with the changes on GitHub.
  final Uri? changes;

  bool get asks => status == 'needs_human';
  bool get active => status == 'waiting' || status == 'running';

  /// Work that can still change without a new message from this device.
  bool get open => active || asks || status == 'paused' || status == 'blocked';

  static WorkView? tryRead(Json? data) {
    final job = data?['job'] is Json ? data!['job'] as Json : data;
    if (job == null) return null;
    final id = _text(job['task_id'] ?? job['id']);
    if (id.isEmpty) return null;
    final status = _text(job['status']);
    final question = job['human_question'];
    final asked = question is Json && status == 'needs_human' ? question : null;
    List<String> words(Object? value) => value is List
        ? [for (final item in value) if (_text(item).isNotEmpty) _text(item)]
        : const [];
    final said = job['chat_messages'] is List
        ? words(job['chat_messages'])
        : [
            if (_text(job['prompt']).isNotEmpty) _text(job['prompt']),
            for (final row in _rows(job['additions']))
              if (_text(row['text']).isNotEmpty) _text(row['text'])
          ];
    final lines = <WorkLine>[
      for (final turn in _rows(job['chat_history'])) ...[
        for (final text in words(turn['messages'])) (text: text, mine: true),
        for (final text in [_text(turn['report']), _text(turn['question'])])
          if (text.isNotEmpty) (text: text, mine: false)
      ],
      for (final text in said) (text: text, mine: true),
      if (_text(job['report']).isNotEmpty)
        (text: _text(job['report']), mine: false),
      if (asked != null)
        (
          text: [_text(asked['question']), _text(asked['context'])]
              .where((text) => text.isNotEmpty)
              .join('\n\n'),
          mine: false
        ),
      for (final row in _rows(job['chat_queue']))
        if (_text(row['text']).isNotEmpty) (text: _text(row['text']), mine: true)
    ];
    return WorkView(id, status, lines,
        repo: _text(job['repo']),
        next: _text(job['chat_next']),
        options: words(asked?['options']),
        changes: githubPage(_text(job['pr']).isNotEmpty
            ? _text(job['pr'])
            : _text(job['pr_url'])));
  }
}

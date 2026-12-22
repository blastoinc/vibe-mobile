import 'domain.dart';
import 'server.dart';

enum MergeMethod { merge, squash, rebase }

enum ReviewAction {
  comment('Comment'),
  approve('Approve'),
  requestChanges('Request changes');

  const ReviewAction(this.label);
  final String label;
}

class Pipeline {
  Pipeline.read(Json j)
      : id = j['id'].toString(),
        name = j['name'],
        branch = j['branch'],
        commit = j['commit'],
        status = j['status'],
        duration = j['duration'] ?? '—';
  final String id, name, branch, commit, status, duration;
}

class PullRequest {
  PullRequest.read(Json j)
      : number = j['number'],
        title = j['title'],
        branch = j['branch'],
        base = j['base'],
        status = j['status'],
        checks = j['checks'] ?? 'unknown',
        summary = j['checksSummary'] ?? '',
        conflicts = j['conflicts'] == true,
        mergeable = j['mergeable'] == true && j['conflicts'] == false,
        comments = List<String>.from(j['comments'] ?? []);
  final int number;
  final String title, branch, status, checks, summary;
  final String? base;
  final bool conflicts, mergeable;
  final List<String> comments;
  String get checkLabel =>
      'Checks: $checks${summary.isEmpty ? "" : " · $summary"}';
  bool get ready =>
      status == 'open' && checks == 'passed' && mergeable && !conflicts;
}

class VcsClient {
  VcsClient(this.worker, this.binding) {
    if (!binding.valid) throw ArgumentError('Invalid repository or branch');
  }
  final Worker? worker;
  final RepoBinding binding;
  String get path => '/vcs/${binding.provider.name}/repos/${binding.repo}';

  late final _runs = <Json>[
    {
      'id': '1',
      'name': 'Build and test',
      'branch': binding.defaultBranch,
      'commit': '48bc934',
      'status': 'passed',
      'duration': '2m 14s'
    },
    {
      'id': '2',
      'name': 'Preview',
      'branch': 'feature/search',
      'commit': 'a1289cf',
      'status': 'running',
      'duration': '36s'
    }
  ];
  late final _pulls = <Json>[
    {
      'number': 42,
      'title': 'Improve project navigation',
      'branch': 'feature/navigation',
      'status': 'open',
      'checks': 'passed',
      'checksSummary': '3/3',
      'mergeable': true,
      'conflicts': false,
      'comments': ['Sam: Looks good.']
    },
    {
      'number': 43,
      'title': 'Add search',
      'branch': 'feature/search',
      'status': 'draft',
      'checks': 'running',
      'mergeable': false,
      'conflicts': false
    }
  ];

  Future<List<Pipeline>> pipelines() async {
    final data = worker == null
        ? _runs
        : ((await worker!.request('$path/pipelines'))['pipelines'] as List)
            .cast<Json>();
    return data.map(Pipeline.read).toList();
  }

  Future<List<PullRequest>> pullRequests() async {
    final data = worker == null
        ? _pulls
        : ((await worker!.request('$path/pulls'))['pulls'] as List)
            .cast<Json>();
    return data.map(PullRequest.read).toList();
  }

  Future<void> rerun(String id) async {
    if (id.isEmpty || id == '.' || id == '..') throw ArgumentError.value(id);
    if (worker == null) {
      _runs
          .firstWhere((r) => r['id'] == id)
          .addAll({'status': 'queued', 'duration': '—'});
      return;
    }
    await worker!
        .request('$path/pipelines/${Uri.encodeComponent(id)}/rerun', data: {});
  }

  Future<void> review(int number, ReviewAction action, String body) async {
    if (worker == null) {
      final pull = _pulls.firstWhere((p) => p['number'] == number);
      (pull['comments'] ??= <String>[]).add('You · ${action.label} $body');
      return;
    }
    await worker!.request('$path/pulls/$number/comments',
        data: {'action': action.name, 'body': body});
  }

  Future<void> merge(PullRequest pull, MergeMethod method) async {
    if (!pull.ready) throw StateError('Pull request is not ready');
    if (worker == null) {
      _pulls.firstWhere((p) => p['number'] == pull.number)['status'] = 'merged';
      return;
    }
    await worker!.request('$path/pulls/${pull.number}/merge',
        data: {'method': method.name});
  }
}

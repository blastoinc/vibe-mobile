import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'coding.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'repo_picker.dart';
import 'server.dart';
import 'theme.dart';

/// The open pull requests of a repository.
class SourceView extends StatefulWidget {
  const SourceView(
      {super.key,
      required this.worker,
      required this.binding,
      required this.onBind,
      required this.onOpen,
      this.project});
  final Worker? worker;
  final RepoBinding? binding;
  final ValueChanged<RepoBinding> onBind;
  final ValueChanged<Uri> onOpen;
  final String? project;
  @override
  State<SourceView> createState() => _SourceViewState();
}

class _SourceViewState extends State<SourceView> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  RepoBinding get binding =>
      widget.binding ??
      RepoBinding(
          VcsProvider.github, widget.worker == null ? 'blastoinc/vibe' : '');
  bool busy = false;
  String? error;
  late final demo = [
    PullRequest(42, strings.navigation,
        branch: 'feature/navigation', base: 'main', sha: '48bc934'),
    PullRequest(43, strings.search,
        branch: 'feature/search', base: 'main', sha: 'a1289cf', draft: true)
  ];
  late Future<List<PullRequest>> data = load();

  Future<List<PullRequest>> load() {
    final worker = widget.worker;
    final pulls = worker == null
        ? Future.value([...demo])
        : worker.openPulls(binding.repo);
    // A quick failure can come before the next frame listens for it.
    return pulls..ignore();
  }

  Future<void> edit() async {
    final value = await showDialog<RepoBinding>(
        context: context,
        builder: (c) => _SourceBindDialog(
            worker: widget.worker, project: widget.project, binding: binding));
    if (mounted && value != null) widget.onBind(value);
  }

  Future<void> merge(PullRequest pull) async {
    final strings = this.strings, worker = widget.worker, repo = binding.repo;
    final agreed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                scrollable: true,
                title: Text(pull.title),
                content: Text(strings.confirmMergePull(repo, '${pull.number}',
                    pull.sha.substring(0, math.min(8, pull.sha.length)))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(strings.cancel)),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(strings.merge))
                ]));
    if (!mounted || agreed != true) return;
    setState(() {
      busy = true;
      error = null;
    });
    String? problem;
    try {
      final merged = worker == null
          ? demo.remove(pull)
          : await worker.mergePull(repo, pull.number, pull.sha);
      if (!merged) problem = strings.pullUnconfirmed;
    } catch (e) {
      problem = reason(e) ?? strings.requestFailed;
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      error = problem;
      data = load();
    });
  }

  /// Why the server refused, in the language of the app.
  String? reason(Object? error) =>
      error is WorkerError && error.reason.isNotEmpty ? error.reason : null;

  Widget row(PullRequest pull, bool waiting) => Card(
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        ListTile(
            title: Text('#${pull.number} ${pull.title}'),
            subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      StatusPill(pull.draft ? strings.draft : strings.pullOpen,
                          tone: pull.draft
                              ? StatusTone.neutral
                              : StatusTone.success),
                      Text('${pull.branch} → ${pull.base}'),
                    ])),
            onTap: widget.worker == null
                ? null
                : () => widget.onOpen(Uri.https(
                    'github.com', '/${binding.repo}/pull/${pull.number}'))),
        Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: FilledButton(
                onPressed: waiting || !pull.ready ? null : () => merge(pull),
                child: Text(strings.merge)))
      ]));

  @override
  Widget build(BuildContext context) {
    final problem = error;
    return ListView(padding: const EdgeInsets.all(16), children: [
      ListTile(
          title: Text(binding.valid ? binding.repo : strings.connectRepo),
          subtitle: binding.valid ? Text(binding.defaultBranch) : null,
          trailing: const Icon(Icons.edit_outlined),
          onTap: busy ? null : edit),
      if (binding.valid && binding.provider != VcsProvider.github)
        Text(strings.pullsGithubOnly)
      else if (binding.valid) ...[
        Row(children: [
          Expanded(
              child: Text(strings.pullRequests,
                  style: Theme.of(context).textTheme.titleMedium)),
          IconButton(
              tooltip: strings.refresh,
              icon: const Icon(Icons.refresh),
              onPressed: busy
                  ? null
                  : () => setState(() {
                        error = null;
                        data = load();
                      }))
        ]),
        if (problem != null)
          Semantics(
              liveRegion: true,
              child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(problem,
                      style: TextStyle(
                          color: BlastoTokens.of(context)
                              .status(StatusTone.danger)
                              .text)))),
        FutureBuilder<List<PullRequest>>(
            future: data,
            builder: (_, snapshot) {
              final waiting =
                  busy || snapshot.connectionState != ConnectionState.done;
              if (waiting && !snapshot.hasData) {
                return const Later(LinearProgressIndicator());
              }
              if (snapshot.hasError) {
                final failure = snapshot.error;
                return Text(failure is WorkerError && failure.status == 403
                    ? strings.pullsNoAccess
                    : reason(failure) ?? strings.loadError);
              }
              final pulls = snapshot.requireData;
              if (pulls.isEmpty) return Text(strings.noPulls);
              // The last list stays while the next one is on its way.
              return Column(children: [
                if (waiting) const Later(LinearProgressIndicator()),
                for (final pull in pulls) row(pull, waiting)
              ]);
            })
      ]
    ]);
  }
}

class _SourceBindDialog extends StatefulWidget {
  const _SourceBindDialog(
      {required this.worker, required this.project, required this.binding});
  final Worker? worker;
  final String? project;
  final RepoBinding binding;

  @override
  State<_SourceBindDialog> createState() => _SourceBindDialogState();
}

class _SourceBindDialogState extends State<_SourceBindDialog> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  late var repo = widget.binding.repo;
  late var branch = widget.binding.defaultBranch;
  late final branchField = TextEditingController(text: branch);
  final form = GlobalKey<FormState>();

  @override
  void dispose() {
    branchField.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
      scrollable: true,
      title: Text(strings.connectRepo),
      content: Form(
          key: form,
          child: Column(children: [
            RepoPicker(
                worker: widget.worker,
                project: widget.project,
                initialValue: repo,
                labelText: strings.repository,
                hintText: strings.ownerRepo,
                onChanged: (s) => repo = s.trim(),
                onRepo: (item) {
                  repo = item.fullName;
                  if (item.defaultBranch.isNotEmpty) {
                    setState(() {
                      branch = item.defaultBranch;
                      branchField.text = branch;
                    });
                  }
                },
                validator: (_) =>
                    RepoBinding.named(repo) ? null : strings.enterRepo),
            const SizedBox(height: 12),
            TextFormField(
                controller: branchField,
                decoration: InputDecoration(labelText: strings.defaultBranch),
                onChanged: (s) => branch = s.trim(),
                validator: (_) => branch.isEmpty ? strings.enterBranch : null)
          ])),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings.cancel)),
        FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(
                    context,
                    RepoBinding(VcsProvider.github, repo,
                        defaultBranch: branch,
                        others: [
                          for (final other in widget.binding.others)
                            if (other != repo) other
                        ]));
              }
            },
            child: Text(strings.save))
      ]);
}

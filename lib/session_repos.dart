import 'package:flutter/material.dart';

import 'coding.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'repo_picker.dart';
import 'server.dart';
import 'theme.dart';

/// Chooses the repositories of a new session, main one first, and adds
/// repositories to the project.
class SessionRepos extends StatefulWidget {
  const SessionRepos(
      {super.key,
      required this.worker,
      required this.project,
      required this.binding,
      required this.onAdded,
      required this.onActivity});
  final Worker worker;
  final ProjectRepos project;
  final RepoBinding? binding;
  final ValueChanged<ProjectRepos> onAdded;

  /// Opens the pipelines and pull requests of the main repository.
  final VoidCallback onActivity;

  @override
  State<SessionRepos> createState() => _SessionReposState();
}

class _SessionReposState extends State<SessionRepos> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  late var project = widget.project;
  late var picked = [...?widget.binding?.repos];
  final search = TextEditingController();
  List<GithubRepo> github = const [];
  bool loading = true, failed = false;
  String busy = '', note = '', error = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> load() async {
    final listed =
        await widget.worker.githubRepos(project: Worker.codingProject);
    if (!mounted) return;
    setState(() {
      loading = false;
      failed = listed == null;
      github = [...github, ...?listed];
    });
  }

  Future<void> add(String name) async {
    if (busy.isNotEmpty) return;
    setState(() {
      busy = name;
      note = error = '';
    });
    try {
      final next = await widget.worker.addProjectRepo(name);
      widget.onAdded(next);
      if (!mounted) return;
      setState(() {
        project = next;
        // The first repository of a project ends the free choice.
        picked = picked.where(next.has).toList();
        if (!picked.contains(name) && picked.length < maxSessionRepos) {
          picked.add(name);
        }
        note = strings.sessionReposAdded(name);
      });
    } catch (_) {
      if (mounted) setState(() => error = strings.sessionReposAddFailed);
    }
    if (mounted) setState(() => busy = '');
  }

  void done() {
    final saved = widget.binding, main = picked.firstOrNull;
    final listed = github.where((repo) => repo.fullName == main).firstOrNull;
    final branch = main == saved?.repo
        ? saved?.defaultBranch
        : listed?.defaultBranch;
    Navigator.pop(
        context,
        main == null
            ? const <RepoBinding>[]
            : [
                RepoBinding(VcsProvider.github, main,
                    defaultBranch:
                        branch == null || branch.isEmpty ? 'main' : branch,
                    others: picked.skip(1).toList())
              ]);
  }

  Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Semantics(
          header: true,
          child: Text(text, style: Theme.of(context).textTheme.titleSmall)));

  Widget? detail(String name, {bool main = false}) {
    final repo = github.where((item) => item.fullName == name).firstOrNull;
    final parts = [
      if (main) strings.sessionReposMain,
      if (repo != null) repo.private ? strings.repoPrivate : strings.repoPublic
    ];
    return parts.isEmpty ? null : Text(parts.join(' · '));
  }

  Widget addButton(String name) => busy == name
      ? const SizedBox.square(
          dimension: minTouchTarget,
          child: Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator(strokeWidth: 2)))
      : IconButton(
          tooltip: strings.sessionReposAdd(name),
          onPressed: busy.isEmpty ? () => add(name) : null,
          icon: const Icon(Icons.add));

  Widget choice(String name, {bool addable = false}) {
    final index = picked.indexOf(name);
    final main = index == 0 && picked.length > 1;
    return Row(children: [
      Expanded(
          child: CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: index >= 0,
              title: Text(name),
              subtitle: detail(name, main: main),
              onChanged: index < 0 && picked.length >= maxSessionRepos
                  ? null
                  : (on) => setState(
                      () => on! ? picked.add(name) : picked.remove(name)))),
      if (main)
        const SizedBox.square(
            dimension: minTouchTarget, child: ExcludeSemantics(child: Icon(Icons.star))),
      if (index > 0)
        IconButton(
            tooltip: strings.sessionReposMakeMain(name),
            onPressed: () => setState(() => picked = [
                  name,
                  for (final other in picked)
                    if (other != name) other
                ]),
            icon: const Icon(Icons.star_border)),
      if (addable) addButton(name),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    final typed = search.text.trim(), needle = typed.toLowerCase();
    final limited = project.names.isNotEmpty;
    bool found(String name) => name.toLowerCase().contains(needle);
    final others = <String>[
      for (final repo in github)
        if (!project.has(repo.fullName)) repo.fullName
    ];
    // A picked or typed repository that GitHub did not list stays usable.
    for (final name in [
      if (!limited) ...picked,
      if (RepoBinding.named(typed)) typed
    ]) {
      if (![...project.names, ...others]
          .any((item) => item.toLowerCase() == name.toLowerCase())) {
        others.insert(0, name);
      }
    }
    final own = project.names.where(found).toList();
    final rest = others.toSet().where(found).toList();
    return Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 12 + inset),
        child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: (media.size.height - inset) * .85),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                  child: ListView(shrinkWrap: true, children: [
                Text(strings.sessionReposTitle,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(strings.sessionReposHelp),
                const SizedBox(height: 12),
                TextField(
                    controller: search,
                    autocorrect: false,
                    decoration: InputDecoration(
                        labelText: strings.sessionReposSearch,
                        prefixIcon: const Icon(Icons.search)),
                    onChanged: (_) => setState(() {})),
                if (note.isNotEmpty || error.isNotEmpty)
                  Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Semantics(
                          liveRegion: true,
                          child: Text(error.isEmpty ? note : error,
                              style: error.isEmpty
                                  ? null
                                  : TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .error)))),
                if (limited) ...[
                  heading(strings.sessionReposInProject),
                  for (final name in own) choice(name),
                  if (own.isEmpty) Text(strings.repoNoMatches),
                ],
                heading(limited
                    ? strings.sessionReposAddTo
                    : strings.sessionReposYours),
                if (!limited) Text(strings.sessionReposOpen),
                for (final name in rest)
                  if (limited)
                    ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(name),
                        subtitle: detail(name),
                        trailing: addButton(name))
                  else
                    choice(name, addable: true),
                if (loading)
                  const LinearProgressIndicator()
                else if (failed) ...[
                  Text(strings.sessionReposLoadFailed),
                  Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                          onPressed: () {
                            setState(() => loading = true);
                            load();
                          },
                          child: Text(strings.retry)))
                ] else if (rest.isEmpty)
                  Text(strings.repoNoMatches),
                const SizedBox(height: 12),
                CreateRepo(
                    worker: widget.worker,
                    onCreated: (repo) {
                      search.clear();
                      setState(() => github = [repo, ...github]);
                      add(repo.fullName);
                    }),
                TextButton(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onActivity();
                    },
                    child: Text(strings.sessionReposActivity)),
              ])),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(strings.cancel))),
                const SizedBox(width: 8),
                Expanded(
                    child: FilledButton(
                        onPressed:
                            busy.isNotEmpty || limited && picked.isEmpty
                                ? null
                                : done,
                        child: Text(strings.done)))
              ])
            ])));
  }
}

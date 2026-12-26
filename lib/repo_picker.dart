import 'package:flutter/material.dart';

import 'domain.dart';
import 'github_connect.dart';
import 'l10n/app_localizations.dart';
import 'server.dart';
import 'theme.dart';

class RepoPicker extends FormField<String> {
  RepoPicker(
      {super.key,
      required Worker? worker,
      String? project,
      super.initialValue = '',
      String? labelText,
      String? hintText,
      super.validator,
      ValueChanged<String>? onChanged,
      ValueChanged<GithubRepo>? onRepo,
      bool github = true,
      bool connects = true})
      : super(
            builder: (state) => _RepoPickerBody(
                state: state,
                worker: worker,
                project: project,
                labelText: labelText,
                hintText: hintText,
                onChanged: onChanged,
                onRepo: onRepo,
                github: github,
                connects: connects));
}

class _RepoPickerBody extends StatefulWidget {
  const _RepoPickerBody(
      {required this.state,
      required this.worker,
      required this.project,
      required this.labelText,
      required this.hintText,
      required this.onChanged,
      required this.onRepo,
      required this.github,
      required this.connects});
  final FormFieldState<String> state;
  final Worker? worker;
  final String? project, labelText, hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<GithubRepo>? onRepo;
  final bool github;

  /// Offers to connect GitHub where its repositories cannot be listed.
  final bool connects;

  @override
  State<_RepoPickerBody> createState() => _RepoPickerBodyState();
}

class _RepoPickerBodyState extends State<_RepoPickerBody> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  List<GithubRepo>? repos;
  bool loading = false, manual = false;
  late final text = TextEditingController(text: widget.state.value ?? '');

  String get value => widget.state.value ?? '';

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(covariant _RepoPickerBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.worker != widget.worker ||
        oldWidget.project != widget.project ||
        oldWidget.github != widget.github) {
      load();
    }
    if (text.text != value) text.text = value;
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> load() async {
    final worker = widget.worker;
    if (worker == null || !widget.github) {
      setState(() {
        repos = null;
        loading = false;
        manual = true;
      });
      return;
    }
    setState(() => loading = true);
    final listed = await worker.githubRepos(project: widget.project);
    if (!mounted) return;
    setState(() {
      repos = listed;
      loading = false;
      manual = listed == null;
    });
  }

  Future<void> connect(Worker worker) async {
    if (await connectGithub(context, worker) != null && mounted) await load();
  }

  void select(String repo, [GithubRepo? item]) {
    widget.state.didChange(repo);
    widget.onChanged?.call(repo);
    if (item != null) widget.onRepo?.call(item);
    if (text.text != repo) text.text = repo;
  }

  Future<void> open() async {
    final listed = repos;
    if (listed == null) return;
    final chosen = await showModalBottomSheet<GithubRepo>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 480),
        builder: (_) => RepoPickerSheet(
            worker: widget.worker!, repos: listed, selected: value));
    if (!mounted || chosen == null) return;
    select(chosen.fullName, chosen);
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.labelText ?? strings.repository;
    final hint = widget.hintText ?? strings.ownerRepo;
    if (loading) {
      return InputDecorator(
          decoration: InputDecoration(labelText: label, errorText: widget.state.errorText),
          child: const LinearProgressIndicator());
    }
    if (manual || repos == null) {
      final worker = widget.worker;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextFormField(
            controller: text,
            decoration: InputDecoration(
                labelText: label,
                hintText: hint,
                errorText: widget.state.errorText),
            onChanged: (next) => select(next.trim())),
        if (repos == null &&
            worker != null &&
            widget.github &&
            widget.connects)
          Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                  onPressed: () => connect(worker),
                  child: Text(strings.startConnect(VcsProvider.github.label))))
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      InkWell(
          onTap: open,
          child: InputDecorator(
              decoration: InputDecoration(
                  labelText: label,
                  hintText: hint,
                  errorText: widget.state.errorText,
                  suffixIcon: const Icon(Icons.arrow_drop_down)),
              child: Text(value.isEmpty ? hint : value,
                  style: value.isEmpty
                      ? TextStyle(color: Theme.of(context).hintColor)
                      : null))),
      Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
              onPressed: () => setState(() => manual = true),
              child: Text(strings.repoManual)))
    ]);
  }
}

class RepoPickerSheet extends StatefulWidget {
  const RepoPickerSheet(
      {super.key,
      required this.worker,
      required this.repos,
      this.selected = ''});
  final Worker worker;
  final List<GithubRepo> repos;
  final String selected;

  @override
  State<RepoPickerSheet> createState() => _RepoPickerSheetState();
}

class _RepoPickerSheetState extends State<RepoPickerSheet> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  late List<GithubRepo> repos = widget.repos;
  String query = '', name = '', org = '';
  bool creating = false, private = true, busy = false;
  Object? error;

  List<GithubRepo> get visible {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return repos;
    return repos
        .where((repo) => repo.fullName.toLowerCase().contains(needle))
        .toList();
  }

  Future<void> create() async {
    if (busy) return;
    final repoName = name.trim();
    if (repoName.isEmpty) {
      setState(() => error = strings.enterRepoName);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final created = await widget.worker
          .createGithubRepo(name: repoName, org: org, private: private);
      if (!mounted) return;
      Navigator.pop(context, created);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = strings.repoCreateError;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    final maxHeight = (media.size.height - inset) * 0.9;
    return Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + inset),
        child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
                child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(strings.repository,
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                      labelText: strings.searchRepos,
                      prefixIcon: const Icon(Icons.search)),
                  onChanged: (value) => setState(() => query = value)),
              const SizedBox(height: 8),
              ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.4),
                  child: visible.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Text(strings.repoNoMatches))
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: visible.length,
                          itemBuilder: (_, index) {
                            final repo = visible[index];
                            return ListTile(
                                selected: repo.fullName == widget.selected,
                                title: Text(repo.fullName),
                                trailing: StatusPill(
                                    repo.private
                                        ? strings.repoPrivate
                                        : strings.repoPublic,
                                    value: repo.private ? 'paused' : 'active'),
                                onTap: () => Navigator.pop(context, repo));
                          })),
              const SizedBox(height: 8),
              if (!creating)
                OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                              creating = true;
                              error = null;
                            }),
                    icon: const Icon(Icons.add),
                    label: Text(strings.createRepo))
              else ...[
                TextField(
                    decoration: InputDecoration(labelText: strings.repoName),
                    onChanged: (value) => name = value),
                const SizedBox(height: 8),
                TextField(
                    decoration:
                        InputDecoration(labelText: strings.repoOrgOptional),
                    onChanged: (value) => org = value),
                SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(strings.repoPrivate),
                    value: private,
                    onChanged: busy
                        ? null
                        : (value) => setState(() => private = value)),
                if (error != null) Text('$error'),
                if (busy) const LinearProgressIndicator(),
                FilledButton(
                    onPressed: busy ? null : create,
                    child: Text(strings.createRepo))
              ],
              if (!creating && error != null) Text('$error')
            ]))));
  }
}

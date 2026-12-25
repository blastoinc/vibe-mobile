import 'package:flutter/material.dart';

import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'server.dart';
import 'theme.dart';

const repoPickerFieldKey = Key('repo-picker-field');
const repoPickerSearchKey = Key('repo-picker-search');
const repoPickerManualKey = Key('repo-picker-manual');
const repoPickerCreateKey = Key('repo-picker-create');
const repoPickerCreateNameKey = Key('repo-picker-create-name');
const repoPickerCreateOrgKey = Key('repo-picker-create-org');
const repoPickerCreateSubmitKey = Key('repo-picker-create-submit');
const repoPickerClearKey = Key('repo-picker-clear');

class RepoPicker extends FormField<String> {
  RepoPicker({
    super.key,
    this.worker,
    this.project,
    this.github = true,
    this.allowEmpty = false,
    String value = '',
    this.onChanged,
    this.onRepo,
    super.validator,
    this.labelText,
    this.hintText,
    super.enabled,
  }) : super(
            initialValue: value,
            builder: (state) {
              final picker = state.widget as RepoPicker;
              return _RepoPickerBody(
                  state: state,
                  worker: picker.worker,
                  project: picker.project,
                  github: picker.github,
                  allowEmpty: picker.allowEmpty,
                  onChanged: picker.onChanged,
                  onRepo: picker.onRepo,
                  labelText: picker.labelText,
                  hintText: picker.hintText,
                  enabled: picker.enabled);
            });

  final Worker? worker;
  final String? project;
  final bool github, allowEmpty;
  final ValueChanged<String>? onChanged;
  final ValueChanged<GitHubRepo>? onRepo;
  final String? labelText, hintText;
}

class _RepoPickerBody extends StatelessWidget {
  const _RepoPickerBody(
      {required this.state,
      required this.worker,
      required this.project,
      required this.github,
      required this.allowEmpty,
      required this.onChanged,
      required this.onRepo,
      required this.labelText,
      required this.hintText,
      required this.enabled});
  final FormFieldState<String> state;
  final Worker? worker;
  final String? project;
  final bool github, allowEmpty, enabled;
  final ValueChanged<String>? onChanged;
  final ValueChanged<GitHubRepo>? onRepo;
  final String? labelText, hintText;

  void _apply(String value, [GitHubRepo? repo]) {
    state.didChange(value);
    onChanged?.call(value);
    if (repo != null) onRepo?.call(repo);
  }

  Future<void> _open(BuildContext context) async {
    final picked = await showRepoPicker(
        context: context,
        worker: worker,
        project: project,
        github: github,
        allowEmpty: allowEmpty,
        value: state.value ?? '');
    if (picked == null) return;
    _apply(picked.fullName, picked);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final current = state.value ?? '';
    if (worker == null || !github) {
      return TextFormField(
          key: repoPickerManualKey,
          initialValue: current,
          enabled: enabled,
          decoration: InputDecoration(
              labelText: labelText ?? strings.repository,
              hintText: hintText ?? strings.ownerRepo,
              errorText: state.errorText),
          onChanged: (value) => _apply(value.trim()));
    }
    return InkWell(
        key: repoPickerFieldKey,
        onTap: enabled ? () => _open(context) : null,
        child: InputDecorator(
            decoration: InputDecoration(
                labelText: labelText ?? strings.repository,
                hintText: hintText ?? strings.ownerRepo,
                errorText: state.errorText,
                suffixIcon: const Icon(Icons.arrow_drop_down)),
            child: Text(
                current.isEmpty ? (hintText ?? strings.ownerRepo) : current)));
  }
}

Future<GitHubRepo?> showRepoPicker(
    {required BuildContext context,
    Worker? worker,
    String? project,
    bool github = true,
    bool allowEmpty = false,
    String value = ''}) {
  return showModalBottomSheet<GitHubRepo>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).cardColor,
      barrierColor: BlastoTokens.of(context).barrier,
      constraints: const BoxConstraints(maxWidth: 480),
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(sheetRadius))),
      builder: (_) => RepoPickerSheet(
          worker: worker,
          project: project,
          github: github,
          allowEmpty: allowEmpty,
          value: value));
}

class RepoPickerSheet extends StatefulWidget {
  const RepoPickerSheet(
      {super.key,
      this.worker,
      this.project,
      this.github = true,
      this.allowEmpty = false,
      this.value = ''});
  final Worker? worker;
  final String? project;
  final bool github, allowEmpty;
  final String value;

  @override
  State<RepoPickerSheet> createState() => _RepoPickerSheetState();
}

class _RepoPickerSheetState extends State<RepoPickerSheet> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  final search = TextEditingController();
  final manual = TextEditingController();
  final createName = TextEditingController();
  final createOrg = TextEditingController();
  List<GitHubRepo> repos = [];
  bool loading = false, creating = false, composing = false, private = true;
  bool connected = false;
  Object? error, createError;
  String? nameError, manualError;

  bool get listed =>
      connected && widget.github && widget.worker != null && error == null;

  @override
  void initState() {
    super.initState();
    manual.text = widget.value;
    search.addListener(() => setState(() {}));
    if (widget.worker != null && widget.github) load();
  }

  @override
  void dispose() {
    search.dispose();
    manual.dispose();
    createName.dispose();
    createOrg.dispose();
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      repos = await widget.worker!.githubRepos(project: widget.project);
      connected = true;
    } catch (e) {
      error = e;
      connected = false;
      repos = [];
    }
    if (mounted) setState(() => loading = false);
  }

  List<GitHubRepo> get visible {
    final query = search.text.trim().toLowerCase();
    if (query.isEmpty) return repos;
    return [
      for (final repo in repos)
        if (repo.fullName.toLowerCase().contains(query) ||
            repo.name.toLowerCase().contains(query) ||
            repo.owner.toLowerCase().contains(query))
          repo
    ];
  }

  void choose(GitHubRepo repo) => Navigator.pop(context, repo);

  void useManual() {
    final value = manual.text.trim();
    if (value.isEmpty && widget.allowEmpty) {
      choose(const GitHubRepo(''));
      return;
    }
    if (!validRepoPath(value)) {
      setState(() => manualError = strings.enterRepo);
      return;
    }
    choose(GitHubRepo.read(value));
  }

  void clear() => choose(const GitHubRepo(''));

  Future<void> create() async {
    final name = createName.text.trim();
    if (name.isEmpty) {
      setState(() => nameError = strings.enterRepoName);
      return;
    }
    setState(() {
      creating = true;
      createError = null;
      nameError = null;
    });
    try {
      final created = await widget.worker!.createGithubRepo(
          name: name,
          org: createOrg.text.trim(),
          private: private,
          autoInit: true);
      if (mounted) choose(created);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        creating = false;
        createError = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + inset),
        child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.75,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(strings.repository,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  if (listed)
                    TextField(
                        key: repoPickerSearchKey,
                        controller: search,
                        decoration: InputDecoration(
                            labelText: strings.repoSearch,
                            prefixIcon: const Icon(Icons.search))),
                  if (loading) const LinearProgressIndicator(),
                  Expanded(
                      child: ListView(
                          padding: const EdgeInsets.only(top: 8),
                          children: [
                        if (!listed && !loading)
                          Text(widget.worker == null || !widget.github
                              ? strings.repoManual
                              : strings.repoDisconnected),
                        if (listed && visible.isEmpty && !loading)
                          Text(strings.repoNoMatches),
                        if (listed)
                          for (final repo in visible)
                            ListTile(
                                title: Text(repo.fullName),
                                trailing: StatusPill(
                                    repo.private
                                        ? strings.repoPrivate
                                        : strings.repoPublic,
                                    value: repo.private ? 'paused' : 'active'),
                                onTap: () => choose(repo)),
                        if (listed) ...[
                          const Divider(),
                          TextButton(
                              key: repoPickerCreateKey,
                              onPressed: creating
                                  ? null
                                  : () =>
                                      setState(() => composing = !composing),
                              child: Text(strings.createNewRepo)),
                          if (composing) ...[
                            TextField(
                                key: repoPickerCreateNameKey,
                                controller: createName,
                                decoration: InputDecoration(
                                    labelText: strings.repoName,
                                    errorText: nameError)),
                            const SizedBox(height: 8),
                            TextField(
                                key: repoPickerCreateOrgKey,
                                controller: createOrg,
                                decoration: InputDecoration(
                                    labelText: strings.repoOrg)),
                            SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(strings.repoPrivateSwitch),
                                value: private,
                                onChanged: creating
                                    ? null
                                    : (value) =>
                                        setState(() => private = value)),
                            if (createError != null)
                              Text(strings.repoCreateError),
                            FilledButton(
                                key: repoPickerCreateSubmitKey,
                                onPressed: creating ? null : create,
                                child: Text(strings.create)),
                          ],
                        ],
                        const SizedBox(height: 8),
                        TextField(
                            key: repoPickerManualKey,
                            controller: manual,
                            decoration: InputDecoration(
                                labelText: strings.ownerRepo,
                                errorText: manualError)),
                        const SizedBox(height: 8),
                        OutlinedButton(
                            onPressed: useManual,
                            child: Text(strings.repoUseManual)),
                        if (widget.allowEmpty)
                          TextButton(
                              key: repoPickerClearKey,
                              onPressed: clear,
                              child: Text(strings.repoClear)),
                        if (error != null && widget.worker != null)
                          TextButton(
                              onPressed: load, child: Text(strings.retry)),
                      ])),
                ])));
  }
}

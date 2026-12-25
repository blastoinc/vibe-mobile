import 'package:flutter/material.dart';
import 'domain.dart';
import 'core/i18n/date_time_format.dart';
import 'l10n/app_localizations.dart';
import 'repo_picker.dart';
import 'server.dart';
import 'theme.dart';
import 'vcs.dart';

class SourceView extends StatefulWidget {
  const SourceView(
      {super.key,
      required this.worker,
      required this.binding,
      required this.onBind,
      this.project});
  final Worker? worker;
  final RepoBinding? binding;
  final ValueChanged<RepoBinding> onBind;
  final String? project;
  @override
  State<SourceView> createState() => _SourceViewState();
}

class _SourceViewState extends State<SourceView> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  late final binding = widget.binding ??
      RepoBinding(
          VcsProvider.github, widget.worker == null ? 'blastoinc/vibe' : '');
  late final api = VcsClient(widget.worker, binding, localization: strings);
  late var provider = binding.provider;
  bool pulls = false, busy = false;
  late Future<List<Object>> data = load();

  Future<List<Object>> load() => pulls ? api.pullRequests() : api.pipelines();

  Future<void> edit() async {
    final value = await showDialog<RepoBinding>(
        context: context,
        builder: (c) => _ConnectRepoDialog(
            worker: widget.worker,
            project: widget.project,
            provider: provider,
            repo: binding.repo,
            branch: binding.defaultBranch));
    if (mounted && value != null) widget.onBind(value);
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.repoError)));
      }
    }
    if (mounted) {
      setState(() {
        busy = false;
        data = load();
      });
    }
  }

  Future<void> confirm(PullRequest p) async {
    var method = MergeMethod.merge;
    final result = await showDialog<MergeMethod>(
        context: context,
        builder: (c) => AlertDialog(
                scrollable: true,
                title: Text(strings.mergePrompt(p.number)),
                content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(provider.label),
                      Text(binding.repo),
                      Text(p.title),
                      Text('${p.branch} → ${p.base ?? binding.defaultBranch}'),
                      Text(checks(p)),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<MergeMethod>(
                          decoration:
                              InputDecoration(labelText: strings.mergeMethod),
                          initialValue: method,
                          items: [
                            for (final m in MergeMethod.values)
                              DropdownMenuItem(
                                  value: m,
                                  child: Text([
                                    strings.mergeOption,
                                    strings.squash,
                                    strings.rebase
                                  ][m.index]))
                          ],
                          onChanged: (m) => method = m!)
                    ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(strings.cancel)),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, method),
                      child: Text(strings.confirmMerge))
                ]));
    if (mounted && result != null) await run(() => api.merge(p, result));
  }

  Future<void> review(PullRequest p) async {
    var body = '';
    var action = ReviewAction.comment;
    final form = GlobalKey<FormState>();
    final send = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                scrollable: true,
                title: Text(strings.reviewTitle(p.number)),
                content: Form(
                    key: form,
                    child: Column(children: [
                      DropdownButtonFormField<ReviewAction>(
                          initialValue: action,
                          isExpanded: true,
                          items: [
                            for (final a in ReviewAction.values)
                              DropdownMenuItem(
                                  value: a, child: Text(a.localized(strings)))
                          ],
                          onChanged: (a) => action = a!),
                      const SizedBox(height: 12),
                      TextFormField(
                          maxLines: 3,
                          decoration:
                              InputDecoration(labelText: strings.reviewComment),
                          onChanged: (s) => body = s.trim(),
                          validator: (_) =>
                              body.isEmpty && action != ReviewAction.approve
                                  ? strings.enterComment
                                  : null)
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(strings.cancel)),
                  FilledButton(
                      onPressed: () {
                        if (form.currentState!.validate()) {
                          Navigator.pop(c, true);
                        }
                      },
                      child: Text(strings.submit))
                ]));
    if (mounted && send == true) {
      await run(() => api.review(p.number, action, body));
    }
  }

  String status(String value) => switch (value) {
        'open' => strings.open,
        'closed' => strings.closed,
        'merged' => strings.merged,
        'draft' => strings.draft,
        'passed' => strings.passed,
        'running' => strings.running,
        'queued' => strings.queued,
        'unknown' => strings.unknown,
        'pending' => strings.pending,
        'failed' => strings.failed,
        'success' => strings.success,
        'cancelled' || 'canceled' => strings.cancelled,
        _ => value
      };

  String checks(PullRequest p) => [
        strings.checks(status(p.checks)),
        if (p.summary.isNotEmpty) p.summary
      ].join(' · ');

  Widget pipeline(Pipeline p) => Card(
      child: ListTile(
          title: Text(p.name),
          subtitle:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text([
              p.branch,
              p.commit,
              if (p.duration.isNotEmpty)
                formatPipelineDuration(p.duration, strings)
            ].join(' · ')),
            Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  StatusPill(status(p.status), value: p.status),
                  TextButton.icon(
                      onPressed: busy ? null : () => run(() => api.rerun(p.id)),
                      icon: const Icon(Icons.replay),
                      label: Text(strings.rerun))
                ])
          ])));

  Widget pull(PullRequest p) => Card(
          child: Column(children: [
        ListTile(
            title: Text('#${p.number} ${p.title}'),
            subtitle:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    StatusPill(status(p.status), value: p.status),
                    Text('${p.branch} → ${p.base ?? binding.defaultBranch}'),
                  ]),
              Text(
                  '${checks(p)}${p.conflicts ? " · ${strings.conflicts}" : !p.mergeable && p.status == "open" ? " · ${strings.blocked}" : ""}'),
            ])),
        ExpansionTile(
            key: PageStorageKey((binding, p.number)),
            title: Text(strings.comments(p.comments.length)),
            children: [
              for (final comment in p.comments) ListTile(title: Text(comment))
            ]),
        Wrap(spacing: 8, children: [
          TextButton(
              onPressed: busy || p.status == 'merged' ? null : () => review(p),
              child: Text(strings.review)),
          FilledButton(
              onPressed: busy || !p.ready ? null : () => confirm(p),
              child: Text(strings.merge))
        ]),
        const SizedBox(height: 8)
      ]));

  @override
  Widget build(BuildContext context) =>
      ListView(padding: const EdgeInsets.all(16), children: [
        DropdownButton<VcsProvider>(
            isExpanded: true,
            value: provider,
            items: [
              for (final v in VcsProvider.values)
                DropdownMenuItem(value: v, child: Text(v.label))
            ],
            onChanged: busy
                ? null
                : (v) {
                    if (v == null || v == provider) return;
                    if (binding.valid) {
                      widget.onBind(RepoBinding(v, binding.repo,
                          defaultBranch: binding.defaultBranch));
                    } else {
                      setState(() => provider = v);
                    }
                  }),
        ListTile(
            title: Text(binding.valid ? binding.repo : strings.connectRepo),
            subtitle: binding.valid ? Text(binding.defaultBranch) : null,
            trailing: const Icon(Icons.edit_outlined),
            onTap: busy ? null : edit),
        if (binding.valid) ...[
          Wrap(spacing: 8, children: [
            for (final showPulls in [false, true])
              ChoiceChip(
                  showCheckmark: false,
                  selected: pulls == showPulls,
                  label: Text(
                      showPulls ? strings.pullRequests : strings.pipelines),
                  onSelected: busy
                      ? null
                      : (_) => setState(() {
                            pulls = showPulls;
                            data = load();
                          })),
            IconButton(
                tooltip: strings.refresh,
                icon: const Icon(Icons.refresh),
                onPressed: busy ? null : () => setState(() => data = load()))
          ]),
          FutureBuilder<List<Object>>(
              future: data,
              builder: (_, snapshot) {
                if (busy || snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator();
                }
                if (snapshot.hasError) {
                  return Text(strings.loadError);
                }
                final items = snapshot.requireData;
                if (items.isEmpty) {
                  return Text(pulls ? strings.noPulls : strings.noPipelines);
                }
                return Column(children: [
                  for (final item in items)
                    item is Pipeline
                        ? pipeline(item)
                        : pull(item as PullRequest)
                ]);
              })
        ]
      ]);
}

class _ConnectRepoDialog extends StatefulWidget {
  const _ConnectRepoDialog(
      {required this.worker,
      required this.project,
      required this.provider,
      required this.repo,
      required this.branch});
  final Worker? worker;
  final String? project;
  final VcsProvider provider;
  final String repo, branch;

  @override
  State<_ConnectRepoDialog> createState() => _ConnectRepoDialogState();
}

class _ConnectRepoDialogState extends State<_ConnectRepoDialog> {
  final form = GlobalKey<FormState>();
  late var repo = widget.repo;
  late var branch = widget.branch;
  late final branchField = TextEditingController(text: widget.branch);

  @override
  void dispose() {
    branchField.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    return AlertDialog(
        scrollable: true,
        title: Text(widget.provider.label),
        content: Form(
            key: form,
            child: Column(children: [
              RepoPicker(
                  worker: widget.worker,
                  project: widget.project,
                  github: widget.provider == VcsProvider.github,
                  value: repo,
                  labelText: strings.repository,
                  hintText: strings.ownerRepo,
                  onChanged: (s) => repo = s.trim(),
                  onRepo: (created) {
                    repo = created.fullName;
                    if (!created.hasDefaultBranch) return;
                    setState(() {
                      branch = created.defaultBranch;
                      branchField.value = TextEditingValue(
                          text: branch,
                          selection:
                              TextSelection.collapsed(offset: branch.length));
                    });
                  },
                  validator: (_) => RepoBinding(widget.provider, repo).valid
                      ? null
                      : strings.enterRepo),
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
                      RepoBinding(widget.provider, repo,
                          defaultBranch: branch));
                }
              },
              child: Text(strings.save))
        ]);
  }
}

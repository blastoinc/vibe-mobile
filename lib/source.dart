import 'package:flutter/material.dart';
import 'domain.dart';
import 'server.dart';
import 'vcs.dart';

class SourceView extends StatefulWidget {
  const SourceView(
      {super.key,
      required this.worker,
      required this.binding,
      required this.onBind});
  final Worker? worker;
  final RepoBinding? binding;
  final ValueChanged<RepoBinding> onBind;
  @override
  State<SourceView> createState() => _SourceViewState();
}

class _SourceViewState extends State<SourceView> {
  late final binding = widget.binding ??
      RepoBinding(
          VcsProvider.github, widget.worker == null ? 'blastoinc/vibe' : '');
  late final api = VcsClient(widget.worker, binding);
  late var provider = binding.provider;
  bool pulls = false, busy = false;
  late Future<List<Object>> data = load();

  Future<List<Object>> load() => pulls ? api.pullRequests() : api.pipelines();

  Future<void> edit() async {
    var repo = binding.repo, branch = binding.defaultBranch;
    final form = GlobalKey<FormState>();
    final value = await showDialog<RepoBinding>(
        context: context,
        builder: (c) => AlertDialog(
                scrollable: true,
                title: Text(provider.label),
                content: Form(
                    key: form,
                    child: Column(children: [
                      TextFormField(
                          initialValue: repo,
                          decoration: const InputDecoration(
                              labelText: 'Repository', hintText: 'owner/repo'),
                          onChanged: (s) => repo = s.trim(),
                          validator: (_) => RepoBinding(provider, repo).valid
                              ? null
                              : 'Enter owner/repo'),
                      const SizedBox(height: 12),
                      TextFormField(
                          initialValue: branch,
                          decoration: const InputDecoration(
                              labelText: 'Default branch'),
                          onChanged: (s) => branch = s.trim(),
                          validator: (_) =>
                              branch.isEmpty ? 'Enter a branch' : null)
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () {
                        if (form.currentState!.validate()) {
                          Navigator.pop(
                              c,
                              RepoBinding(provider, repo,
                                  defaultBranch: branch));
                        }
                      },
                      child: const Text('Save'))
                ]));
    if (mounted && value != null) widget.onBind(value);
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Request failed. Check repository status before retrying.')));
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
                title: Text('Merge #${p.number}?'),
                content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(provider.label),
                      Text(binding.repo),
                      Text(p.title),
                      Text('${p.branch} → ${p.base ?? binding.defaultBranch}'),
                      Text(p.checkLabel),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<MergeMethod>(
                          decoration:
                              const InputDecoration(labelText: 'Merge method'),
                          initialValue: method,
                          items: [
                            for (final m in MergeMethod.values)
                              DropdownMenuItem(value: m, child: Text(m.name))
                          ],
                          onChanged: (m) => method = m!)
                    ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, method),
                      child: const Text('Confirm merge'))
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
                title: Text('Review #${p.number}'),
                content: Form(
                    key: form,
                    child: Column(children: [
                      DropdownButtonFormField<ReviewAction>(
                          initialValue: action,
                          isExpanded: true,
                          items: [
                            for (final a in ReviewAction.values)
                              DropdownMenuItem(value: a, child: Text(a.label))
                          ],
                          onChanged: (a) => action = a!),
                      const SizedBox(height: 12),
                      TextFormField(
                          maxLines: 3,
                          decoration: const InputDecoration(
                              labelText: 'Review comment'),
                          onChanged: (s) => body = s.trim(),
                          validator: (_) =>
                              body.isEmpty && action != ReviewAction.approve
                                  ? 'Enter a comment'
                                  : null)
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () {
                        if (form.currentState!.validate()) {
                          Navigator.pop(c, true);
                        }
                      },
                      child: const Text('Submit'))
                ]));
    if (mounted && send == true) {
      await run(() => api.review(p.number, action, body));
    }
  }

  Widget pipeline(Pipeline p) => Card(
      child: ListTile(
          title: Text(p.name),
          subtitle:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${p.branch} · ${p.commit} · ${p.duration}'),
            Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Chip(label: Text(p.status)),
                  TextButton.icon(
                      onPressed: busy ? null : () => run(() => api.rerun(p.id)),
                      icon: const Icon(Icons.replay),
                      label: const Text('Re-run'))
                ])
          ])));

  Widget pull(PullRequest p) => Card(
          child: Column(children: [
        ListTile(
            title: Text('#${p.number} ${p.title}'),
            subtitle: Text(
                '${p.status} · ${p.branch} → ${p.base ?? binding.defaultBranch}\n${p.checkLabel}'
                '${p.conflicts ? " · Conflicts" : !p.mergeable && p.status == "open" ? " · Merge blocked" : ""}')),
        ExpansionTile(
            key: PageStorageKey((binding, p.number)),
            title: Text('Comments (${p.comments.length})'),
            children: [
              for (final comment in p.comments) ListTile(title: Text(comment))
            ]),
        Wrap(spacing: 8, children: [
          TextButton(
              onPressed: busy || p.status == 'merged' ? null : () => review(p),
              child: const Text('Review')),
          FilledButton(
              onPressed: busy || !p.ready ? null : () => confirm(p),
              child: const Text('Merge'))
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
            title: Text(binding.valid ? binding.repo : 'Connect repository'),
            subtitle: binding.valid ? Text(binding.defaultBranch) : null,
            trailing: const Icon(Icons.edit_outlined),
            onTap: busy ? null : edit),
        if (binding.valid) ...[
          Wrap(spacing: 8, children: [
            for (final showPulls in [false, true])
              ChoiceChip(
                  showCheckmark: false,
                  selected: pulls == showPulls,
                  label:
                      Text(showPulls ? 'Pull requests' : 'Pipelines / Actions'),
                  onSelected: busy
                      ? null
                      : (_) => setState(() {
                            pulls = showPulls;
                            data = load();
                          })),
            IconButton(
                tooltip: 'Refresh',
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
                  return const Text(
                      'Could not load repository data. Refresh to retry.');
                }
                final items = snapshot.requireData;
                if (items.isEmpty) {
                  return Text(pulls ? 'No pull requests' : 'No pipelines');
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

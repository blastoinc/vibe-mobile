import 'package:flutter/material.dart';
import 'collaboration.dart';
import 'server.dart';

enum ProjectPanel {
  shared('Shared with me'),
  sharing('Project sharing'),
  activity('Activity');

  const ProjectPanel(this.title);
  final String title;
}

class ProjectPanelView extends StatefulWidget {
  const ProjectPanelView(this.worker, this.panel,
      {super.key, required this.projectId, required this.name, this.role});

  final Worker worker;
  final ProjectPanel panel;
  final String projectId, name;
  final ProjectRole? role;

  @override
  State<ProjectPanelView> createState() => _ProjectPanelViewState();
}

class _ProjectPanelViewState extends State<ProjectPanelView> {
  final input = TextEditingController();
  ProjectRole role = ProjectRole.viewer;
  bool busy = false, markedOnly = false;
  String? error;
  List<ProjectShare> shares = [];
  List<SharedProjectSummary> projects = [];
  List<VibeActivityEntry> entries = [];

  Worker get api => widget.worker;
  String get id => widget.projectId;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> refresh(
      {Future<void> Function()? change, bool clear = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (change != null) {
        await change();
        if (!mounted) return;
        if (clear) input.clear();
      }
      switch (widget.panel) {
        case ProjectPanel.shared:
          projects = await api.sharedProjects();
        case ProjectPanel.sharing:
          shares = await api.shares(id);
        case ProjectPanel.activity:
          entries = await api.activity(id, markedOnly: markedOnly);
      }
    } catch (_) {
      error = 'Request failed. Check your connection and project access.';
    }
    if (mounted) setState(() => busy = false);
  }

  void open(ProjectPanel panel, [SharedProjectSummary? project]) {
    Navigator.push(
        context,
        MaterialPageRoute<void>(
            builder: (_) => ProjectPanelView(api, panel,
                projectId: project?.id ?? id,
                name: project?.name ?? widget.name,
                role: project?.role ?? widget.role)));
  }

  List<Widget> shared() => [
        if (projects.isEmpty && !busy && error == null)
          const Text('No projects shared with you yet.'),
        for (final p in projects)
          Card(
              child: ListTile(
                  title: Text(p.name),
                  subtitle: Text('Owner · ${p.ownerUserId}'),
                  trailing: Chip(label: Text(p.role.name)),
                  onTap: p.id.isEmpty
                      ? null
                      : () => open(ProjectPanel.activity, p)))
      ];

  void submit() {
    final value = input.text.trim();
    if (value.isEmpty) return;
    if (widget.panel == ProjectPanel.activity) {
      refresh(change: () => api.postActivity(id, value), clear: true);
    } else {
      final email = value.contains('@');
      refresh(
          change: () => api.addShare(id,
              email: email ? value : null,
              userId: email ? null : value,
              role: role),
          clear: true);
    }
  }

  List<Widget> sharing() => [
        TextField(
            controller: input,
            enabled: !busy,
            decoration: const InputDecoration(labelText: 'Email or user ID')),
        Wrap(alignment: WrapAlignment.spaceBetween, children: [
          DropdownButton<ProjectRole>(
              value: role,
              items: [
                for (final r in ProjectRole.values)
                  DropdownMenuItem(value: r, child: Text(r.name))
              ],
              onChanged: busy ? null : (r) => setState(() => role = r!)),
          FilledButton(
              onPressed: busy ? null : submit,
              child: const Text('Add collaborator'))
        ]),
        const Divider(),
        if (shares.isEmpty && !busy && error == null)
          const Text('No collaborators yet.'),
        for (final s in shares)
          Card(
              child: ListTile(
                  title: Text(s.displayName ?? s.email ?? s.userId),
                  subtitle: Wrap(children: [
                    Chip(label: Text(s.role.name)),
                    if (s.displayName != null) Text(s.email ?? s.userId)
                  ]),
                  trailing: IconButton(
                      tooltip: 'Remove share',
                      onPressed: busy || s.userId.isEmpty
                          ? null
                          : () => refresh(
                              change: () => api.removeShare(id, s.userId)),
                      icon: const Icon(Icons.person_remove_outlined))))
      ];

  Future<void> toggle(VibeActivityEntry entry) async {
    String? label;
    if (!entry.marked) {
      var value = '';
      label = await showDialog<String>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const Text('Mark activity'),
                  content: TextField(
                      decoration:
                          const InputDecoration(labelText: 'Label (optional)'),
                      onChanged: (s) => value = s),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.pop(c, value),
                        child: const Text('Mark'))
                  ]));
      if (!mounted || label == null) return;
    }
    await refresh(
        change: () =>
            api.markActivity(id, entry.id, !entry.marked, label: label));
  }

  Widget entryCard(VibeActivityEntry entry, bool writable) {
    final author = entry.author;
    final bot = author.kind == AuthorKind.bot;
    return Card(
        child: ListTile(
            title: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Chip(
                      avatar: Icon(bot
                          ? Icons.smart_toy_outlined
                          : Icons.person_outline),
                      label: Text(bot ? 'Bot' : 'Human')),
                  Text(author.name.isEmpty
                      ? author.botId ?? author.id
                      : author.name)
                ]),
            subtitle:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text([
                entry.kind.name,
                if (entry.createdAt.isNotEmpty) entry.createdAt
              ].join(' · ')),
              Text(entry.message, style: Theme.of(context).textTheme.bodyLarge),
              if (entry.tags.isNotEmpty) Text(entry.tags.join(' · ')),
              if (entry.targetRef != null) Text(entry.targetRef!),
              if (entry.marked && entry.markLabel != null)
                Text(entry.markLabel!)
            ]),
            trailing: IconButton(
                tooltip: entry.marked ? 'Unmark' : 'Mark',
                onPressed: writable && !busy && entry.id.isNotEmpty
                    ? () => toggle(entry)
                    : null,
                icon: Icon(
                    entry.marked ? Icons.bookmark : Icons.bookmark_border))));
  }

  List<Widget> activity() {
    final writable = widget.role?.canContribute ?? true;
    final visible = entries.where((e) => e.visible(markedOnly: markedOnly));
    return [
      if (writable) ...[
        TextField(
            controller: input,
            enabled: !busy,
            maxLines: 3,
            minLines: 1,
            decoration: const InputDecoration(labelText: 'Activity update')),
        const SizedBox(height: 8)
      ],
      Wrap(alignment: WrapAlignment.spaceBetween, children: [
        FilterChip(
            label: const Text('Marked only'),
            selected: markedOnly,
            onSelected: busy
                ? null
                : (value) {
                    markedOnly = value;
                    entries = [];
                    refresh();
                  }),
        if (writable)
          FilledButton(
              onPressed: busy ? null : submit, child: const Text('Post update'))
      ]),
      if (visible.isEmpty && !busy && error == null)
        Text(markedOnly ? 'No marked activity.' : 'No activity yet.'),
      for (final entry in visible) entryCard(entry, writable)
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text(widget.panel.title), actions: [
        if (widget.panel == ProjectPanel.activity &&
            (widget.role?.canManageShares ?? true))
          IconButton(
              tooltip: 'Project sharing',
              onPressed: () => open(ProjectPanel.sharing),
              icon: const Icon(Icons.people_outline)),
        IconButton(
            tooltip: 'Refresh',
            onPressed: busy ? null : () => refresh(),
            icon: const Icon(Icons.refresh))
      ]),
      body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(16), children: [
        if (widget.name.isNotEmpty)
          ListTile(
              title: Text(widget.name),
              trailing: widget.role == null
                  ? null
                  : Chip(label: Text(widget.role!.name))),
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        ...switch (widget.panel) {
          ProjectPanel.shared => shared(),
          ProjectPanel.sharing => sharing(),
          ProjectPanel.activity => activity()
        }
      ])));
}

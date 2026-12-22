import 'package:flutter/material.dart';
import 'domain.dart';
import 'server.dart';

class ContextView extends StatefulWidget {
  const ContextView(this.worker, this.project, this.demoNotes, {super.key});
  final Worker? worker;
  final Project project;
  final List<SharedContextEntry> demoNotes;
  @override
  State<ContextView> createState() => _ContextViewState();
}

class _ContextViewState extends State<ContextView> {
  late Project selected = widget.project;
  List<Project> projects = [];
  late Future<ProjectContext> data = load();
  bool sending = false;

  Future<ProjectContext> load() async {
    final worker = widget.worker;
    if (worker == null) {
      final sample = selected.id == 'root' &&
          selected.linkedBotThreads.isEmpty &&
          selected.syncedContextEntries.isEmpty;
      return ProjectContext([
        ...selected.linkedBotThreads,
        if (sample) const LinkedBotThread('launch', botName: 'Planner')
      ], [
        ...selected.syncedContextEntries,
        if (sample)
          const SharedContextEntry('demo', 'Launch checklist ready',
              author: 'Planner',
              origin: ContextOrigin.bots,
              createdAt: '2026-12-22T12:00:00Z'),
        ...widget.demoNotes
      ]);
    }
    // The project list carries thread links even when /context only returns entries.
    try {
      projects = await worker.fetchSharedProjects();
    } catch (_) {
      projects = [];
    }
    selected =
        projects.where((p) => p.id == selected.id).firstOrNull ?? selected;
    final result = await worker.fetchProjectContext(selected.id);
    final threads = {for (final t in selected.linkedBotThreads) t.threadId: t};
    for (final t in result.threads) {
      if (t.botName.isNotEmpty ||
          !threads.containsKey(t.threadId) ||
          (threads[t.threadId]!.botId.isEmpty &&
              threads[t.threadId]!.botName.isEmpty)) {
        threads[t.threadId] = t;
      }
    }
    return ProjectContext(threads.values.toList(), result.entries);
  }

  Future<void> note(ProjectContext shared) async {
    var summary = '';
    final value = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('Add context note'),
                content: TextField(
                    autofocus: true,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Summary'),
                    onChanged: (v) => summary = v.trim()),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, summary),
                      child: const Text('Add note'))
                ]));
    if (!mounted || value == null || value.isEmpty) return;
    setState(() => sending = true);
    try {
      final entry = SharedContextEntry(newId(), value,
          createdAt: DateTime.now().toUtc().toIso8601String());
      final saved =
          await widget.worker?.postProjectContext(selected.id, entry) ?? entry;
      if (widget.worker == null) widget.demoNotes.add(saved);
      if (mounted) {
        data = Future.value(
            ProjectContext(shared.threads, [...shared.entries, saved]));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not sync note. Refresh before retrying.')));
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  String timestamp(String value) {
    final time = DateTime.tryParse(value)?.toLocal();
    if (time == null) return value;
    final locale = MaterialLocalizations.of(context);
    return '${locale.formatMediumDate(time)} · ${TimeOfDay.fromDateTime(time).format(context)}';
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<ProjectContext>(
      future: data,
      builder: (_, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator();
        }
        final shared = snapshot.data;
        final style = Theme.of(context).textTheme.titleMedium;
        return ListView(padding: const EdgeInsets.all(16), children: [
          if (projects.isNotEmpty)
            DropdownButtonFormField<String>(
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Server project'),
                initialValue: projects.any((p) => p.id == selected.id)
                    ? selected.id
                    : null,
                items: [
                  for (final p in projects)
                    DropdownMenuItem(value: p.id, child: Text(p.name))
                ],
                onChanged: sending
                    ? null
                    : (id) => setState(() {
                          selected = projects.firstWhere((p) => p.id == id);
                          data = load();
                        })),
          ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Linked Bot Conversations', style: style),
              trailing: IconButton(
                  tooltip: 'Refresh',
                  onPressed:
                      sending ? null : () => setState(() => data = load()),
                  icon: const Icon(Icons.refresh))),
          if (shared == null)
            Text(projects.isEmpty || projects.any((p) => p.id == selected.id)
                ? 'Project context unavailable on this server.'
                : 'Select a server project to view its context.')
          else ...[
            if (shared.threads.isEmpty) const Text('No linked conversations'),
            Wrap(spacing: 8, children: [
              for (final t in shared.threads)
                Chip(
                    avatar: const Icon(Icons.smart_toy_outlined),
                    label: Text([
                      if (t.botName.isNotEmpty)
                        t.botName
                      else if (t.botId.isNotEmpty)
                        t.botId,
                      t.threadId
                    ].join(' · ')))
            ]),
            const SizedBox(height: 20),
            Text('Synced Context Timeline', style: style),
            Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                    onPressed: sending ? null : () => note(shared),
                    icon: const Icon(Icons.add),
                    label: const Text('Add context note'))),
            if (shared.entries.isEmpty) const Text('No context yet'),
            for (final e in shared.entries.reversed)
              Card(
                  child: ListTile(
                      leading: Chip(
                          label: Text(e.origin == ContextOrigin.bots
                              ? 'Bots'
                              : 'Vibe')),
                      title: Text(e.summary),
                      subtitle: Text([e.author, timestamp(e.createdAt)]
                          .where((v) => v.isNotEmpty)
                          .join(' · '))))
          ]
        ]);
      });
}

const storageTitle = 'Server Storage & Database (Remote)';

class StorageView extends StatefulWidget {
  const StorageView(this.worker, this.demoConfig, this.onDemoSave, {super.key});
  final Worker? worker;
  final RemoteStorageConfig demoConfig;
  final ValueChanged<RemoteStorageConfig> onDemoSave;
  @override
  State<StorageView> createState() => _StorageViewState();
}

class _StorageViewState extends State<StorageView> {
  final form = GlobalKey<FormState>();
  RemoteStorageConfig? config;
  bool busy = false;
  String status = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      config =
          await widget.worker?.fetchStorageConfig() ?? widget.demoConfig.copy();
      status = '';
    } catch (_) {
      status =
          'Remote configuration unavailable. Check server support and permissions.';
    }
    if (mounted) setState(() {});
  }

  Future<void> submit(bool test) async {
    if (!form.currentState!.validate()) return;
    final candidate = config!;
    final worker = widget.worker;
    setState(() {
      busy = true;
      status = '';
    });
    try {
      if (worker == null) {
        if (!test) {
          widget.onDemoSave(candidate.copy());
        }
        status = test
            ? 'Demo validation passed. No server contacted.'
            : 'Saved for this demo session.';
      } else if (test) {
        final result = await worker.testStorageConfig(candidate);
        status = [
          result.ok ? 'Passed' : 'Failed',
          result.summary,
          ...result.checks
        ].join('\n');
      } else {
        config = await worker.updateStorageConfig(candidate);
        status = 'Server configuration saved.';
      }
    } catch (_) {
      status = 'Request failed. Check server settings and permissions.';
    }
    if (mounted) setState(() => busy = false);
  }

  Widget provider<T>(String label, T value, List<T> options,
          String Function(T) name, ValueChanged<T> change) =>
      DropdownButtonFormField<T>(
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: [
            for (final option in options)
              DropdownMenuItem(value: option, child: Text(name(option)))
          ],
          onChanged: (v) => setState(() {
                status = '';
                change(v as T);
              }));

  Iterable<Widget> fields(
      Enum provider, List<StorageField> fields, StorageValues values) sync* {
    for (final field in fields) {
      if (field == StorageField.path) continue;
      yield Padding(
          padding: const EdgeInsets.only(top: 12),
          child: TextFormField(
              key: ValueKey((provider, field)),
              initialValue: values[field],
              decoration: InputDecoration(
                  labelText: field.label,
                  hintText: field.optional ? 'Optional' : null),
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (v) {
                values[field] = v.trim();
                if (status.isNotEmpty) setState(() => status = '');
              },
              validator: (v) => field.validate(v?.trim() ?? '')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = config;
    if (c == null) {
      return status.isEmpty
          ? const LinearProgressIndicator()
          : ListTile(
              title: Text(status),
              trailing:
                  IconButton(onPressed: load, icon: const Icon(Icons.refresh)));
    }
    return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: AbsorbPointer(
            absorbing: busy,
            child: Form(
                key: form,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(widget.worker?.origin ?? 'Demo / Offline',
                          style: Theme.of(context).textTheme.titleMedium),
                      const Text(
                          'Remote server configuration only. Use server environment variable names, never secret values. No cloud credentials are stored on this device.'),
                      const SizedBox(height: 20),
                      provider('Database backend', c.database,
                          DatabaseProvider.values, (v) => v.label, (v) {
                        if (v != c.database) {
                          config = RemoteStorageConfig(
                              database: v,
                              databaseValues: {},
                              objectStorage: c.objectStorage,
                              objectValues: c.objectValues);
                        }
                      }),
                      ...fields(
                          c.database, c.database.fields, c.databaseValues),
                      const SizedBox(height: 16),
                      provider('Object storage backend', c.objectStorage,
                          ObjectStorageProvider.values, (v) => v.label, (v) {
                        if (v != c.objectStorage) {
                          config = RemoteStorageConfig(
                              database: c.database,
                              databaseValues: c.databaseValues,
                              objectStorage: v,
                              objectValues: {});
                        }
                      }),
                      ...fields(c.objectStorage, c.objectStorage.fields,
                          c.objectValues),
                      const SizedBox(height: 16),
                      Wrap(spacing: 8, children: [
                        OutlinedButton(
                            onPressed: () => submit(true),
                            child: const Text('Test Server Config')),
                        FilledButton(
                            onPressed: () => submit(false),
                            child: const Text('Save'))
                      ]),
                      if (busy) const LinearProgressIndicator(),
                      if (status.isNotEmpty) Text(status)
                    ]))));
  }
}

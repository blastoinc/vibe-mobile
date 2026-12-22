import 'package:flutter/material.dart';

import 'domain.dart';
import 'questions.dart';
import 'server.dart';

class DemoContext {
  final entries = <SystemContextEntry>[];
  bool autoLearn = false;
  Json peers = {};
}

class SystemContextScreen extends StatefulWidget {
  const SystemContextScreen(this.api, this.demo, {super.key});
  final Worker? api;
  final DemoContext demo;
  @override
  State<SystemContextScreen> createState() => _SystemContextScreenState();
}

class _SystemContextScreenState extends State<SystemContextScreen>
    with RequestState {
  static const path = '/context/system';
  Worker? get api => widget.api;
  DemoContext get demo => widget.demo;
  List<SystemContextEntry> entries = [];
  String category = '', query = '';
  bool forgotten = false, autoLearn = false, loaded = false;
  Json peers = {};
  @override
  void initState() {
    super.initState();
    run(load);
  }

  Future<void> load() async {
    final params = Uri(
      queryParameters: {
        'category': category,
        'q': query,
        'include_forgotten': '$forgotten',
      },
    ).query;
    final result = await api?.request('$path?$params');
    if (result == null) {
      autoLearn = demo.autoLearn;
      peers = demo.peers;
      entries = demo.entries
          .where(
            (e) =>
                (category == '' || category == e.category) &&
                (forgotten || e.active) &&
                e.content.toLowerCase().contains(query.toLowerCase()),
          )
          .toList();
    } else {
      final settings = result['settings'] ?? result;
      autoLearn = settings['auto_learn'] ?? autoLearn;
      peers = settings['peers'] ?? peers;
      entries = [
        for (final e in result['entries'] ?? result['items'] ?? [])
          SystemContextEntry.read(e),
      ];
    }
    loaded = true;
    entries.sort(
      (a, b) => a.pinned == b.pinned
          ? 0
          : a.pinned
              ? -1
              : 1,
    );
  }

  void saveSettings(bool learn, Json urls) => run(() async {
        await api?.request(
          '$path/settings',
          method: 'PUT',
          data: {'auto_learn': learn, 'peers': urls},
        );
        if (api == null) {
          demo.autoLearn = learn;
          demo.peers = urls;
        }
        autoLearn = learn;
        peers = urls;
        notice('Settings saved');
      });
  Future<void> configure() async {
    final urls = {...peers};
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: const Text('Peer URLs'),
        content: Form(
          key: form,
          child: Column(
            children: [
              for (final service in ['Core', 'Vibe', 'Bots'])
                TextFormField(
                  initialValue: urls['${service.toLowerCase()}_url'],
                  decoration: InputDecoration(labelText: 'Blasto $service'),
                  validator: (s) {
                    if (s!.trim().isEmpty) return null;
                    try {
                      normalize(s);
                      return null;
                    } on FormatException catch (e) {
                      return e.message;
                    }
                  },
                  onSaved: (s) => urls['${service.toLowerCase()}_url'] =
                      s!.trim().isEmpty ? '' : normalize(s),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                form.currentState!.save();
                Navigator.pop(c, true);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) saveSettings(autoLearn, urls);
  }

  void update(SystemContextEntry? entry, Json changes, {bool forget = false}) =>
      run(() async {
        if (api == null) {
          final value = SystemContextEntry.read({
            ...?entry?.fields,
            'id': entry?.id ?? newId(),
            ...changes,
          });
          if (entry == null) {
            demo.entries.add(value);
          } else {
            demo.entries[demo.entries.indexOf(entry)] = value;
          }
        } else if (entry == null) {
          await api!.request(
            '$path/learn',
            data: {'entry': changes, 'explicit': true},
          );
        } else {
          await api!.request(
            '$path/${Uri.encodeComponent(entry.id)}',
            method: forget ? 'DELETE' : 'PATCH',
            data: forget ? null : changes,
          );
        }
        await load();
      });
  Widget categories(
    String value,
    ValueChanged<String> choose, {
    bool filter = false,
  }) =>
      DropdownButton<String>(
        isExpanded: true,
        value: value,
        items: [
          if (filter)
            const DropdownMenuItem(value: '', child: Text('All categories')),
          for (final key in SystemContextEntry.categories)
            DropdownMenuItem(value: key, child: Text(key.replaceAll('_', ' '))),
        ],
        onChanged: (s) => choose(s!),
      );
  Future<void> edit([SystemContextEntry? entry]) async {
    var type = entry?.category ?? (category == '' ? 'background' : category);
    var content = entry?.content ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) => AlertDialog(
          scrollable: true,
          title: Text(entry == null ? 'Add context' : 'Edit context'),
          content: Column(
            children: [
              categories(type, (s) => refresh(() => type = s)),
              TextFormField(
                initialValue: content,
                maxLines: null,
                decoration: const InputDecoration(labelText: 'Content'),
                onChanged: (s) => refresh(() => content = s),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed:
                  content.trim().isEmpty ? null : () => Navigator.pop(c, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      update(entry, {'category': type, 'content': content.trim()});
    }
  }

  @override
  Widget build(BuildContext context) =>
      page('System-wide learned context', api == null, [
        SwitchListTile(
          title: const Text('Auto-learn'),
          value: autoLearn,
          onChanged: loaded ? (v) => saveSettings(v, peers) : null,
        ),
        Wrap(
          children: [
            TextButton(
                onPressed: loaded ? configure : null,
                child: const Text('Peer URLs')),
            TextButton(
              onPressed: () => run(() async {
                await api?.request('$path/sync', data: {});
                await load();
                notice(api == null ? 'Connect to sync' : 'Sync requested');
              }),
              child: const Text('Sync now'),
            ),
            FilledButton(onPressed: edit, child: const Text('Add context')),
          ],
        ),
        TextField(
          onChanged: (s) => query = s.trim(),
          onSubmitted: (_) => run(load),
          decoration: InputDecoration(
            labelText: 'Search context',
            suffixIcon: IconButton(
              onPressed: () => run(load),
              icon: const Icon(Icons.search),
            ),
          ),
        ),
        categories(category, (s) {
          category = s;
          run(load);
        }, filter: true),
        CheckboxListTile(
          title: const Text('Include forgotten'),
          value: forgotten,
          onChanged: (v) {
            forgotten = v!;
            run(load);
          },
        ),
        if (!loaded && !busy)
          TextButton(onPressed: () => run(load), child: const Text('Retry')),
        if (loaded && entries.isEmpty && !busy)
          const Text('No matching context'),
        for (final e in entries)
          Card(
            child: Column(
              children: [
                ListTile(
                  title: Text(e.content),
                  subtitle: Text(
                    [
                      e.category.replaceAll('_', ' '),
                      if (e.sourceService != '') e.sourceService,
                      if (!e.active) 'Forgotten',
                    ].join(' · '),
                  ),
                ),
                Wrap(
                  children: [
                    if (e.active) ...[
                      IconButton(
                        tooltip: e.pinned ? 'Unpin' : 'Pin',
                        icon: Icon(
                          e.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                        ),
                        onPressed: () => update(e, {'pinned': !e.pinned}),
                      ),
                      TextButton(
                        onPressed: () => edit(e),
                        child: const Text('Edit'),
                      ),
                      TextButton(
                        onPressed: () =>
                            update(e, {'active': false}, forget: true),
                        child: const Text('Forget'),
                      ),
                    ] else
                      TextButton(
                        onPressed: () => update(e, {'active': true}),
                        child: const Text('Restore'),
                      ),
                  ],
                ),
              ],
            ),
          ),
      ]);
}

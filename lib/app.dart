import 'dart:convert';

import 'package:flutter/material.dart';

import 'access.dart';
import 'ideas.dart';
import 'questions.dart';
import 'context.dart';
import 'worksheets.dart';
import 'domain.dart';
import 'project_panel.dart';
import 'shared.dart';
import 'server.dart';
import 'setup_email.dart';
import 'voice.dart';
import 'source.dart';
import 'push.dart';

ThemeData palette(bool dark) {
  final bg = Color(dark ? 0xff1f1e1d : 0xfff7f6f2);
  final card = Color(dark ? 0xff282725 : 0xfffffefa);
  final ink = Color(dark ? 0xfff7f6f2 : 0xff1f1e1d);
  final accent = Color(dark ? 0xfff29a75 : 0xffad4828);
  final line = Color(dark ? 0xff3b3835 : 0xffe4e1d8);
  final colors = ColorScheme.fromSeed(
          seedColor: accent,
          brightness: dark ? Brightness.dark : Brightness.light)
      .copyWith(
          primary: accent,
          onPrimary: dark ? bg : card,
          surface: bg,
          onSurface: ink,
          surfaceContainer: card,
          surfaceContainerLow: card,
          outlineVariant: line);
  return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: bg,
      dividerColor: line,
      cardColor: card,
      cardTheme: CardThemeData(
          color: card,
          elevation: 0,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: line))),
      inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: card,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16))));
}

class VibeApp extends StatefulWidget {
  const VibeApp(this.inbox, this.pick, {super.key, this.factory = Worker.new});
  final Inbox inbox;
  final Future<Asset?> Function() pick;
  final Worker Function(String) factory;
  @override
  State<VibeApp> createState() => _VibeAppState();
}

class _VibeAppState extends State<VibeApp> {
  late final servers = Servers(widget.inbox.prefs);
  late ThemeMode theme =
      ThemeMode.values.byName(servers.prefs.getString('theme') ?? 'system');
  late bool setup = !servers.demo && servers.active == null;
  late Worker? worker = servers.demo || servers.active == null
      ? null
      : widget.factory(servers.active!);
  Future<void> connect(String? url) async {
    if (url == '') {
      setState(() => setup = true);
      return;
    }
    if (widget.inbox.enabled && worker != null && url != worker!.origin) {
      await widget.inbox.disable(worker!);
    }
    if (url == null) {
      await servers.offline(true);
    } else {
      await servers.select(url);
    }
    worker?.client.close();
    worker = url == null ? null : widget.factory(url);
    widget.inbox.load();
    if (mounted) setState(() => setup = false);
  }

  @override
  void dispose() {
    worker?.client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Blasto Vibe',
      theme: palette(false),
      darkTheme: palette(true),
      themeMode: theme,
      home: Builder(builder: (context) {
        if (setup || worker != null && worker!.token == null) {
          return Scaffold(
              body: SafeArea(
                  child: Access(servers, connect,
                      key: ValueKey(setup),
                      factory: widget.factory,
                      worker: worker,
                      login: setup
                          ? null
                          : (token) {
                              setState(() => worker = Worker(worker!.origin,
                                  client: worker!.client,
                                  userId: worker!.userId,
                                  workspaceId: worker!.workspaceId,
                                  token: token));
                            })));
        }
        return Workspace(
            key: ObjectKey(worker),
            app: widget,
            worker: worker,
            theme: theme,
            changeTheme: (t) {
              servers.prefs.setString('theme', t.name);
              setState(() => theme = t);
            },
            switchServer: () => setState(() => setup = true));
      }));
}

class Workspace extends StatefulWidget {
  const Workspace(
      {super.key,
      required this.app,
      required this.worker,
      required this.theme,
      required this.changeTheme,
      required this.switchServer});
  final VibeApp app;
  final Worker? worker;
  final ThemeMode theme;
  final ValueChanged<ThemeMode> changeTheme;
  final VoidCallback switchServer;
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  Inbox get inbox => widget.app.inbox;
  Worker? get api => widget.worker;
  String get storage => 'tree:${inbox.scope}';
  late Project root;
  final demoNotes = <String, List<SharedContextEntry>>{};
  RemoteStorageConfig demoConfig = const RemoteStorageConfig();

  void openDetails(String title, Widget body) {
    Navigator.push<void>(
        context,
        MaterialPageRoute(
            builder: (_) => Scaffold(
                appBar: AppBar(title: Text(title)),
                body: SafeArea(child: body))));
  }

  String active = 'root';
  Project get current => root.find(active);
  PageTab tab = PageTab.workspace;
  FlowMode flow = FlowMode.chat;
  Model? manual, voice;
  Selection get selection => resolve(flow, override: manual);
  Selection get speaker => resolve(flow, override: voice, voice: true);
  final draft = TextEditingController();
  final history = <(String, FlowMode), List<(String, String)>>{};
  Conversation? session;
  bool live = false, muted = false, busy = false;
  String? error;
  @override
  void initState() {
    super.initState();
    final saved = inbox.prefs.getString(storage);
    root = saved == null
        ? Project('root', 'My project')
        : Project.read(jsonDecode(saved));
    inbox.addListener(refresh);
    route();
  }

  void route() {
    final n = inbox.target;
    if (n == null) return;
    inbox.target = null;
    if (root.all.any((p) => p.assets.any((a) => a.id == n.project))) return;
    if (!root.all.any((p) => p.id == n.project)) {
      root = root.add(root.id, child: Project(n.project, n.project));
      save();
    }
    stop();
    draft.clear();
    active = n.project;
    tab = n.tab;
    flow = n.flow;
  }

  void refresh() {
    if (mounted) setState(route);
  }

  void save() => inbox.prefs.setString(storage, jsonEncode(root));
  @override
  void dispose() {
    inbox.removeListener(refresh);
    stop();
    draft.dispose();
    super.dispose();
  }

  void stop() {
    session?.stop();
    session = null;
    live = muted = false;
  }

  Future<void> run(Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await task();
    } catch (e) {
      error =
          'Request failed. ${e is StateError ? e.message : "Check the server and device permissions."}';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> create(Project parent) async {
    var name = '';
    final value = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('New sub-project'),
                content: TextField(
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Name'),
                    onChanged: (s) => name = s),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, name.trim()),
                      child: const Text('Create'))
                ]));
    if (value == null || value.isEmpty || !mounted) return;
    final child = Project(newId(), value);
    root = root.add(parent.id, child: child);
    save();
    select(child);
  }

  void select(Project p) {
    stop();
    draft.clear();
    active = p.id;
    tab = PageTab.workspace;
    inbox.read(active);
  }

  Future<void> remove(Project p) async {
    if (await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                        title: Text('Delete ${p.name}?'),
                        content: const Text(
                            'Includes nested projects and local asset references.'),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(c),
                              child: const Text('Cancel')),
                          FilledButton(
                              onPressed: () => Navigator.pop(c, true),
                              child: const Text('Delete'))
                        ])) !=
            true ||
        !mounted) {
      return;
    }
    final ids = p.ids.toSet();
    root = root.remove(p.id);
    save();
    history.removeWhere((k, _) => ids.contains(k.$1));
    if (ids.contains(active)) select(root);
    inbox.prune(ids);
  }

  Widget pill(int count, Widget child) =>
      Badge(isLabelVisible: count > 0, label: Text('$count'), child: child);
  Iterable<Widget> nodes(Project p, bool wide, [int depth = 0]) sync* {
    yield Padding(
        padding: EdgeInsets.only(left: 12.0 * depth.clamp(0, 4)),
        child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            selected: active == p.id,
            leading: pill(
                inbox.unread(project: p.id), const Icon(Icons.folder_outlined)),
            title: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            onTap: () {
              if (!wide) Navigator.pop(context);
              select(p);
            },
            trailing: PopupMenuButton<String>(
                tooltip: 'Manage ${p.name}',
                onSelected: (s) {
                  if (!wide) Navigator.pop(context);
                  if (s == 'add') {
                    create(p);
                  } else if (s == 'sharing' || s == 'activity') {
                    openPanel(ProjectPanel.values.byName(s), p);
                  } else if (s == 'vcs') {
                    select(p);
                    setState(() => tab = PageTab.vcs);
                  } else {
                    remove(p);
                  }
                },
                itemBuilder: (_) => [
                      const PopupMenuItem(
                          value: 'add', child: Text('Add sub-project')),
                      const PopupMenuItem(
                          value: 'vcs', child: Text('VCS / Repos')),
                      if (api != null) ...[
                        const PopupMenuItem(
                            value: 'sharing', child: Text('Project sharing')),
                        const PopupMenuItem(
                            value: 'activity', child: Text('Activity'))
                      ],
                      if (depth > 0)
                        const PopupMenuItem(
                            value: 'delete', child: Text('Delete'))
                    ])));
    for (final child in p.subprojects) {
      yield* nodes(child, wide, depth + 1);
    }
  }

  final demoContext = DemoContext();
  final demoSheets = <Json>[];
  List<Widget> tools({bool drawer = false}) {
    Widget link(String name, IconData icon, Widget screen) => ListTile(
          leading: Icon(icon),
          title: Text(name),
          onTap: busy || live
              ? null
              : () async {
                  if (drawer) Navigator.pop(context);
                  final project = await Navigator.push<Project>(
                    context,
                    MaterialPageRoute(builder: (_) => screen),
                  );
                  if (project == null || !mounted) return;
                  setState(() {
                    if (!root.all.any((p) => p.id == project.id)) {
                      root = root.add(root.id, child: project);
                      save();
                    }
                    select(project);
                  });
                },
        );
    return [
      link('Vibe Idea Generator', Icons.lightbulb_outline, IdeaGenerator(api)),
      link('Planning worksheets', Icons.checklist, Worksheets(api, demoSheets)),
      link(
        'System-wide learned context',
        Icons.psychology_outlined,
        SystemContextScreen(api, demoContext),
      ),
    ];
  }

  void openPanel(ProjectPanel panel, [Project? project]) {
    Navigator.push(
        context,
        MaterialPageRoute<void>(
            builder: (_) => ProjectPanelView(api!, panel,
                projectId: project?.id ?? '', name: project?.name ?? '')));
  }

  Widget projects(bool wide) => SafeArea(
          child: ListView(children: [
        ListTile(
            title: const Text('Projects'),
            trailing: IconButton(
                tooltip: 'New sub-project',
                onPressed: () {
                  if (!wide) Navigator.pop(context);
                  create(current);
                },
                icon: const Icon(Icons.create_new_folder_outlined))),
        if (api != null)
          ListTile(
              leading: const Icon(Icons.people_outline),
              title: const Text('Shared with me'),
              onTap: () {
                if (!wide) Navigator.pop(context);
                openPanel(ProjectPanel.shared);
              }),
        ...nodes(root, wide),
        const Divider(),
        ...tools(drawer: !wide)
      ]));
  Widget assets() => ListView(padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(
            onPressed: busy
                ? null
                : () => run(() async {
                      final id = active;
                      final file = await widget.app.pick();
                      if (file == null || !mounted) return;
                      await api?.request('/assets',
                          data: {'projectId': id, 'id': file.id}, upload: file);
                      if (!mounted) return;
                      root = root.add(id, asset: file);
                      save();
                    }),
            icon: const Icon(Icons.add),
            label: const Text('Add asset')),
        for (final a in current.assets)
          Card(
              child: ExpansionTile(
                  title: Text(a.name),
                  subtitle: Text('${a.type} · ${a.mime} · ${a.bytes}'),
                  children: [
                SelectableText(a.path),
                TextButton(
                    onPressed: busy
                        ? null
                        : () => run(() async {
                              await api?.request('/assets/remove',
                                  data: {'projectId': active, 'id': a.id});
                              if (mounted) {
                                root = root.remove(a.id);
                                save();
                              }
                            }),
                    child: const Text('Remove'))
              ]))
      ]);
  Widget notifications() => ListView(children: [
        TextButton(
            onPressed: () => inbox.read(), child: const Text('Mark all read')),
        if (inbox.items.isEmpty) const Center(child: Text('No notifications')),
        for (final n in inbox.items)
          ListTile(
              leading: pill(n.count, const Icon(Icons.notifications_outlined)),
              title: Text(n.title),
              subtitle: Text(n.body),
              onTap: () => inbox.open(n))
      ]);
  Widget settings() => ListView(padding: const EdgeInsets.all(16), children: [
        ListTile(
            title: Text(api?.origin ?? 'Demo / Offline'),
            subtitle: const Text('Switch server'),
            onTap: busy ? null : widget.switchServer),
        ListTile(
            title: const Text('Appearance'),
            trailing: DropdownButton<ThemeMode>(
                value: widget.theme,
                items: [
                  for (final t in ThemeMode.values)
                    DropdownMenuItem(value: t, child: Text(t.name))
                ],
                onChanged: (t) => widget.changeTheme(t!))),
        ListTile(
            title: const Text(storageTitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openDetails(storageTitle,
                StorageView(api, demoConfig, (config) => demoConfig = config))),
        SwitchListTile(
            title: const Text('Push notifications'),
            subtitle: Text(api == null
                ? 'Connect a server to enable push'
                : inbox.permission.name),
            value: inbox.enabled,
            onChanged: api == null || busy
                ? null
                : (on) =>
                    run(() => on ? inbox.enable(api!) : inbox.disable(api!))),
        for (final page in [
          EmailPage.setup,
          EmailPage.preferences,
          EmailPage.admin
        ])
          ListTile(
              title: Text(page.title),
              trailing: const Icon(Icons.chevron_right),
              onTap: api == null && page != EmailPage.setup
                  ? null
                  : () => page.open(context, api)),
        ...tools()
      ]);
  Widget picker(bool audio) {
    final selected = audio ? speaker : selection;
    return ListTile(
        dense: true,
        leading: Icon(audio ? Icons.graphic_eq : Icons.auto_awesome_outlined),
        title: Text(selected.model.id),
        subtitle: Text(selected.details),
        trailing: const Icon(Icons.expand_more),
        onTap: live
            ? null
            : () => showModalBottomSheet<void>(
                context: context,
                useSafeArea: true,
                builder: (c) => ListView(shrinkWrap: true, children: [
                      for (final m in <Model?>[
                        null,
                        ...(audio ? voices : models)
                      ])
                        ListTile(
                            title: Text(m?.id ?? 'auto'),
                            subtitle: Text(m == null
                                ? resolve(flow, voice: audio).label
                                : '${m.family} · ${m.speed}'),
                            selected: m == (audio ? voice : manual),
                            onTap: () {
                              setState(() {
                                if (audio) {
                                  voice = m;
                                } else {
                                  manual = m;
                                }
                              });
                              Navigator.pop(c);
                            })
                    ])));
  }

  Json get options => {
        'projectId': active,
        'flow': flow.name,
        'model': selection.model.id,
        if (flow == FlowMode.voice) 'voice': speaker.model.id
      };
  String get metadata =>
      selection.label + (flow == FlowMode.voice ? '\n${speaker.label}' : '');
  List<(String, String)> get messages =>
      history.putIfAbsent((active, flow), () => []);
  Future<void> send() async {
    final text = draft.text.trim();
    if (text.isEmpty) return;
    final list = messages, details = metadata;
    draft.clear();
    setState(() => list.insert(0, (text, details)));
    if (api != null) {
      final reply = await api!
          .request('/${flow.name}', data: {...options, 'message': text});
      if (reply['reply'] is String) list.insert(0, (reply['reply'], details));
      if (!mounted || list != messages) return;
      final payload = reply['reply'] is Json ? reply['reply'] as Json : reply;
      final sheet = payload['worksheet'] ??
          (payload['kind'] == 'worksheet' ? payload : null);
      final questions = payload['clarifying_questions'] ??
          payload['questions'] ??
          payload['next_question'] ??
          payload['question'];
      if (sheet is Json) {
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => WorksheetScreen(api, PlanningWorksheet.read(sheet)),
          ),
        );
      } else if (questions != null) {
        final items = questions is List ? questions : [questions];
        if (items.isEmpty) return;
        final answers = await Navigator.push<List<Json>>(
          context,
          MaterialPageRoute(builder: (_) => Clarifications(items)),
        );
        if (answers != null && mounted && list == messages) {
          draft.text = [
            for (final (i, a) in answers.indexed)
              '${StructuredQuestion.read(items[i]).prompt}: ${a['answer']}',
            if (draft.text.isNotEmpty) draft.text,
          ].join('\n');
        }
      }
    }
  }

  Future<void> start() async {
    if (api == null) {
      setState(() => live = true);
      return;
    }
    final connection = session = Conversation();
    final list = messages, details = metadata;
    try {
      await connection.start(api!, options, (text) {
        if (mounted && session == connection) {
          setState(() => list.insert(0, (text, details)));
        }
      }, () {
        if (mounted && session == connection) setState(stop);
      });
      if (mounted && session == connection) setState(() => live = true);
    } catch (_) {
      if (session == connection) stop();
      rethrow;
    }
  }

  Widget workspace() => LayoutBuilder(builder: (context, size) {
        final audio = flow == FlowMode.voice;
        final controls = Column(mainAxisSize: MainAxisSize.min, children: [
          Wrap(spacing: 6, alignment: WrapAlignment.center, children: [
            for (final f in FlowMode.values)
              ChoiceChip(
                  showCheckmark: false,
                  label: pill(
                      inbox.unread(
                          project: active, tab: PageTab.workspace, flow: f),
                      Text(['Chat', 'Code', 'Voice'][f.index])),
                  selected: f == flow,
                  onSelected: (_) => setState(() {
                        if (flow != f) {
                          stop();
                          flow = f;
                          draft.clear();
                        }
                      }))
          ]),
          picker(false),
          if (audio) ...[
            picker(true),
            Wrap(alignment: WrapAlignment.center, children: [
              FilledButton(
                  onPressed:
                      busy ? null : () => live ? setState(stop) : run(start),
                  child: Text(live ? 'Stop' : 'Start')),
              TextButton(
                  onPressed: live
                      ? () => setState(() {
                            muted = !muted;
                            session?.muted = muted;
                          })
                      : null,
                  child: Text(muted ? 'Unmute' : 'Mute'))
            ]),
            Text(api == null ? 'Live transcript · Demo' : 'Live transcript')
          ],
        ]);
        final log = ListView.builder(
            reverse: true,
            itemCount: messages.length,
            itemBuilder: (c, i) {
              final entry = messages[i];
              return Card(
                  child: ListTile(
                      title: SelectableText(entry.$1,
                          style: flow == FlowMode.code
                              ? const TextStyle(fontFamily: 'monospace')
                              : null),
                      subtitle: Text(entry.$2)));
            });
        final composer = Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
                controller: draft,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                    hintText: audio
                        ? 'Add demo transcript'
                        : 'Message ${current.name}',
                    suffixIcon: IconButton(
                        tooltip: 'Send',
                        icon: const Icon(Icons.arrow_upward),
                        onPressed: busy ? null : () => run(send)))));
        final compact = size.maxHeight < (audio ? 430 : 280) ||
            MediaQuery.textScalerOf(context).scale(14) > 20;
        final children = [
          controls,
          if (compact)
            SizedBox(height: 180, child: log)
          else
            Expanded(child: log),
          if (!audio || api == null && live && !muted) composer
        ];
        return compact
            ? ListView(children: children)
            : Column(children: children);
      });
  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 840;
    const labels = ['Workspace', 'Assets', 'VCS', 'Notifications', 'Settings'];
    const icons = [
      Icons.forum_outlined,
      Icons.attach_file,
      Icons.account_tree_outlined,
      Icons.notifications_outlined,
      Icons.settings_outlined
    ];
    return Scaffold(
        drawer: wide ? null : Drawer(child: projects(false)),
        appBar: AppBar(title: Text(current.name), actions: [
          if (api == null)
            const Text('Demo')
          else
            IconButton(
                tooltip: 'Activity',
                onPressed: () => openPanel(ProjectPanel.activity, current),
                icon: const Icon(Icons.history)),
          TextButton.icon(
              onPressed: () => openDetails(
                  current.name,
                  ContextView(
                      api, current, demoNotes.putIfAbsent(active, () => []))),
              icon: const Icon(Icons.hub_outlined),
              label: const Text('Context')),
          IconButton(
              tooltip: 'Inbox',
              onPressed: () => setState(() {
                    stop();
                    tab = PageTab.notifications;
                  }),
              icon: pill(inbox.total, const Icon(Icons.notifications_outlined)))
        ]),
        body: SafeArea(
            child: Row(children: [
          if (wide) ...[
            SizedBox(width: 260, child: projects(true)),
            const VerticalDivider(width: 1)
          ],
          Expanded(
              child: Column(children: [
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              ListTile(
                  title: Text(error!),
                  trailing: IconButton(
                      onPressed: () => setState(() => error = null),
                      icon: const Icon(Icons.close))),
            Expanded(
                child: switch (tab) {
              PageTab.workspace => workspace(),
              PageTab.assets => assets(),
              PageTab.vcs => SourceView(
                  key: ValueKey((active, current.binding)),
                  worker: api,
                  binding: current.binding,
                  onBind: (binding) {
                    setState(() => root = root.bind(active, binding));
                    save();
                  }),
              PageTab.notifications => notifications(),
              PageTab.settings => settings()
            })
          ]))
        ])),
        bottomNavigationBar: NavigationBar(
            height: 68,
            labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
            selectedIndex: tab.index,
            onDestinationSelected: (i) => setState(() {
                  tab = PageTab.values[i];
                  if (tab != PageTab.workspace) stop();
                }),
            destinations: [
              for (final t in PageTab.values)
                NavigationDestination(
                    icon: pill(inbox.unread(tab: t), Icon(icons[t.index])),
                    label: labels[t.index])
            ]));
  }
}

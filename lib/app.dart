import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'access.dart';
import 'app_switcher.dart';
import 'car_voice.dart';
import 'context.dart';
import 'core_sso.dart';
import 'core/i18n/date_time_format.dart';
import 'core/i18n/locale_controller.dart';
import 'core/theme/theme_controller.dart';
import 'domain.dart';
import 'help.dart';
import 'ideas.dart';
import 'l10n/app_localizations.dart';
import 'project_panel.dart';
import 'push.dart';
import 'questions.dart';
import 'schedules.dart';
import 'server.dart';
import 'setup_email.dart';
import 'shared.dart';
import 'source.dart';
import 'switcher_view.dart';
import 'voice.dart';
import 'theme.dart';
import 'worksheets.dart';

export 'theme.dart' show palette;

class VibeApp extends StatefulWidget {
  const VibeApp(this.inbox, this.pick,
      {super.key, this.factory = Worker.new, this.browse = openBrowser});
  final Inbox inbox;
  final Future<Asset?> Function() pick;
  final Worker Function(String) factory;
  final Future<bool> Function(Uri) browse;
  @override
  State<VibeApp> createState() => _VibeAppState();
}

class _VibeAppState extends State<VibeApp> with WidgetsBindingObserver {
  late final servers = Servers(widget.inbox.prefs);
  late final themes = ThemeController(servers.prefs);
  late bool setup = !servers.demo && servers.active == null;
  late Worker? worker = servers.demo || servers.active == null
      ? null
      : widget.factory(servers.active!);
  late final locales = LocaleController(servers.prefs);
  final navigator = GlobalKey<NavigatorState>();
  final coreCallbacks = StreamController<Uri>.broadcast();

  @override
  void initState() {
    super.initState();
    // Registered before the navigator, which would treat a callback as a route.
    WidgetsBinding.instance.addObserver(this);
    locales.addListener(refresh);
    themes.addListener(refresh);
    locales.attach(worker);
    themes.attach(worker);
  }

  void refresh() => setState(() {});

  @override
  Future<bool> didPushRouteInformation(
      RouteInformation routeInformation) async {
    if (!isCoreCallback(routeInformation.uri)) return false;
    coreCallbacks.add(routeInformation.uri);
    return true;
  }

  void signedIn({String? token, CoreSession? core}) {
    final old = worker!;
    final next = Worker(old.origin,
        client: old.client,
        userId: old.userId,
        workspaceId: old.workspaceId,
        token: token,
        core: core);
    core?.onEnded = () {
      if (!mounted || worker != next) return;
      signedOut();
      next.client.close();
    };
    setState(() => worker = next);
    locales.attach(next);
    themes.attach(next);
    unawaited(next.acknowledgePairing());
  }

  /// Returns to the sign-in screen without closing the old worker.
  void signedOut() {
    worker?.onLogout?.call();
    navigator.currentState?.popUntil((route) => route.isFirst);
    setState(() => worker = widget.factory(worker!.origin));
    locales.attach(worker);
    themes.attach(worker);
  }

  Future<void> signOut() async {
    final old = worker!;
    old.onLogout?.call();
    if (widget.inbox.enabled) {
      try {
        await widget.inbox.disable(old).timeout(const Duration(seconds: 10));
      } catch (_) {
        // The registration stays saved for a retry. Sign-out must not wait.
      }
    }
    if (!mounted || worker != old) return;
    signedOut();
    final ended = await old.signOut();
    old.client.close();
    // The browser holds the Core cookie that other Blasto apps share.
    final page = old.core?.logoutUrl;
    var opened = false;
    if (page != null) {
      try {
        opened = await widget.browse(page);
      } catch (_) {
        opened = false;
      }
    }
    if (!ended && !opened) warnSignOut();
  }

  void warnSignOut() {
    final context = navigator.currentContext;
    if (context == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AppLocalizations.of(context)!.signOutUnconfirmed)));
  }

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
    locales.attach(worker);
    themes.attach(worker);
    widget.inbox.load();
    if (mounted) setState(() => setup = false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    coreCallbacks.close();
    worker?.core?.close();
    locales.dispose();
    themes.dispose();
    worker?.client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
      navigatorKey: navigator,
      locale: Locale(locales.language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      debugShowCheckedModeBanner: false,
      onGenerateTitle: (c) => AppLocalizations.of(c)!.appName,
      theme: palette(false),
      darkTheme: palette(true),
      themeMode: themes.mode,
      home: Builder(builder: (context) {
        if (setup || worker != null && worker!.token == null) {
          return Scaffold(
              body: SafeArea(
                  child: Access(servers, connect,
                      key: ValueKey(setup),
                      factory: widget.factory,
                      worker: worker,
                      onAccount: locales.applyAccount,
                      browse: widget.browse,
                      coreCallbacks: coreCallbacks.stream,
                      coreLogin:
                          setup ? null : (session) => signedIn(core: session),
                      login:
                          setup ? null : (token) => signedIn(token: token))));
        }
        return Workspace(
            key: ObjectKey(worker),
            app: widget,
            locales: locales,
            themes: themes,
            worker: worker,
            signOut: signOut,
            switchServer: () => setState(() => setup = true));
      }));
}

class Workspace extends StatefulWidget {
  const Workspace(
      {super.key,
      required this.app,
      required this.locales,
      required this.themes,
      required this.worker,
      required this.signOut,
      required this.switchServer});
  final LocaleController locales;
  final ThemeController themes;
  final VibeApp app;
  final Worker? worker;
  final Future<void> Function() signOut;
  final VoidCallback switchServer;
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> with WidgetsBindingObserver {
  late final switcher = AppSwitcher(api);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(switcher.refresh(resumed: true));
    }
  }

  void switcherChanged() {
    if (switcher.suspended) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      stop();
    }
    setState(() {});
  }

  AppLocalizations get strings => AppLocalizations.of(context)!;
  Inbox get inbox => widget.app.inbox;
  Worker? get api => widget.worker;
  String get storage => 'tree:${inbox.scope}';
  late Project root;
  late final CarVoiceController car;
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
  String projectName(Project p) =>
      p.id == root.id && (p.name.isEmpty || p.name == 'My project')
          ? strings.myProject
          : p.name;
  Project get current => root.find(active);
  PageTab tab = PageTab.workspace;
  FlowMode flow = FlowMode.chat;
  Model? manual, voice;
  Selection get selection => resolve(flow, override: manual);
  Selection get speaker => resolve(flow, override: voice, voice: true);
  final draft = TextEditingController();
  final history = <(String, FlowMode), List<(String, List<Selection>)>>{};
  Conversation? session;
  bool live = false, muted = false, busy = false;
  Object? error;
  @override
  void initState() {
    super.initState();
    final saved = inbox.prefs.getString(storage);
    root =
        saved == null ? Project('root', '') : Project.read(jsonDecode(saved));
    car = CarVoiceController(inbox.prefs, () => current,
        worker: api,
        scope: inbox.scope,
        locales: widget.locales,
        microphoneBusy: () => session != null);
    WidgetsBinding.instance.addObserver(this);
    inbox.onEntitlementRevision = switcher.revisionChanged;
    switcher.addListener(switcherChanged);
    unawaited(switcher.refresh());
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
    WidgetsBinding.instance.removeObserver(this);
    inbox.onEntitlementRevision = null;
    switcher.dispose();
    car.dispose();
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
      error = e;
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> create(Project parent) async {
    var name = '';
    String? starter;
    final options = api?.request('/projects', allowMissing: true);
    final value = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text(strings.newProject),
                scrollable: true,
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(
                      autofocus: true,
                      decoration: InputDecoration(labelText: strings.name),
                      onChanged: (s) => name = s),
                  if (options != null)
                    FutureBuilder<Json>(
                        future: options,
                        builder: (_, snapshot) {
                          final briefs = snapshot.data?['starter_briefs'];
                          if (briefs is! Json) return const SizedBox.shrink();
                          return StatefulBuilder(
                              builder: (_, update) => Wrap(children: [
                                    for (final id in ['blasto', 'guardrail'])
                                      if (briefs[id] is String)
                                        ChoiceChip(
                                            label: Text(id == 'blasto'
                                                ? strings.starterBlasto
                                                : strings.starterGuardrail),
                                            selected: starter == briefs[id],
                                            onSelected: (on) => update(() =>
                                                starter =
                                                    on ? briefs[id] : null)),
                                  ]));
                        }),
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(strings.cancel)),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, name.trim()),
                      child: Text(strings.create))
                ]));
    if (value == null || value.isEmpty || !mounted) return;
    final child = Project(newId(), value);
    root = root.add(parent.id, child: child);
    save();
    select(child);
    draft.text = starter ?? '';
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
                        title: Text(strings.deletePrompt(projectName(p))),
                        content: Text(strings.deleteWarning),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(c),
                              child: Text(strings.cancel)),
                          FilledButton(
                              onPressed: () => Navigator.pop(c, true),
                              child: Text(strings.delete))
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
            title: Text(projectName(p),
                maxLines: 2, overflow: TextOverflow.ellipsis),
            onTap: () {
              if (!wide) Navigator.pop(context);
              select(p);
            },
            trailing: PopupMenuButton<String>(
                tooltip: strings.manage(projectName(p)),
                onSelected: (s) {
                  if (!wide) Navigator.pop(context);
                  if (s == 'add') {
                    create(p);
                  } else if (s == 'schedules') {
                    Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                            builder: (_) =>
                                SchedulesView(api, projectId: p.id)));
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
                      PopupMenuItem(
                          value: 'add', child: Text(strings.addProject)),
                      PopupMenuItem(value: 'vcs', child: Text(strings.repos)),
                      if (api != null) ...[
                        PopupMenuItem(
                            value: 'schedules', child: Text(strings.schedules)),
                        PopupMenuItem(
                            value: 'sharing',
                            child: Text(strings.projectSharing)),
                        PopupMenuItem(
                            value: 'activity', child: Text(strings.activity))
                      ],
                      if (depth > 0)
                        PopupMenuItem(
                            value: 'delete', child: Text(strings.delete))
                    ])));
    for (final child in p.subprojects) {
      yield* nodes(child, wide, depth + 1);
    }
  }

  String? ideaBrief;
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
                    draft.text = ideaBrief ?? '';
                    ideaBrief = null;
                  });
                },
        );
    return [
      link(strings.schedules, Icons.schedule,
          SchedulesView(api, projectId: active)),
      link(strings.ideaGenerator, Icons.lightbulb_outline,
          IdeaGenerator(api, onBrief: (brief) => ideaBrief = brief)),
      link(strings.planningWorksheets, Icons.checklist,
          Worksheets(api, demoSheets)),
      link(
        strings.learnedContext,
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
                projectId: project?.id ?? '', name: project == null ? '' : projectName(project))));
  }

  Widget projects(bool wide) => SafeArea(
          child: ListView(children: [
        ListTile(
            title: Text(strings.projects),
            trailing: IconButton(
                tooltip: strings.newProject,
                onPressed: () {
                  if (!wide) Navigator.pop(context);
                  create(current);
                },
                icon: const Icon(Icons.create_new_folder_outlined))),
        if (api != null)
          ListTile(
              leading: const Icon(Icons.people_outline),
              title: Text(strings.sharedWithMe),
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
            label: Text(strings.addAsset)),
        for (final a in current.assets)
          Card(
              child: ExpansionTile(
                  title: Text(a.name),
                  subtitle: Text('${switch (a.type) {
                    'audio' => strings.audio,
                    'image' => strings.image,
                    'video' => strings.video,
                    _ => strings.file
                  }} · ${a.mime} · ${a.bytes}'),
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
                    child: Text(strings.remove))
              ]))
      ]);
  Widget notifications() => ListView(children: [
        TextButton(
            onPressed: () => inbox.read(), child: Text(strings.markRead)),
        if (inbox.items.isEmpty) Center(child: Text(strings.noNotifications)),
        for (final n in inbox.items)
          ListTile(
              leading: pill(n.count, const Icon(Icons.notifications_outlined)),
              title: Text(n.title),
              subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(n.body),
                    if (n.sentTime case final time?)
                      Text(formatDateTime(time, strings.localeName)),
                  ]),
              onTap: () => inbox.open(n))
      ]);
  Widget settings() => ListView(padding: const EdgeInsets.all(16), children: [
        ListTile(
            leading: const Icon(Icons.help_outline),
            title: Text(strings.helpOpen),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => HelpScreen(api)))),
        ListTile(
            title: Text(api?.origin ?? strings.offline),
            subtitle: Text(strings.switchServer),
            onTap: busy ? null : widget.switchServer),
        if (api != null)
          ListTile(
              leading: const Icon(Icons.logout),
              title: Text(api?.core == null
                  ? strings.signOut
                  : strings.signOutEverywhere),
              onTap: busy ? null : () => run(widget.signOut)),
        DropdownButtonFormField<String>(
            decoration: InputDecoration(labelText: strings.language),
            isExpanded: true,
            key: ValueKey(widget.locales.preference),
            initialValue: widget.locales.preference ?? 'system',
            items: [
              DropdownMenuItem(
                  value: 'system', child: Text(strings.systemDefault)),
              DropdownMenuItem(value: 'en', child: Text(strings.english)),
              DropdownMenuItem(value: 'es', child: Text(strings.spanish)),
            ],
            onChanged: widget.locales.select),
        ListTile(
            title: Text(strings.appearance),
            trailing: DropdownButton<String>(
                value: widget.themes.preference,
                items: [
                  DropdownMenuItem(
                      value: 'system', child: Text(strings.systemTheme)),
                  DropdownMenuItem(
                      value: 'light', child: Text(strings.lightTheme)),
                  DropdownMenuItem(
                      value: 'dark', child: Text(strings.darkTheme)),
                ],
                onChanged: widget.themes.select)),
        ListTile(
            leading: const Icon(Icons.directions_car_outlined),
            title: Text(strings.carTitle),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => CarVoiceModeScreen(car)))),
        ListTile(
            title: const Text(storageTitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openDetails(storageTitle,
                StorageView(api, demoConfig, (config) => demoConfig = config))),
        SwitchListTile(
            title: Text(strings.pushNotifications),
            subtitle: Text(api == null
                ? strings.connectPush
                : [
                    strings.pendingPermission,
                    strings.granted,
                    strings.denied
                  ][inbox.permission.index]),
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
              title: Text(page.localizedTitle(strings)),
              trailing: const Icon(Icons.chevron_right),
              onTap: api == null && page != EmailPage.setup
                  ? null
                  : () => page.open(context, api)),
        ...tools()
      ]);
  String speed(Model model) => switch (model.speed) {
        'fast' => strings.fast,
        'deep' => strings.deep,
        _ => strings.standard
      };
  String details(Selection item) =>
      '${item.model.family} · ${speed(item.model)} · ${item.auto ? strings.automatic : strings.manual}';
  String label(Selection item) => '${item.model.id} · ${details(item)}';

  Widget picker(bool audio) {
    final selected = audio ? speaker : selection;
    return ListTile(
        dense: true,
        leading: Icon(audio ? Icons.graphic_eq : Icons.auto_awesome_outlined),
        title: Text(selected.model.id),
        subtitle: Text(details(selected)),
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
                            title: Text(m?.id ?? strings.automatic),
                            subtitle: Text(m == null
                                ? label(resolve(flow, voice: audio))
                                : '${m.family} · ${speed(m)}'),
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
  List<Selection> get metadata =>
      [selection, if (flow == FlowMode.voice) speaker];
  List<(String, List<Selection>)> get messages =>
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
    if (car.busy) {
      throw StateError(strings.carActive);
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
        final binding = current.binding;
        final worker = api;
        final repositoryActions = flow == FlowMode.code &&
                worker != null &&
                binding != null &&
                binding.valid &&
                binding.provider == VcsProvider.github
            ? _RepositoryActions(
                key: ValueKey((worker, active, binding.repo)),
                worker: worker,
                project: active,
                repo: binding.repo,
                draft: draft)
            : null;
        final controls = Column(mainAxisSize: MainAxisSize.min, children: [
          Wrap(spacing: 6, alignment: WrapAlignment.center, children: [
            for (final f in FlowMode.values)
              ChoiceChip(
                  showCheckmark: false,
                  label: pill(
                      inbox.unread(
                          project: active, tab: PageTab.workspace, flow: f),
                      Text([
                        strings.chat,
                        strings.code,
                        strings.voice
                      ][f.index])),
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
          if (repositoryActions != null) repositoryActions,
          if (audio) ...[
            picker(true),
            Wrap(alignment: WrapAlignment.center, children: [
              FilledButton(
                  onPressed:
                      busy ? null : () => live ? setState(stop) : run(start),
                  child: Text(live ? strings.stop : strings.start)),
              TextButton(
                  onPressed: live
                      ? () => setState(() {
                            muted = !muted;
                            session?.muted = muted;
                          })
                      : null,
                  child: Text(muted ? strings.unmute : strings.mute))
            ]),
            Text(api == null ? strings.demoTranscript : strings.transcript)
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
                      subtitle: Text(entry.$2.map(label).join('\n'))));
            });
        final composer = Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
                controller: draft,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                    hintText: audio
                        ? strings.addTranscript
                        : strings.message(projectName(current)),
                    suffixIcon: IconButton(
                        tooltip: strings.send,
                        icon: const Icon(Icons.arrow_upward),
                        onPressed: busy ? null : () => run(send)))));
        final compact = size.maxHeight < (audio ? 430 : 280) ||
            repositoryActions != null && size.maxHeight < 380 ||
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
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 840;
    final compact = width < 650 || MediaQuery.textScalerOf(context).scale(15) > 22;
    void showContext() => openDetails(projectName(current),
        ContextView(api, current, demoNotes.putIfAbsent(active, () => [])));

    if (switcher.suspended) {
      final renewal = switcher.renewal;
      return Scaffold(
          appBar: AppBar(
              centerTitle: false,
              titleSpacing: 4,
              title: SwitcherMark(switcher)),
          body: SafeArea(
              child: ListView(padding: const EdgeInsets.all(24), children: [
            Text(strings.billingTitle, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text(strings.billingBody),
            if (renewal != null)
              FilledButton(
                  onPressed: () => widget.app.browse(renewal),
                  child: Text(strings.billingRenew)),
            TextButton(
                onPressed: () => switcher.refresh(),
                child: Text(strings.switcher_retry)),
            TextButton(onPressed: widget.signOut, child: Text(strings.signOut))
          ])));
    }
    final labels = [
      strings.workspace,
      strings.assets,
      strings.vcs,
      strings.notifications,
      strings.settings
    ];
    const icons = [
      Icons.forum_outlined,
      Icons.attach_file,
      Icons.account_tree_outlined,
      Icons.notifications_outlined,
      Icons.settings_outlined
    ];
    return Scaffold(
        drawer: wide ? null : Drawer(child: projects(false)),
        appBar: AppBar(
            automaticallyImplyLeading: false,
            centerTitle: false,
            toolbarHeight: 56,
            titleSpacing: 4,
            backgroundColor: Theme.of(context).cardColor,
            shape: Border(
                bottom: BorderSide(color: Theme.of(context).dividerColor)),
            title: Row(children: [
              if (compact)
                Flexible(child: SwitcherMark(switcher))
              else
                SwitcherMark(switcher),
              if (!compact)
                Expanded(child: Text(projectName(current),
                    maxLines: 1, overflow: TextOverflow.ellipsis))
            ]),
            actions: [
              if (!wide) const DrawerButton(),
              if (api == null)
                Text(strings.demo)
              else
                IconButton(
                    tooltip: strings.activity,
                    onPressed: () => openPanel(ProjectPanel.activity, current),
                    icon: const Icon(Icons.history)),
              if (compact)
                IconButton(
                    tooltip: strings.projectContext,
                    onPressed: showContext,
                    icon: const Icon(Icons.hub_outlined))
              else
                TextButton.icon(
                    onPressed: showContext,
                    icon: const Icon(Icons.hub_outlined),
                    label: Text(strings.projectContext)),
              IconButton(
                  tooltip: strings.inbox,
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
            if (compact)
              Text(projectName(current), maxLines: 1, overflow: TextOverflow.ellipsis),
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              ListTile(
                  title: Text(switch (error) {
                    StateError(message: 'Microphone access required') =>
                      strings.microphone,
                    StateError(message: 'Push token unavailable') =>
                      strings.pushError,
                    _ => strings.requestFailed
                  },
                      style: TextStyle(
                          color: BlastoTokens.of(context)
                              .status(StatusTone.danger)
                              .text)),
                  trailing: IconButton(
                      onPressed: () => setState(() => error = null),
                      icon: const Icon(Icons.close))),
            Expanded(
                child: switch (tab) {
              PageTab.workspace => workspace(),
              PageTab.assets => assets(),
              PageTab.vcs => SourceView(
                  key: ValueKey((active, current.binding, strings.localeName)),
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

class _RepositoryActions extends StatefulWidget {
  const _RepositoryActions(
      {required super.key,
      required this.worker,
      required this.project,
      required this.repo,
      required this.draft});

  final Worker worker;
  final String project, repo;
  final TextEditingController draft;

  @override
  State<_RepositoryActions> createState() => _RepositoryActionsState();
}

class _RepositoryActionsState extends State<_RepositoryActions> {
  late final status = widget.worker.repositoryStatus(widget.project, widget.repo);

  @override
  Widget build(BuildContext context) => FutureBuilder<RepositoryStatus>(
        future: status,
        builder: (context, snapshot) {
          final strings = AppLocalizations.of(context)!;
          final label = switch (snapshot.data) {
            RepositoryStatus.missing => strings.specMissing,
            RepositoryStatus.blastoOnly => strings.blastoSpecMissing,
            RepositoryStatus.specOnly => strings.specPresent,
            RepositoryStatus.blastoAndSpec => strings.blastoSpecPresent,
            _ => null,
          };
          if (label == null) return const SizedBox.shrink();
          final generate = snapshot.data == RepositoryStatus.missing ||
              snapshot.data == RepositoryStatus.blastoOnly;
          return Wrap(
            spacing: 8,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              StatusPill(label,
                  tone: generate ? StatusTone.warning : StatusTone.success),
              ActionChip(
                label: Text(generate ? strings.generateSpec : strings.checkSpec),
                onPressed: () {
                  final prompt = generate
                      ? strings.generateSpecPrompt(widget.repo)
                      : strings.checkSpecPrompt(widget.repo);
                  final draft = widget.draft;
                  if (draft.text.startsWith(prompt)) return;
                  draft.text = draft.text.isEmpty
                      ? prompt
                      : '$prompt\n\n${draft.text}';
                },
              ),
            ],
          );
        },
      );
}

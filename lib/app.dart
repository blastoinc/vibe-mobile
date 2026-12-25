import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'access.dart';
import 'app_switcher.dart';
import 'car_voice.dart';
import 'chat.dart';
import 'context.dart';
import 'core_sso.dart';
import 'core/i18n/date_time_format.dart';
import 'core/i18n/locale_controller.dart';
import 'core/theme/theme_controller.dart';
import 'domain.dart';
import 'features.dart';
import 'help.dart';
import 'ideas.dart';
import 'l10n/app_localizations.dart';
import 'project_panel.dart';
import 'push.dart';
import 'questions.dart';
import 'repo_picker.dart';
import 'schedules.dart';
import 'server.dart';
import 'sessions.dart';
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
      {super.key,
      this.factory = Worker.new,
      this.browse = openBrowser,
      this.features = const {}});
  final Set<Feature> features;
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
  String get goneKey => 'coding-deleted:${inbox.scope}';
  String get legacyKey => 'coding-lifecycle-legacy:${inbox.scope}';
  late final Set<String> deletedJobs;
  late bool legacyLifecycle;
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
          : p.name.isEmpty
              ? strings.newSession
              : p.name;
  Project get current => root.find(active);
  PageTab tab = PageTab.workspace;
  FlowMode flow = FlowMode.chat;
  Model? manual, voice;
  Selection get selection => resolve(flow, override: manual);
  Selection get speaker => resolve(flow, override: voice, voice: true);
  final draft = TextEditingController();
  final frame = GlobalKey<ScaffoldState>(), field = GlobalKey();
  final history = <String, List<ChatMessage>>{};
  final attached = <Asset>[];
  String? sending;
  bool rail = true, showArchived = false;
  bool has(Feature feature) => widget.app.features.contains(feature);
  Conversation? session;
  bool live = false, muted = false, busy = false;
  Object? error;
  @override
  void initState() {
    super.initState();
    final saved = inbox.prefs.getString(storage);
    root =
        saved == null ? Project('root', '') : Project.read(jsonDecode(saved));
    deletedJobs = {...?inbox.prefs.getStringList(goneKey)};
    legacyLifecycle = inbox.prefs.getBool(legacyKey) ?? false;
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
    unawaited(loadJobs());
  }

  Future<void> loadJobs() async {
    final worker = api;
    if (worker == null) return;
    final jobs = await worker.codingJobs(Worker.codingProject,
        includeArchived: showArchived);
    if (!mounted || api != worker) return;
    var next = root;
    var changed = false;
    for (final job in jobs) {
      if (deletedJobs.contains(job.id)) continue;
      if (!next.all.any((p) => p.id == job.id)) {
        next = next.add(next.id,
            child: Project(job.id, job.title,
                archivedAt: legacyLifecycle ? null : job.archivedAt));
        changed = true;
      } else if (!legacyLifecycle &&
          next.find(job.id).archivedAt != job.archivedAt) {
        next = next.archive(job.id, job.archivedAt);
        changed = true;
      }
    }
    if (!changed) return;
    root = next;
    save();
    if (mounted) setState(() {});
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
    leave();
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
    var repo = '';
    String? starter;
    final form = GlobalKey<FormState>();
    final options = api?.request('/projects', allowMissing: true);
    final value = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text(strings.newProject),
                scrollable: true,
                content: Form(
                    key: form,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      TextField(
                          autofocus: true,
                          decoration: InputDecoration(labelText: strings.name),
                          onChanged: (s) => name = s),
                      const SizedBox(height: 12),
                      RepoPicker(
                          worker: api,
                          project: parent.id,
                          labelText: strings.repoOptional,
                          hintText: strings.ownerRepo,
                          validator: (_) => repo.trim().isEmpty ||
                                  RepoBinding(VcsProvider.github, repo.trim())
                                      .valid
                              ? null
                              : strings.enterRepo,
                          onChanged: (s) => repo = s.trim()),
                      if (options != null)
                        FutureBuilder<Json>(
                            future: options,
                            builder: (_, snapshot) {
                              final briefs = snapshot.data?['starter_briefs'];
                              if (briefs is! Json) {
                                return const SizedBox.shrink();
                              }
                              return StatefulBuilder(
                                  builder: (_, update) => Wrap(children: [
                                        for (final id in [
                                          'blasto',
                                          'guardrail'
                                        ])
                                          if (briefs[id] is String)
                                            ChoiceChip(
                                                label: Text(id == 'blasto'
                                                    ? strings.starterBlasto
                                                    : strings.starterGuardrail),
                                                selected: starter == briefs[id],
                                                onSelected: (on) => update(() =>
                                                    starter = on
                                                        ? briefs[id]
                                                        : null)),
                                      ]));
                            }),
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(strings.cancel)),
                  FilledButton(
                      onPressed: () {
                        if (form.currentState!.validate()) {
                          Navigator.pop(c, name.trim());
                        }
                      },
                      child: Text(strings.create))
                ]));
    if (value == null || value.isEmpty || !mounted) return;
    final child = Project(newId(), value);
    root = root.add(parent.id, child: child);
    final binding = RepoBinding(VcsProvider.github, repo.trim());
    if (binding.valid) root = root.bind(child.id, binding);
    save();
    select(child);
    draft.text = starter ?? '';
  }

  /// Clears what belongs to the session on screen.
  void leave() {
    draft.clear();
    attached.clear();
    error = null;
  }

  void select(Project p) {
    stop();
    leave();
    active = p.id;
    tab = PageTab.workspace;
    inbox.read(active);
  }

  /// Opens an untitled session on the current repository.
  void startSession() {
    frame.currentState?.closeDrawer();
    showArchived = false;
    final binding = current.binding;
    final spare = root.all
        .where((p) =>
            p.id != root.id &&
            p.name.isEmpty &&
            p.assets.isEmpty &&
            p.subprojects.isEmpty &&
            (history[p.id]?.isEmpty ?? true) &&
            p.linkedBotThreads.isEmpty &&
            p.syncedContextEntries.isEmpty &&
            p.references.isEmpty &&
            !p.archived)
        .firstOrNull;
    final next = spare ?? Project(newId(), '');
    if (spare == null) root = root.add(root.id, child: next);
    root = root.bind(next.id, binding);
    save();
    select(next);
  }

  Future<void> remove(Project p) async {
    if (await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                        title: Text(strings.deleteSession),
                        content:
                            Text(strings.confirmDeleteSession(projectName(p))),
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
    if (api != null) {
      try {
        await api!.deleteCodingJob(Worker.codingProject, p.id);
      } on WorkerError catch (error) {
        if (error.status != 404) {
          if (mounted) setState(() => this.error = error);
          return;
        }
        markLegacyLifecycle();
        deletedJobs.add(p.id);
        inbox.prefs.setStringList(goneKey, deletedJobs.toList());
      } catch (error) {
        if (mounted) setState(() => this.error = error);
        return;
      }
    }
    if (!mounted) return;
    final ids = p.ids.toSet();
    root = root.remove(p.id);
    save();
    history.removeWhere((k, _) => ids.contains(k));
    if (ids.contains(active)) leaveGone();
    inbox.prune(ids);
    if (mounted) setState(() {});
  }

  Future<void> setArchived(String id, bool archived) async {
    if (id == root.id) return;
    await run(() async {
      String? stamp;
      if (api != null) {
        try {
          final result = archived
              ? await api!.archiveCodingJob(Worker.codingProject, id)
              : await api!.unarchiveCodingJob(Worker.codingProject, id);
          final job = result['job'];
          stamp = job is Json ? job['archived_at'] as String? : null;
        } on WorkerError catch (error) {
          if (error.status != 404) rethrow;
          markLegacyLifecycle();
        }
      }
      root = root.archive(
          id,
          archived
              ? (stamp != null && stamp.isNotEmpty
                  ? stamp
                  : DateTime.now().toUtc().toIso8601String())
              : null);
      save();
      if (archived && active == id) leaveGone();
      if (!archived && showArchived) showArchived = false;
    });
  }

  void markLegacyLifecycle() {
    if (legacyLifecycle) return;
    legacyLifecycle = true;
    inbox.prefs.setBool(legacyKey, true);
  }

  void leaveGone() {
    showArchived = false;
    final next =
        root.all.where((p) => !p.archived && p.id != active).lastOrNull;
    if (next != null) {
      select(next);
      return;
    }
    startSession();
  }

  void toggleArchived() {
    frame.currentState?.closeDrawer();
    setState(() => showArchived = !showArchived);
    unawaited(loadJobs());
    if (!showArchived && current.archived) leaveGone();
  }

  Widget pill(int count, Widget child) =>
      Badge(isLabelVisible: count > 0, label: Text('$count'), child: child);
  Widget sessions() => SessionList(
      switcher: switcher,
      active: tab == PageTab.workspace ? active : null,
      demo: api == null,
      settings: tab == PageTab.settings,
      archived: showArchived,
      items: [
        for (final p in [...root.all].reversed)
          (
            id: p.id,
            title: projectName(p),
            unread: inbox.unread(project: p.id) > 0,
            removable: p.id != root.id,
            archived: p.archived
          )
      ],
      onNew: startSession,
      onSelect: (id) {
        frame.currentState?.closeDrawer();
        select(root.find(id));
        unawaited(openJob(id));
      },
      onDelete: (id) => remove(root.find(id)),
      onArchive: (id) => setArchived(id, true),
      onRestore: (id) => setArchived(id, false),
      onArchived: toggleArchived,
      onSettings: () {
        frame.currentState?.closeDrawer();
        show(PageTab.settings);
      });

  Future<void> openJob(String id) async {
    final worker = api;
    if (worker == null) return;
    final job = await worker.codingJob(Worker.codingProject, id);
    if (!mounted || api != worker || job == null || legacyLifecycle) return;
    if (root.all.any((p) => p.id == id) &&
        root.find(id).archivedAt != job.archivedAt) {
      root = root.archive(id, job.archivedAt);
      save();
      setState(() {});
    }
  }

  void show(PageTab page) => setState(() {
        if (page != PageTab.workspace) stop();
        error = null;
        tab = page;
      });

  String? ideaBrief;
  final demoContext = DemoContext();
  final demoSheets = <Json>[];
  Future<void> openTool(Widget screen) async {
    final project = await Navigator.push<Project>(
        context, MaterialPageRoute(builder: (_) => screen));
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
  }

  /// Entry points for surfaces that are hidden by default.
  List<Widget> extras() {
    Widget? link(Feature feature, String title, VoidCallback? open) =>
        has(feature)
            ? ListTile(title: Text(title), onTap: busy || live ? null : open)
            : null;
    return [
      link(Feature.subprojects, strings.newProject, () => create(current)),
      link(Feature.assets, strings.assets, () => show(PageTab.assets)),
      link(Feature.inbox, strings.inbox, () => show(PageTab.notifications)),
      link(
          Feature.context,
          strings.projectContext,
          () => openDetails(
              projectName(current),
              ContextView(api, current,
                  demoNotes.putIfAbsent(active, () => [])))),
      link(Feature.schedules, strings.schedules,
          () => openTool(SchedulesView(api, projectId: active))),
      link(
          Feature.ideas,
          strings.ideaGenerator,
          () => openTool(
              IdeaGenerator(api, onBrief: (brief) => ideaBrief = brief))),
      link(Feature.worksheets, strings.planningWorksheets,
          () => openTool(Worksheets(api, demoSheets))),
      link(Feature.learnedContext, strings.learnedContext,
          () => openTool(SystemContextScreen(api, demoContext))),
      if (api != null) ...[
        link(Feature.sharing, strings.sharedWithMe,
            () => openPanel(ProjectPanel.shared)),
        link(Feature.sharing, strings.projectSharing,
            () => openPanel(ProjectPanel.sharing, current)),
        link(Feature.activity, strings.activity,
            () => openPanel(ProjectPanel.activity, current)),
        link(Feature.emailAdmin, EmailPage.admin.localizedTitle(strings),
            () => EmailPage.admin.open(context, api)),
      ],
      link(
          Feature.storage,
          storageTitle,
          () => openDetails(storageTitle,
              StorageView(api, demoConfig, (config) => demoConfig = config))),
    ].nonNulls.toList();
  }

  void openPanel(ProjectPanel panel, [Project? project]) {
    Navigator.push(
        context,
        MaterialPageRoute<void>(
            builder: (_) => ProjectPanelView(api!, panel,
                projectId: project?.id ?? '', name: project == null ? '' : projectName(project))));
  }

  Future<Asset?> attach() async {
    final id = active;
    final file = await widget.app.pick();
    if (file == null || !mounted) return null;
    await api?.request('/assets',
        data: {'projectId': id, 'id': file.id}, upload: file);
    if (!mounted) return null;
    root = root.add(id, asset: file);
    save();
    if (id == active) attached.add(file);
    return file;
  }

  Future<void> detach(Asset file) async {
    final id = active;
    await api
        ?.request('/assets/remove', data: {'projectId': id, 'id': file.id});
    if (!mounted) return;
    root = root.remove(file.id);
    attached.removeWhere((a) => a.id == file.id);
    save();
  }

  Widget assets() => ListView(padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(
            onPressed: busy ? null : () => run(attach),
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
                    onPressed: busy ? null : () => run(() => detach(a)),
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
  Widget settings() {
    const inset = EdgeInsets.symmetric(horizontal: 12);
    return ChatColumn(
        child: ListView(padding: const EdgeInsets.all(12), children: [
      ListTile(
          contentPadding: inset,
          title: Text(strings.appearance),
          subtitle: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  expandedInsets: EdgeInsets.zero,
                  segments: [
                    ButtonSegment(
                        value: 'system', label: Text(strings.systemTheme)),
                    ButtonSegment(
                        value: 'light', label: Text(strings.lightTheme)),
                    ButtonSegment(
                        value: 'dark', label: Text(strings.darkTheme)),
                  ],
                  selected: {widget.themes.preference},
                  onSelectionChanged: (value) =>
                      widget.themes.select(value.single)))),
      ListTile(
          contentPadding: inset,
          title: Text(strings.language),
          subtitle: DropdownButton<String>(
              isExpanded: true,
              value: widget.locales.preference ?? 'system',
              underline: const SizedBox.shrink(),
              items: [
                DropdownMenuItem(
                    value: 'system', child: Text(strings.systemDefault)),
                DropdownMenuItem(value: 'en', child: Text(strings.english)),
                DropdownMenuItem(value: 'es', child: Text(strings.spanish)),
              ],
              onChanged: widget.locales.select)),
      ListTile(
          contentPadding: inset,
          title: Text(strings.workspace),
          subtitle: Text(
              api == null ? strings.offline : Uri.parse(api!.origin).authority),
          trailing: const Icon(Icons.chevron_right),
          onTap: busy ? null : widget.switchServer),
      if (api != null)
        ListTile(
            contentPadding: inset,
            title: Text(api?.core == null
                ? strings.signOut
                : strings.signOutEverywhere),
            onTap: busy ? null : () => run(widget.signOut)),
      ExpansionTile(
          tilePadding: inset,
          shape: const Border(),
          title: Text(strings.more),
          children: [
            SwitchListTile(
                contentPadding: inset,
                title: Text(strings.pushNotifications),
                subtitle: inbox.permission == Permission.denied
                    ? Text(strings.denied)
                    : null,
                value: inbox.enabled,
                onChanged: api == null || busy
                    ? null
                    : (on) => run(
                        () => on ? inbox.enable(api!) : inbox.disable(api!))),
            for (final page in [EmailPage.preferences, EmailPage.setup])
              if (api != null || page == EmailPage.setup)
                ListTile(
                    contentPadding: inset,
                    title: Text(page.localizedTitle(strings)),
                    onTap: () => page.open(context, api)),
            ListTile(
                contentPadding: inset,
                title: Text(strings.carTitle),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => CarVoiceModeScreen(car)))),
            ListTile(
                contentPadding: inset,
                title: Text(strings.helpOpen),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => HelpScreen(api)))),
            ...extras()
          ]),
    ]));
  }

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
    return ComposerPill(
        audio ? strings.voice : strings.model, selected.model.id,
        suffix: speed(selected.model),
        onTap: live ? null : () => pickModel(audio));
  }

  void pickModel(bool audio) => showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 480),
      builder: (sheet) => StatefulBuilder(
          builder: (_, update) => ModelSheet(
              models: audio ? voices : models,
              selected: audio ? voice : manual,
              automatic: label(resolve(flow, voice: audio)),
              describe: (m) => '${m.family} · ${speed(m)}',
              flow: audio ? null : flow,
              onFlow: (value) {
                setState(() {
                  stop();
                  flow = value;
                });
                update(() {});
              },
              onModel: (m) {
                setState(() => audio ? voice = m : manual = m);
                Navigator.pop(sheet);
              })));

  Json get options => {
        'projectId': active,
        'flow': flow.name,
        'model': selection.model.id,
        if (flow == FlowMode.voice) 'voice': speaker.model.id
      };
  List<Selection> get metadata =>
      [selection, if (flow == FlowMode.voice) speaker];
  List<ChatMessage> get messages => history.putIfAbsent(active, () => []);
  Future<void> send() async {
    if (current.archived) return;
    final text = draft.text.trim();
    if (text.isEmpty) return;
    final list = messages, details = metadata;
    draft.clear();
    if (active != root.id && current.name.isEmpty) {
      root = root.rename(active, sessionTitle(text));
      save();
    }
    setState(() {
      attached.clear();
      list.insert(0, ChatMessage(text, details, mine: true));
    });
    if (api != null) {
      sending = active;
      final Json reply;
      try {
        reply = await api!
            .request('/${flow.name}', data: {...options, 'message': text});
      } finally {
        sending = null;
      }
      if (reply['reply'] is String) {
        list.insert(0, ChatMessage(reply['reply'], details));
      }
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
          setState(() => list.insert(0, ChatMessage(text, details)));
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

  Widget transcript() {
    final list = messages;
    final waiting = sending == active ? 1 : 0;
    // Short conversations start at the top and long ones open at the end.
    return Align(
        alignment: Alignment.topCenter,
        child: ListView.builder(
            reverse: true,
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            itemCount: list.length + waiting,
            itemBuilder: (_, i) {
              if (i < waiting) {
                return ChatColumn(child: StatusLine(strings.working));
              }
              final entry = list[i - waiting];
              final next = i == waiting ? null : list[i - waiting - 1];
              return ChatColumn(
                  child: MessageView(entry,
                      caption: identical(next?.selections, entry.selections)
                          ? null
                          : entry.selections.map(label).join('\n')));
            }));
  }

  void openRepository() => show(PageTab.vcs);

  Widget composer(bool roomy) {
    final audio = flow == FlowMode.voice;
    final typing = !audio || api == null && live && !muted;
    final binding = current.binding;
    final bound = binding != null && binding.valid;
    final split = roomy || BlastoTokens.of(context).dark;
    final repo = !bound
        ? strings.repository
        : roomy
            ? binding.repo
            : binding.repo.split('/').last;
    final style = TextStyle(
        fontSize: 16, height: 1.5, color: BlastoTokens.of(context).muted);
    return ComposerFrame(
        field: typing
            ? TextField(
                key: field,
                controller: draft,
                minLines: 1,
                maxLines: 6,
                style: const TextStyle(fontSize: 16, height: 1.5),
                decoration: InputDecoration(
                    isCollapsed: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintStyle: style,
                    hintText: audio
                        ? strings.addTranscript
                        : messages.isEmpty
                            ? strings.messageVibe
                            : strings.replyVibe))
            : Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    !live
                        ? strings.voice
                        : api == null
                            ? strings.demoTranscript
                            : strings.transcript,
                    style: style)),
        leading: [
          if (!audio)
            IconButton(
                tooltip: strings.attach,
                icon: const Icon(Icons.attach_file, size: 20),
                onPressed: busy ? null : () => run(attach))
        ],
        pills: [
          if (!audio) ...[
            ComposerPill(
                strings.repository,
                bound && !split
                    ? '$repo · ${binding.defaultBranch}'
                    : repo,
                icon: Icons.folder_outlined,
                onTap: busy ? null : openRepository),
            if (bound && split)
              ComposerPill(strings.defaultBranch, binding.defaultBranch,
                  icon: Icons.fork_right,
                  onTap: busy ? null : openRepository)
          ]
        ],
        models: [
          picker(false),
          if (audio) picker(true)
        ],
        actions: [
          if (audio && live)
            IconButton(
                tooltip: muted ? strings.unmute : strings.mute,
                icon: Icon(muted ? Icons.mic_off : Icons.mic_none, size: 20),
                onPressed: () => setState(() {
                      muted = !muted;
                      session?.muted = muted;
                    })),
          if (audio)
            RoundAction(
                live ? strings.stop : strings.start,
                live ? Icons.stop : Icons.mic,
                busy ? null : () => live ? setState(stop) : run(start)),
          if (typing)
            RoundAction(strings.send, Icons.arrow_upward,
                busy || current.archived ? null : () => run(send)),
        ]);
  }

  Widget workspace() => LayoutBuilder(builder: (context, size) {
        final binding = current.binding;
        final worker = api;
        final gap = size.maxWidth >= 700 ? 28.0 : 12.0;
        return Column(children: [
          Expanded(child: transcript()),
          // Large text or a short window scrolls the composer.
          ConstrainedBox(
              constraints: BoxConstraints(maxHeight: size.maxHeight),
              child: SingleChildScrollView(
                  reverse: true,
                  padding: EdgeInsets.fromLTRB(gap, 0, gap, 12),
                  child: ChatColumn(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                        if (error != null) problem(),
                        if (current.archived)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(children: [
                                Expanded(
                                    child: Text(strings.archivedSession,
                                        style: TextStyle(
                                            color: BlastoTokens.of(context)
                                                .muted))),
                                TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => setArchived(active, false),
                                    child: Text(strings.restore))
                              ])),
                        if (has(Feature.blastoSpec) &&
                            flow == FlowMode.code &&
                            worker != null &&
                            binding != null &&
                            binding.valid &&
                            binding.provider == VcsProvider.github)
                          _RepositoryActions(
                              key: ValueKey((worker, active, binding.repo)),
                              worker: worker,
                              project: active,
                              repo: binding.repo,
                              draft: draft),
                        if (attached.isNotEmpty)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Wrap(spacing: 8, children: [
                                for (final file in attached)
                                  InputChip(
                                      label: Text(file.name),
                                      deleteButtonTooltipMessage:
                                          strings.remove,
                                      onDeleted: busy
                                          ? null
                                          : () => run(() => detach(file)))
                              ])),
                        composer(size.maxWidth >= 700)
                      ])))),
        ]);
      });

  Widget problem() => Row(children: [
        Expanded(
            child: Semantics(
                liveRegion: true,
                child: Text(
                    switch (error) {
                      StateError(message: 'Microphone access required') =>
                        strings.microphone,
                      StateError(message: 'Push token unavailable') =>
                        strings.pushError,
                      _ => strings.requestFailed
                    },
                    style: TextStyle(
                        color: BlastoTokens.of(context)
                            .status(StatusTone.danger)
                            .text)))),
        IconButton(
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            onPressed: () => setState(() => error = null),
            icon: const Icon(Icons.close, size: 20))
      ]);

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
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
    final tokens = BlastoTokens.of(context);
    final home = tab == PageTab.workspace;
    final docked = wide && rail;
    final page = Scaffold(
        key: frame,
        drawer: wide
            ? null
            : Drawer(
                width: math.min(304, MediaQuery.sizeOf(context).width * .84),
                child: sessions()),
        appBar: AppBar(
            automaticallyImplyLeading: false,
            centerTitle: !wide,
            toolbarHeight: 56,
            titleSpacing: 4,
            shape: tokens.dark
                ? Border(bottom: BorderSide(color: tokens.line))
                : null,
            leading: !home
                ? BackButton(onPressed: () => show(PageTab.workspace))
                : IconButton(
                    tooltip: MaterialLocalizations.of(context)
                        .openAppDrawerTooltip,
                    icon: wide
                        ? Transform.flip(
                            flipX: true,
                            child: const Icon(Icons.view_sidebar_outlined))
                        : const Icon(Icons.menu),
                    onPressed: () => wide
                        ? setState(() => rail = !rail)
                        : frame.currentState!.openDrawer()),
            title: Text(
                switch (tab) {
                  PageTab.workspace => projectName(current),
                  PageTab.assets => strings.assets,
                  PageTab.vcs => strings.repository,
                  PageTab.notifications => strings.notifications,
                  PageTab.settings => strings.settings
                },
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w600)),
            actions: [
              if (home && !docked)
                IconButton(
                    tooltip: strings.newSession,
                    onPressed: startSession,
                    icon: const Icon(Icons.add)),
              const SizedBox(width: 4)
            ]),
        body: SafeArea(
            child: Column(children: [
          if (busy && !home) const LinearProgressIndicator(minHeight: 2),
          if (error != null && !home)
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: problem()),
          Expanded(
              child: switch (tab) {
            PageTab.workspace => workspace(),
            PageTab.assets => assets(),
            PageTab.vcs => SourceView(
                key: ValueKey((active, current.binding, strings.localeName)),
                worker: api,
                project: active,
                binding: current.binding,
                onBind: (binding) {
                  setState(() => root = root.bind(active, binding));
                  save();
                }),
            PageTab.notifications => notifications(),
            PageTab.settings => settings()
          })
        ])));
    return PopScope(
        canPop: home,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) show(PageTab.workspace);
        },
        child: Row(children: [
          if (docked)
            Material(
                color: tokens.sunken,
                shape: Border(right: BorderSide(color: tokens.line)),
                child: SizedBox(width: 264, child: sessions())),
          Expanded(
              child: MediaQuery.removePadding(
                  context: context, removeLeft: docked, child: page)),
        ]));
  }
}

/// First line of a message, short enough for a title.
String sessionTitle(String text) {
  final line = text.trim().split('\n').first.trim().characters;
  return line.length > 48 ? '${line.take(47)}…' : '$line';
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

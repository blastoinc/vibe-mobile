import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpException;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'access.dart';
import 'app_switcher.dart';
import 'blasto_accounts.dart';
import 'blasto_login.dart';
import 'car_voice.dart';
import 'chat.dart';
import 'core_sso.dart';
import 'core/i18n/locale_controller.dart';
import 'core/theme/theme_controller.dart';
import 'domain.dart';
import 'help.dart';
import 'l10n/app_localizations.dart';
import 'push.dart';
import 'qr_login.dart';
import 'qr_scan.dart';
import 'questions.dart';
import 'schedules.dart';
import 'server.dart';
import 'sessions.dart';
import 'setup_email.dart';
import 'source.dart';
import 'start.dart';
import 'start_project.dart';
import 'switcher_view.dart';
import 'voice.dart';
import 'theme.dart';

export 'theme.dart' show palette;

class VibeApp extends StatefulWidget {
  const VibeApp(this.inbox, this.pick,
      {super.key,
      this.factory = Worker.new,
      this.browse = openBrowser});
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
  late final accounts = BlastoAccounts(servers.prefs);
  late bool setup = !servers.demo && servers.active == null;
  late Worker? worker = servers.demo || servers.active == null
      ? null
      : widget.factory(servers.active!);
  late final locales = LocaleController(servers.prefs);
  final navigator = GlobalKey<NavigatorState>();
  final coreCallbacks = StreamController<Uri>.broadcast();
  bool restoring = true, addingAccount = false;
  Worker? heldSession;
  String accountEmail = '';
  Future<void> accountWrites = Future.value();

  @override
  void initState() {
    super.initState();
    // Registered before the navigator, which would treat a callback as a route.
    WidgetsBinding.instance.addObserver(this);
    locales.addListener(refresh);
    themes.addListener(refresh);
    locales.attach(worker);
    themes.attach(worker);
    unawaited(restoreAccounts());
  }

  Future<void> restoreAccounts() async {
    try {
      await accounts.sync();
      final account = accounts.store.active;
      if (account != null && !servers.demo && account.accessToken.isNotEmpty) {
        await useAccount(account);
      }
    } catch (_) {
      // A missing peer store or expired session falls back to the login card.
    }
    if (mounted) setState(() => restoring = false);
  }

  Future<void> useAccount(BlastoAccount account) async {
    final probe = widget.factory(
        normalize(account.blastoUrl.isEmpty ? servers.active ?? '' : account.blastoUrl));
    try {
      final targets = await resolveBlasto(
          account.blastoUrl.isEmpty ? probe.origin : account.blastoUrl,
          probe.client);
      if (worker?.origin != targets.vibe) await connect(targets.vibe);
      await servers.rememberBlastoUrl(account.blastoUrl);
      await accounts.activate(account.id);
      if (account.idToken.isNotEmpty) {
        try {
          final provider =
              await CoreProvider.find(targets.vibe, worker!.client);
          final claims = idTokenClaims(account.idToken);
          final session = CoreSession.restore(
            provider,
            worker!.client,
            accessToken: account.accessToken,
            idToken: account.idToken,
            refreshToken:
                account.refreshToken.isEmpty ? null : account.refreshToken,
            expiresAt: DateTime.tryParse(account.expiresAt) ?? DateTime.now(),
            subject: claims['sub'] is String && (claims['sub'] as String).isNotEmpty
                ? claims['sub'] as String
                : account.id,
          );
          await session.ensureFresh();
          signedIn(core: session, persist: false);
          return;
        } on Exception {
          // Fall through to the saved access token.
        }
      }
      signedIn(token: account.accessToken, persist: false);
    } finally {
      if (probe.client != worker?.client) probe.client.close();
    }
  }

  void refresh() => setState(() {});

  @override
  Future<bool> didPushRouteInformation(
      RouteInformation routeInformation) async {
    if (!isCoreCallback(routeInformation.uri)) return false;
    coreCallbacks.add(routeInformation.uri);
    return true;
  }

  void signedIn({String? token, CoreSession? core, bool persist = true}) {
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
    core?.onRenewed = () {
      accountWrites = accountWrites.then((_) => rememberAccount(next));
    };
    final previous = heldSession;
    setState(() {
      worker = next;
      addingAccount = false;
      heldSession = null;
    });
    if (previous != null && previous.client != next.client) {
      previous.client.close();
    }
    locales.attach(next);
    themes.attach(next);
    unawaited(next.acknowledgePairing());
    if (persist) {
      accountWrites = accountWrites.then((_) => rememberAccount(next));
    }
  }

  Future<void> rememberAccount(Worker session) async {
    final token = session.token;
    if (token == null || token.isEmpty) return;
    final core = session.core;
    final claims = core == null ? const <String, dynamic>{} : idTokenClaims(core.idToken);
    final email = claims['email'] is String
        ? claims['email'] as String
        : accountEmail;
    final name = claims['name'] is String
        ? claims['name'] as String
        : (email.isNotEmpty ? email : session.origin);
    final blastoUrl = servers.blastoUrl ?? Uri.parse(session.origin).authority;
    final id = core != null
        ? 'core:${core.subject}:$blastoUrl'
        : 'session:${email.isEmpty ? session.origin : email}:$blastoUrl';
    await accounts.upsert(BlastoAccount(
      id: id,
      blastoUrl: blastoUrl.startsWith('http') ? blastoUrl : 'https://$blastoUrl',
      email: email,
      displayName: name,
      accessToken: token,
      refreshToken: core?.refreshToken ?? '',
      idToken: core?.idToken ?? '',
      expiresAt: (core?.expiresAt ?? DateTime.now().add(const Duration(hours: 1)))
          .toUtc()
          .toIso8601String(),
      addedAt: DateTime.now().toUtc().toIso8601String(),
    ));
    if (mounted) setState(() {});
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
    await accountWrites;
    final remaining = await accounts.remove(accounts.store.active?.id ?? '');
    signedOut();
    final ended = await old.signOut();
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
    old.client.close();
    if (remaining != null) {
      try {
        await useAccount(remaining);
        return;
      } catch (_) {
        // Show the login card if the next saved account cannot be restored.
      }
    }
    if (!ended && !opened) warnSignOut();
  }

  Future<void> switchAccount(String id) async {
    BlastoAccount? account;
    for (final item in accounts.store.accounts) {
      if (item.id == id) account = item;
    }
    if (account == null || account.id == accounts.store.active?.id) return;
    await useAccount(account);
  }

  void addAccount() {
    heldSession = worker;
    setState(() {
      addingAccount = true;
      if (worker != null) {
        worker = widget.factory(worker!.origin);
        locales.attach(worker);
        themes.attach(worker);
      }
    });
  }

  void cancelAddAccount() {
    final previous = heldSession;
    final current = worker;
    heldSession = null;
    setState(() {
      addingAccount = false;
      if (previous != null) worker = previous;
    });
    if (current != null && current.client != previous?.client) {
      current.client.close();
    }
    locales.attach(worker);
    themes.attach(worker);
  }

  Future<void> acceptQrAccount(BlastoAccount account) async {
    await accounts.upsert(account);
    await useAccount(account);
  }

  Future<void> approveDevice() async {
    final context = navigator.currentContext;
    if (context == null) return;
    final strings = AppLocalizations.of(context)!;
    final raw = await scanQrLogin(context);
    if (raw == null || !context.mounted) return;
    final QrLoginLink link;
    try {
      link = parseQrLogin(raw);
    } on FormatException {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.qrInvalid)));
      }
      return;
    }
    if (!link.isApprove) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.qrInvalid)));
      return;
    }
    final approved = await showModalBottomSheet<bool>(
        context: context,
        builder: (sheet) => SafeArea(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(strings.approveDeviceTitle,
                          style: Theme.of(sheet).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      Text(link.host),
                      const SizedBox(height: 16),
                      FilledButton(
                          onPressed: () => Navigator.pop(sheet, true),
                          child: Text(strings.approve)),
                      TextButton(
                          onPressed: () => Navigator.pop(sheet, false),
                          child: Text(strings.cancel)),
                    ]))));
    if (approved != true || !context.mounted) return;
    final token = accounts.store.active?.accessToken ?? worker?.token ?? '';
    final client = worker?.client;
    if (token.isEmpty || client == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.qrFailed)));
      return;
    }
    try {
      await approveQrLogin(link, token, client);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.qrApproved)));
      }
    } on Exception {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.qrFailed)));
      }
    }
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
        if (restoring) {
          return const Scaffold(
              body: Center(child: CircularProgressIndicator()));
        }
        if (setup ||
            addingAccount ||
            worker != null && worker!.token == null) {
          return Scaffold(
              body: SafeArea(
                  child: Column(children: [
            if (addingAccount)
              Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                      onPressed: cancelAddAccount,
                      child: Text(AppLocalizations.of(context)!.back))),
            Expanded(
                child: Access(servers, connect,
                    factory: widget.factory,
                    worker: worker,
                    onAccount: (data) {
                      locales.applyAccount(data);
                      final user = data['user'];
                      final email = data['email'] ??
                          (user is Map ? user['email'] : null);
                      if (email is String) accountEmail = email;
                    },
                    browse: widget.browse,
                    coreCallbacks: coreCallbacks.stream,
                    coreLogin: (session) => signedIn(core: session),
                    qrLogin: acceptQrAccount,
                    login: (token) => signedIn(token: token)))
          ])));
        }
        return Workspace(
            key: ObjectKey(worker),
            app: widget,
            locales: locales,
            themes: themes,
            worker: worker,
            accounts: accounts.store,
            signOut: signOut,
            switchAccount: switchAccount,
            addAccount: addAccount,
            approveDevice: approveDevice,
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
      required this.switchAccount,
      required this.addAccount,
      required this.approveDevice,
      required this.switchServer,
      this.accounts = const BlastoAccountStore()});
  final LocaleController locales;
  final ThemeController themes;
  final VibeApp app;
  final Worker? worker;
  final BlastoAccountStore accounts;
  final Future<void> Function() signOut;
  final Future<void> Function(String) switchAccount;
  final VoidCallback addAccount, switchServer;
  final Future<void> Function() approveDevice;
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

  /// The Core project of each session that Blasto Core works on.
  late final Map<String, String> homes;
  String get homesKey => 'coding-projects:${inbox.scope}';
  String home(String id) => homes[id] ?? Worker.codingProject;

  /// What this server offers for a new project. Null until it is known and
  /// where the server has no guided start.
  StartOptions? starting;

  /// The work of the session on screen, read again while it can change.
  WorkView? work;
  Timer? watch;

  /// The IDs of new work whose arrival the server has not confirmed.
  final unconfirmed = <String, String>{};

  /// Words that never left their session, put back when it opens again.
  final unsent = <String, String>{};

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
    final kept = jsonDecode(inbox.prefs.getString(homesKey) ?? '{}');
    homes = {
      if (kept is Json)
        for (final MapEntry(:key, :value) in kept.entries)
          if (value is String) key: value
    };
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
    unawaited(loadStart());
  }

  Future<StartOptions?> loadStart() async {
    final options = await api?.startOptions();
    if (options == null || !mounted) return options;
    setState(() => starting = options);
    resumeWork();
    return options;
  }

  /// Reads the work of the session on screen, once the app knows that there is some.
  void resumeWork() {
    if (work == null && starting != null && homes.containsKey(active)) {
      unawaited(openJob(active));
    }
  }

  void saveHomes() => inbox.prefs.setString(homesKey, jsonEncode(homes));

  Future<void> loadJobs() async {
    final worker = api;
    if (worker == null) return;
    final projects = await worker.codingProjects();
    final lists = await Future.wait([
      for (final project in projects)
        worker.codingJobs(project, includeArchived: showArchived)
    ]);
    if (!mounted || api != worker) return;
    final jobs = [for (final list in lists) ...list];
    for (final (i, list) in lists.indexed) {
      for (final job in list) {
        homes[job.id] = projects[i];
      }
    }
    saveHomes();
    resumeWork();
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
    tab = n.tab == PageTab.assets || n.tab == PageTab.notifications
        ? PageTab.workspace
        : n.tab;
    flow = n.flow;
  }

  void refresh() {
    if (!mounted) return;
    final tapped = inbox.target != null;
    setState(route);
    if (!tapped) return;
    if (homes.containsKey(active)) {
      resumeWork();
    } else {
      unawaited(loadJobs());
    }
  }

  void save() => inbox.prefs.setString(storage, jsonEncode(root));
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    watch?.cancel();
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

  /// Clears what belongs to the session on screen.
  void leave() {
    draft.clear();
    attached.clear();
    error = null;
    watch?.cancel();
    work = null;
  }

  void select(Project p) {
    stop();
    leave();
    active = p.id;
    draft.text = unsent.remove(active) ?? '';
    tab = PageTab.workspace;
    inbox.read(active);
    resumeWork();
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
        await api!.deleteCodingJob(home(p.id), p.id);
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
    homes.removeWhere((k, _) => ids.contains(k));
    saveHomes();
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
              ? await api!.archiveCodingJob(home(id), id)
              : await api!.unarchiveCodingJob(home(id), id);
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
      onProject: starting == null
          ? null
          : () {
              frame.currentState?.closeDrawer();
              unawaited(startProject());
            },
      onSelect: (id) {
        frame.currentState?.closeDrawer();
        select(root.find(id));
        // Work that Blasto Core knows is read by select already.
        if (starting == null || !homes.containsKey(id)) unawaited(openJob(id));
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
    final details = await worker.codingJobDetails(home(id), id);
    if (!mounted || api != worker) return;
    // An older server keeps the chat view, because it takes no words for a job.
    if (id == active && homes.containsKey(id) && starting != null) {
      final view = WorkView.tryRead(details);
      if (view != null) {
        setState(() => work = view);
        // The session goes on in newer work, which also shows what came before.
        // A message on its way and a voice conversation finish first.
        if (goesOn(view) && session == null && !busy) {
          return followWork(view.next);
        }
      }
      watch?.cancel();
      // A read that failed is tried again too.
      if (work == null || work!.open || goesOn(work!)) {
        watch = Timer(const Duration(seconds: 5), () => unawaited(openJob(id)));
      }
    }
    if (details == null || legacyLifecycle) return;
    final job = CodingJob.read(details);
    if (root.all.any((p) => p.id == id) &&
        root.find(id).archivedAt != job.archivedAt) {
      root = root.archive(id, job.archivedAt);
      save();
      setState(() {});
    }
  }

  /// Whether newer work continues this one. Archived and deleted work stays away.
  bool goesOn(WorkView view) =>
      view.next.isNotEmpty &&
      !deletedJobs.contains(view.next) &&
      !root.all.any((p) => p.id == view.next && p.archived);

  /// Asks what to make, sets the project up and opens the work on it.
  Future<void> startProject([String idea = '']) async {
    final worker = api, options = await loadStart() ?? starting;
    if (!mounted || worker == null || options == null) return;
    final made = await Navigator.push<StartedProject>(
        context,
        MaterialPageRoute(
            builder: (_) => StartProjectPage(worker, options,
                prefs: inbox.prefs,
                scope: inbox.scope,
                idea: idea,
                browse: widget.app.browse)));
    if (made == null || !mounted) return;
    showWork(made.job, made.project, made.name, made.repo);
  }

  /// Opens work that this device just asked for.
  void showWork(String id, String project, String title, String repo) {
    addWork(id, project, title, repo);
    setState(() => showArchived = false);
    select(root.find(id));
  }

  /// Lists work as a session and leaves the one on screen as it is.
  void addWork(String id, String project, String title, String repo) {
    homes[id] = project;
    saveHomes();
    if (!root.all.any((p) => p.id == id)) {
      root = root.add(root.id, child: Project(id, title));
    }
    final binding = RepoBinding(VcsProvider.github, repo);
    if (binding.valid) root = root.bind(id, binding);
    save();
  }

  /// Sends words to the work in Blasto Core. False means that this server
  /// takes no work that way, so they go out as a chat message.
  Future<bool> sendWork(Worker worker, String text) async {
    final id = active;
    if (!homes.containsKey(id) && messages.isNotEmpty) return false;
    final options = starting ?? await loadStart();
    if (!mounted) return true;
    if (active != id) {
      // The person went on before the words left. They wait in their own session.
      unsent[id] = text;
      return true;
    }
    if (options == null) return false;
    final binding = current.binding, bound = binding != null && binding.valid;
    if (!homes.containsKey(id) &&
        bound &&
        binding.provider != VcsProvider.github) {
      return false;
    }
    // Work in Blasto Core takes words only. Say so instead of leaving a file behind.
    if (attached.isNotEmpty) throw PlainProblem(strings.workNoFiles);
    if (homes.containsKey(id)) {
      if (work == null) await openJob(id);
      final now = work;
      if (now == null || now.id != id) throw const HttpException('No answer');
      final next = await worker.sendToWork(home(id), id, now.status, text);
      if (!mounted || active != id) return true;
      final rest = typedSince(text);
      if (next != id) followWork(next);
      draft.text = rest;
      if (next == id) await openJob(id);
      return true;
    }
    if (binding == null || !bound) {
      await startProject(text);
      return true;
    }
    // The same words keep their ID until the server has them, so a repeated
    // send cannot ask for the same work twice.
    final key = '$id\n${binding.repo}\n$text';
    final job = await worker.submitWork(
        Worker.codingProject, binding.repo, text,
        id: unconfirmed[key] ??= newId());
    unconfirmed.remove(key);
    if (!mounted) return true;
    final title = sessionTitle(text);
    if (active != id) {
      // The person already went on to another session.
      setState(() => addWork(job, Worker.codingProject, title, binding.repo));
      return true;
    }
    final rest = typedSince(text);
    showWork(job, Worker.codingProject, title, binding.repo);
    draft.text = rest;
    return true;
  }

  /// What the person typed while [sent] was on its way. It stays in the composer.
  String typedSince(String sent) {
    final now = draft.text.trim();
    return now.startsWith(sent) ? now.substring(sent.length).trimLeft() : now;
  }

  /// Finished work goes on as new work that knows what came before.
  /// The session stays the same for the person, so the composer keeps what is in it.
  void followWork(String next) {
    final words = draft.value, files = [...attached];
    showWork(next, home(active), projectName(current),
        current.binding?.repo ?? work?.repo ?? '');
    draft.value = words;
    attached.addAll(files);
  }

  void show(PageTab page) => setState(() {
        if (page != PageTab.workspace) stop();
        error = null;
        tab = page;
      });

  Future<void> openSchedules() async {
    await Navigator.push<void>(
        context,
        MaterialPageRoute(
            builder: (_) => SchedulesView(api, projectId: active)));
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

  Widget accountMenu({bool compact = false}) {
    final active = widget.accounts.active;
    final others = [
      for (final account in widget.accounts.accounts)
        if (account.id != active?.id) account
    ];
    String label(BlastoAccount account) => account.displayName.isNotEmpty
        ? account.displayName
        : (account.email.isNotEmpty ? account.email : account.blastoUrl);
    String initial(BlastoAccount? account) {
      final text = account == null ? '' : label(account);
      return text.isEmpty ? '?' : text.substring(0, 1).toUpperCase();
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListTile(
          leading: CircleAvatar(child: Text(initial(active))),
          title: Text(active == null ? strings.accounts : label(active)),
          subtitle: active == null || active.email.isEmpty
              ? null
              : Text(active.email)),
      for (final account in others)
        ListTile(
            leading: CircleAvatar(child: Text(initial(account))),
            title: Text(label(account)),
            subtitle:
                account.email.isEmpty ? null : Text(account.email),
            onTap: () => widget.switchAccount(account.id)),
      ListTile(
          leading: const Icon(Icons.person_add_outlined),
          title: Text(strings.addAnotherAccount),
          onTap: widget.addAccount),
      ListTile(
          leading: const Icon(Icons.qr_code_scanner),
          title: Text(strings.scanQrApprove),
          onTap: () {
            if (compact) Navigator.pop(context);
            widget.approveDevice();
          }),
      if (api != null)
        ListTile(
            leading: const Icon(Icons.logout),
            title: Text(api?.core == null
                ? strings.signOut
                : strings.signOutEverywhere),
            onTap: () => widget.signOut()),
      if (!compact) const Divider(),
    ]);
  }

  Widget settings() {
    const inset = EdgeInsets.symmetric(horizontal: 12);
    return ChatColumn(
        child: ListView(padding: const EdgeInsets.all(12), children: [
      if (api != null) accountMenu(),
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
            ListTile(
                contentPadding: inset,
                title: Text(strings.schedules),
                onTap: busy || live ? null : openSchedules),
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
    final worker = api;
    if (worker != null &&
        flow != FlowMode.voice &&
        await sendWork(worker, text)) {
      return;
    }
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
      final questions = payload['clarifying_questions'] ??
          payload['questions'] ??
          payload['next_question'] ??
          payload['question'];
      if (questions != null) {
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

  /// What was asked, what came back and what happens now, in plain words.
  Widget workTranscript(WorkView view) {
    final tokens = BlastoTokens.of(context);
    final state = workStatus(strings, view.status);
    final changes = view.changes;
    return ListView(
        reverse: true,
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
        children: [
          if (changes != null)
            ChatColumn(
                child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                        onPressed: () => widget.app.browse(changes),
                        icon: const Icon(Icons.open_in_new, size: 18),
                        label: Text(strings.workSeeChanges)))),
          if (view.asks && view.options.isNotEmpty)
            ChatColumn(
                child: Wrap(spacing: 8, children: [
              for (final option in view.options)
                ActionChip(
                    label: Text(option),
                    onPressed: () => setState(() => draft.text = option))
            ])),
          if (state.isNotEmpty)
            ChatColumn(
                child: view.active
                    ? StatusLine(state)
                    : Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(state,
                            style: TextStyle(
                                fontSize: 15, color: tokens.muted)))),
          for (final line in view.lines.reversed)
            ChatColumn(
                child: MessageView(
                    ChatMessage(line.text, const [], mine: line.mine)))
        ]);
  }

  /// Says what to do on an empty page, where the server can set a project up.
  Widget welcome() => Center(
      child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(strings.startQuestion,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(strings.startWelcome,
                textAlign: TextAlign.center,
                style: TextStyle(color: BlastoTokens.of(context).muted)),
            const SizedBox(height: 14),
            OutlinedButton(
                onPressed: busy ? null : () => startProject(draft.text.trim()),
                child: Text(strings.newProject))
          ])));

  Widget transcript() {
    final list = messages, view = work;
    // Voice writes its transcript as chat messages.
    if (view != null && view.id == active && flow != FlowMode.voice) {
      return workTranscript(view);
    }
    final blank = list.isEmpty && !homes.containsKey(active);
    if (starting != null &&
        blank &&
        sending != active &&
        !(current.binding?.valid ?? false)) {
      return welcome();
    }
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
    final demoVoice = api == null && !kReleaseMode;
    final typing = !audio || demoVoice && live && !muted;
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
                        ? (demoVoice
                            ? strings.addTranscript
                            : strings.transcript)
                        : messages.isEmpty
                            ? strings.messageVibe
                            : strings.replyVibe))
            : Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    !live
                        ? strings.voice
                        : demoVoice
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
                      PlainProblem(:final message) => message,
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
              if (api != null)
                IconButton(
                    tooltip: strings.accounts,
                    onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        builder: (context) => SafeArea(
                            child: Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: accountMenu(compact: true)))),
                    icon: CircleAvatar(
                        radius: 14,
                        child: Text(() {
                          final active = widget.accounts.active;
                          final text = active == null
                              ? ''
                              : (active.displayName.isNotEmpty
                                  ? active.displayName
                                  : active.email);
                          return (text.isEmpty ? '?' : text)
                              .substring(0, 1)
                              .toUpperCase();
                        }()))),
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
            PageTab.workspace ||
            PageTab.assets ||
            PageTab.notifications =>
              workspace(),
            PageTab.vcs => SourceView(
                key: ValueKey((active, current.binding, strings.localeName)),
                worker: api,
                project: active,
                binding: current.binding,
                onBind: (binding) {
                  setState(() => root = root.bind(active, binding));
                  save();
                }),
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

/// A problem whose message says what to do, in the person's language.
class PlainProblem implements Exception {
  const PlainProblem(this.message);
  final String message;
}

/// What happens with a piece of work, for people who never saw a pull request.
String workStatus(AppLocalizations strings, String status) => switch (status) {
      'waiting' => strings.workWaiting,
      'running' => strings.workRunning,
      'needs_human' => strings.workAsks,
      'paused' => strings.workPaused,
      'stopped' => strings.workStopped,
      'blocked' => strings.workBlocked,
      'review' || 'completed' || 'pr' => strings.workReady,
      'merged' => strings.workMerged,
      'closed' => strings.workClosed,
      _ => ''
    };

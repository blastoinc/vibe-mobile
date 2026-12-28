import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'access.dart';
import 'app_switcher.dart';
import 'attachments.dart';
import 'blasto_accounts.dart';
import 'blasto_login.dart';
import 'car_voice.dart';
import 'chat.dart';
import 'coding.dart';
import 'coding_view.dart';
import 'core_sso.dart';
import 'core/i18n/date_time_format.dart';
import 'core/i18n/locale_controller.dart';
import 'core/theme/theme_controller.dart';
import 'domain.dart';
import 'help.dart';
import 'job_stream.dart';
import 'l10n/app_localizations.dart';
import 'push.dart';
import 'qr_login.dart';
import 'qr_scan.dart';
import 'questions.dart';
import 'saved_sessions.dart';
import 'schedules.dart';
import 'server.dart';
import 'session_repos.dart';
import 'sessions.dart';
import 'setup_email.dart';
import 'source.dart';
import 'switcher_view.dart';
import 'voice.dart';
import 'theme.dart';

export 'theme.dart' show palette;

class VibeApp extends StatefulWidget {
  const VibeApp(this.inbox, this.pick,
      {super.key,
      this.factory = Worker.new,
      this.browse = openBrowser,
      this.openLink = openOutside,
      this.save = saveFile,
      this.copies = const SavedSessions()});
  final Inbox inbox;
  final Future<Asset?> Function() pick;
  final Worker Function(String) factory;

  /// [browse] stays inside the app, as sign-in needs. [openLink] leaves it.
  final Future<bool> Function(Uri) browse, openLink;
  final Future<void> Function(String name, List<int> bytes) save;
  final SavedSessions copies;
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

  /// The saved sessions of an account show while the account is checked.
  bool checking = false;

  /// The worker of a workspace that was drawn before its account was checked.
  /// That workspace stays when the checked one takes over.
  Worker? seat;

  /// The ID of the account that the workspace on screen belongs to.
  String owner = '';

  /// Accounts that signed out or were refused. Their copies stay deleted, also
  /// when their workspace closes after that.
  final forgotten = <String>{};
  Worker? heldSession;
  String heldOwner = '', accountEmail = '';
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
      widget.copies.prune(accounts.store.accounts.map((item) => item.id));
      await adoptList();
      final account = accounts.store.active;
      if (!mounted) return;
      if (account != null && !servers.demo && account.accessToken.isNotEmpty) {
        if (worker != null && workspaceOf(account) == worker!.origin) {
          setState(() {
            checking = true;
            owner = account.id;
            seat = worker;
          });
        }
        await useAccount(account);
      }
    } catch (_) {
      // A missing peer store or expired session falls back to the login card.
    }
    if (mounted) setState(() => restoring = checking = false);
  }

  /// Older versions kept one list of sessions for each workspace. The first
  /// start of this version gives it to the account, if there is only one.
  /// Otherwise nobody can tell whose it is, and it never shows again.
  Future<void> adoptList() async {
    final prefs = servers.prefs;
    if (prefs.getBool('lists-by-account') ?? false) return;
    final account = accounts.store.accounts.singleOrNull;
    final shared = account == null ? null : workspaceOf(account);
    final tree = prefs.getString('tree:$shared');
    final known = prefs.getStringList('coding-listed:$shared');
    if (tree != null) {
      await prefs.setString('tree:$shared|${account!.id}', tree);
    }
    if (known != null) {
      await prefs.setStringList('coding-listed:$shared|${account!.id}', known);
    }
    await prefs.setBool('lists-by-account', true);
  }

  String homeOf(BlastoAccount account) => normalize(
      account.blastoUrl.isEmpty ? servers.active ?? '' : account.blastoUrl);

  /// The workspace of the last visit, if it can be the one of this account.
  String? workspaceOf(BlastoAccount account) =>
      vibeCandidates(homeOf(account)).contains(servers.active)
          ? servers.active
          : null;

  Future<void> useAccount(BlastoAccount account) async {
    final home = homeOf(account), known = workspaceOf(account);
    final probe = worker == null ? widget.factory(home) : null;
    final client = (worker ?? probe!).client;
    // Nothing here sends a token, so Core can be looked up at the same time.
    final core = known == null || account.idToken.isEmpty
        ? null
        : CoreProvider.find(known, client);
    core?.ignore();
    try {
      final vibe = await findVibe(home, client, known: known);
      if (worker?.origin != vibe) await connect(vibe);
      await servers.rememberBlastoUrl(account.blastoUrl);
      await accounts.activate(account.id);
      if (account.idToken.isNotEmpty) {
        try {
          final provider = await (core != null && vibe == known
              ? core
              : CoreProvider.find(vibe, worker!.client));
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
          signedIn(core: session, account: account);
          return;
        } on CoreSsoException catch (error) {
          // Core ended this session, so only a new sign-in can help.
          if (error.refused && account.refreshToken.isNotEmpty) {
            final old = worker!;
            owner = account.id;
            signedOut();
            old.client.close();
            return;
          }
        } on Exception {
          // Fall through to the saved access token.
        }
      }
      signedIn(token: account.accessToken, account: account);
    } finally {
      if (probe != null && probe.client != worker?.client) probe.client.close();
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

  /// Shows the workspace of a saved [account], or of a new sign-in.
  void signedIn({String? token, CoreSession? core, BlastoAccount? account}) {
    if (!mounted) return;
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
    final email = account?.email ?? accountEmail;
    accountEmail = '';
    final id = account?.id ?? accountId(next, email);
    core?.onRenewed = () {
      accountWrites = accountWrites.then((_) => rememberAccount(next, id, email));
    };
    if (account == null && core == null && email.isEmpty) {
      // Without a name, this may be another person than last time.
      unawaited(servers.prefs.remove('tree:${old.origin}|$id'));
      unawaited(servers.prefs.remove('coding-listed:${old.origin}|$id'));
      widget.copies.forget(id);
    }
    forgotten.remove(id);
    final previous = heldSession;
    setState(() {
      if (old != seat) seat = null;
      worker = next;
      owner = id;
      addingAccount = false;
      heldSession = null;
    });
    if (previous != null && previous.client != next.client) {
      previous.client.close();
    }
    locales.attach(next);
    themes.attach(next);
    unawaited(next.acknowledgePairing());
    // Core takes a refresh token once, so a renewal at launch is saved too.
    if (next.token != account?.accessToken) {
      accountWrites = accountWrites.then((_) => rememberAccount(next, id, email));
    }
  }

  String accountId(Worker session, String email) {
    final core = session.core;
    final person = core != null
        ? 'core:${core.subject}'
        : 'session:${email.isEmpty ? session.origin : email}';
    return '$person:${servers.blastoUrl ?? Uri.parse(session.origin).authority}';
  }

  Future<void> rememberAccount(Worker session, String id, String typed) async {
    final token = session.token;
    if (token == null || token.isEmpty) return;
    final core = session.core;
    final claims = core == null ? const <String, dynamic>{} : idTokenClaims(core.idToken);
    final email =
        claims['email'] is String ? claims['email'] as String : typed;
    final name = claims['name'] is String
        ? claims['name'] as String
        : (email.isNotEmpty ? email : session.origin);
    final blastoUrl = servers.blastoUrl ?? Uri.parse(session.origin).authority;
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
    widget.copies.forget(owner);
    forgotten.add(owner);
    owner = '';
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
    heldOwner = owner;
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
      if (previous != null) {
        worker = previous;
        owner = heldOwner;
      }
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
    seat = null;
    owner = '';
    checking = false;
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
        if (restoring && !checking) {
          return const Scaffold(
              body: Center(child: Later(CircularProgressIndicator())));
        }
        if (!checking &&
            (setup ||
                addingAccount ||
                worker != null && worker!.token == null)) {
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
                      accountEmail = email is String ? email : '';
                    },
                    browse: widget.browse,
                    coreCallbacks: coreCallbacks.stream,
                    coreLogin: (session) => signedIn(core: session),
                    qrLogin: acceptQrAccount,
                    login: (token) => signedIn(token: token)))
          ])));
        }
        final account = owner, origin = worker?.origin ?? '';
        return Workspace(
            key: ObjectKey(seat ?? worker),
            app: widget,
            checking: checking,
            account: account,
            keep: (sessions) {
              if (!forgotten.contains(account)) {
                widget.copies.write(account, origin, sessions);
              }
            },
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
      required this.checking,
      required this.account,
      required this.keep,
      this.accounts = const BlastoAccountStore()});

  /// The account is not confirmed yet. Only what is saved shows, and nothing
  /// is sent.
  final bool checking;

  /// The ID of the account. Empty in Demo.
  final String account;

  /// Replaces the copy of the sessions that were opened last.
  final void Function(String sessions) keep;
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
  late AppSwitcher switcher = AppSwitcher(null);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    asleep = state != AppLifecycleState.resumed;
    if (asleep) {
      saveKept();
    } else {
      unawaited(switcher.refresh(resumed: true));
      unawaited(loadJobs());
    }
    look();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Flutter stops animations under a full-screen page, not under a sheet.
    final hidden = !TickerMode.valuesOf(context).enabled;
    if (hidden == covered) return;
    covered = hidden;
    look();
  }

  void switcherChanged() {
    if (switcher.suspended) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      stop();
    }
    if (suspended != switcher.suspended) {
      suspended = switcher.suspended;
      look();
    }
    setState(() {});
  }

  AppLocalizations get strings => AppLocalizations.of(context)!;
  Inbox get inbox => widget.app.inbox;
  Worker? get api => widget.worker;

  /// Every account has its own list, also when two use the same workspace.
  String get scope => widget.account.isEmpty
      ? inbox.scope
      : '${api!.origin}|${widget.account}';
  String get storage => 'tree:$scope';
  String get goneKey => 'coding-deleted:${inbox.scope}';
  String get legacyKey => 'coding-lifecycle-legacy:${inbox.scope}';
  String get knownKey => 'coding-listed:$scope';
  late final Set<String> deletedJobs;
  late bool legacyLifecycle;
  late Project root;
  late final CarVoiceController car;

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

  /// Sessions as the server has them, by job ID.
  final coding = <String, CodingSession>{};

  /// What running sessions write, by job ID. Never saved.
  final writing = <String, String>{};

  /// The sessions that were opened last, the newest at the end. They only show
  /// until the server answers.
  final kept = <String, CodingSession>{};
  String keptText = '';

  /// The last list of sessions from the server, also by job ID.
  CodingState? listed;
  var jobs = <String, CodingJob>{};

  /// Sessions that the server had, by latest activity, so that one it no longer
  /// has goes here too.
  late Set<String> known;

  /// Counts the lists asked for, so that an old answer cannot undo a change.
  int lists = 0;
  bool listing = false;
  Timer? refreshing;
  AttachmentPolicy? policy;
  ProjectRepos projectRepos = const ProjectRepos();

  /// The message on its way to the server.
  ({String session, ChatMessage message})? sending;

  /// What was typed or attached in sessions that are not on screen, and
  /// messages that the server did not accept.
  final unsent = <String, ({String text, List<Asset> files})>{};

  /// The session that is read for the first time.
  String? opening;

  /// Under which name the place in a session is kept, if not its ID. Every turn
  /// gives the session a new ID.
  final placeNames = <String, String>{};

  /// Text and code in a message can scroll too. They keep nothing, so that
  /// they do not change the place of the session.
  final inside = PageStorageBucket();

  /// Sessions with an archive or a restore on its way to the server.
  final moving = <String>{};

  /// The version of each result that was approved here, and every version that
  /// was sent, because the answer of the server can get lost.
  final approved = <String, Object>{};
  final approvals = <(String, Object)>{};

  /// First messages without an answer. The server may have them.
  final unconfirmed = <String, String>{};
  Timer? poll;
  int reading = 0;

  /// Brings the open session while it runs. After it ends, [rest] holds the
  /// next one back. [news] counts what it brought.
  JobStream? follower;
  Timer? rest;
  int news = 0;
  bool asleep = false, covered = false, suspended = false;

  /// The person can see the page of the open session.
  bool get onScreen =>
      !asleep && !covered && !suspended && tab == PageTab.workspace;
  bool rail = true, showArchived = false;
  Conversation? session;
  bool live = false, muted = false;

  /// A request runs, or the account is not confirmed yet.
  bool busy = false;
  bool begun = false;

  /// The person has done something, or a notification brought them here. Until
  /// then the app chooses the session.
  bool touched = false;

  /// The person has chosen a session. Until then the car keeps to the project.
  bool chosen = false;
  Object? error;
  @override
  void initState() {
    super.initState();
    final saved = inbox.prefs.getString(storage);
    root =
        saved == null ? Project('root', '') : Project.read(jsonDecode(saved));
    deletedJobs = {...?inbox.prefs.getStringList(goneKey)};
    legacyLifecycle = inbox.prefs.getBool(legacyKey) ?? false;
    known = {...?inbox.prefs.getStringList(knownKey)};
    if (widget.account.isNotEmpty) {
      for (final copy
          in widget.app.copies.read(widget.account, api!.origin)) {
        final session = CodingSession.read(copy);
        kept[session.id] = session;
      }
    }
    WidgetsBinding.instance.addObserver(this);
    inbox.addListener(refresh);
    route();
    if (api != null && !touched) enterLast();
    busy = widget.checking;
    if (!widget.checking) begin();
  }

  @override
  void didUpdateWidget(Workspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checking && !widget.checking) begin();
  }

  /// Starts everything that needs the server, once the account is confirmed.
  void begin() {
    begun = true;
    busy = false;
    car = CarVoiceController(inbox.prefs, () => chosen ? current : root,
        worker: api,
        scope: inbox.scope,
        locales: widget.locales,
        microphoneBusy: () => session != null);
    switcher = AppSwitcher(api)..addListener(switcherChanged);
    inbox.onEntitlementRevision = switcher.revisionChanged;
    inbox.onArrival = arrived;
    unawaited(switcher.refresh());
    if (api == null) return;
    unawaited(load(api!));
    refreshing = Timer.periodic(const Duration(seconds: 5), (timer) {
      // The stream brings the open session, so the list can take its time.
      if (following && timer.tick % 3 != 0) return;
      if (!asleep && !listing && !busy && !switcher.suspended) {
        unawaited(loadJobs());
      }
    });
  }

  /// Reads the projects, the list and the open session together. What the
  /// server leaves out is read on its own. Until the person chooses a session,
  /// the one with the latest activity opens, as on the web.
  Future<void> load(Worker worker) async {
    final opened = active;
    final id = touched && opened != root.id ? opened : null;
    final start = worker.codingStart(id);
    unawaited(loadRepos(
            start.then((all) async => all?.repos ?? await worker.projectRepos()))
        .catchError((_) {}));
    if (id != null) {
      unawaited(openJob(id,
          first: start.then(
              (all) async => all?.session ?? await worker.codingSession(id))));
    }
    await loadJobs(start.then((all) async =>
        all?.state ?? await worker.codingState(Worker.codingProject)));
    final latest = (await start)?.session;
    if (!mounted) return;
    final last = touched || active != opened
        ? null
        : ordered
            .where((p) => !p.archived && jobs.containsKey(p.id))
            .firstOrNull;
    if (last != null) {
      setState(() => select(last));
    } else if (!chosen && active == opened && current.archived) {
      // Another device archived it since the last visit.
      return leaveArchived();
    }
    if (id != null) return;
    if (last != null || active == opened && opened != root.id) {
      await openJob(active,
          first: latest?.id == active ? Future.value(latest) : null);
    } else if (latest != null && latest.next == null) {
      // Shows without another request when someone taps it.
      showSession(latest.id, latest);
    }
  }

  /// Starts on the session that was the latest at the last visit, until the
  /// server tells which one is now.
  void enterLast() {
    final last = known
        .where((id) => root.all.any((p) => p.id == id && !p.archived))
        .firstOrNull;
    if (last == null) return;
    enter(last);
    opening = last;
  }

  Future<void> loadRepos([Future<ProjectRepos>? answer]) async {
    final repos = await (answer ?? api?.projectRepos());
    if (mounted && repos != null) setState(() => projectRepos = repos);
  }

  /// Brings the sessions here in line with the server, which may have new,
  /// renamed, archived or deleted ones from another device.
  Future<void> loadJobs([Future<CodingState?>? answer]) async {
    final worker = api;
    if (worker == null || !begun) return;
    final request = ++lists;
    listing = true;
    final state = await (answer ?? worker.codingState(Worker.codingProject));
    if (!mounted || api != worker || request != lists) return;
    listing = false;
    // The last list stays while no other can be read.
    if (state == null) return;
    final before = jobs;
    listed = state;
    jobs = {
      for (final job in state.jobs)
        if (!deletedJobs.contains(job.id)) job.id: job
    };
    final copies = kept.length;
    kept.removeWhere((id, _) => jobs[id]?.trashed ?? false);
    if (kept.length < copies) saveKept();
    var next = root;
    for (final job in jobs.values) {
      if (job.trashed) continue;
      if (!next.all.any((p) => p.id == job.id)) {
        next = next.add(next.id,
            child: Project(job.id, job.title,
                archivedAt: legacyLifecycle ? null : job.archivedAt));
        continue;
      }
      final here = next.find(job.id);
      if (job.title != job.id && job.title != here.name) {
        next = next.rename(job.id, job.title);
      }
      if (!legacyLifecycle &&
          !moving.contains(job.id) &&
          here.archivedAt != job.archivedAt) {
        next = next.archive(job.id, job.archivedAt);
      }
    }
    if (!identical(next, root)) {
      root = next;
      save();
    }
    if (!state.saved && !legacyLifecycle) forgetGone();
    final now = jobs[active], shown = coding[active], old = before[active];
    setState(() {});
    if (now?.trashed ?? false) return leaveDeleted();
    // With the first list, [load] opens the latest session instead.
    if ((touched || before.isNotEmpty) && gone(active)) return openJob(active);
    if (!legacyLifecycle &&
        !moving.contains(active) &&
        old?.archived == false &&
        now?.archived == true) {
      return leaveArchived();
    }
    if (now == null || shown == null || following || !onScreen) return;
    // A queued message may have become the next turn, in a job of its own.
    if ((old == null
            ? now.status != shown.status
            : now.status != old.status || now.active != old.active) ||
        before.isNotEmpty && jobs.keys.any((id) => !before.containsKey(id))) {
      unawaited(openJob(active));
    }
  }

  /// Drops sessions that were deleted on another device. One may have moved on
  /// to its next job, so [openJob] asks for the open one first, and for one
  /// with an unsent message when it opens.
  void forgetGone() {
    final gone = known.difference(jobs.keys.toSet());
    bool held(String id) => id == active || unsent.containsKey(id);
    for (final id in gone) {
      if (!held(id) && root.all.any((p) => p.id == id)) drop(id);
    }
    int time(CodingJob job) => job.active?.millisecondsSinceEpoch ?? 0;
    final recent = [...jobs.values];
    mergeSort(recent, compare: (a, b) => time(b).compareTo(time(a)));
    final next = [
      for (final job in recent) job.id,
      ...gone.where(held)
    ];
    if (listEquals(next, known.toList())) return;
    known = next.toSet();
    inbox.prefs.setStringList(knownKey, next);
  }

  /// The server listed this session before and does not any more.
  bool gone(String id) =>
      listed?.saved == false &&
      !legacyLifecycle &&
      known.contains(id) &&
      !jobs.containsKey(id);

  /// Leaves the open session after another device deleted it.
  void leaveDeleted() {
    if (sending != null) return;
    final id = active, page = tab;
    moveDraft();
    drop(id);
    setState(() => tab = page);
  }

  /// Leaves the open session after another device archived it.
  void leaveArchived() {
    final page = tab;
    if (!moveDraft()) leaveGone();
    setState(() => tab = page);
  }

  /// Moves what was typed here to a new session, if there is anything.
  bool moveDraft() {
    final text = draft.text, files = [...attached];
    if (text.trim().isEmpty && files.isEmpty) return false;
    draft.clear();
    attached.clear();
    startSession();
    draft.text = text;
    attached.addAll(files);
    for (final file in files) {
      root = root.remove(file.id).add(active, asset: file);
    }
    save();
    return true;
  }

  /// Forgets a session with everything kept for it here.
  void drop(String id) {
    final ids = root.find(id).ids.toSet();
    root = root.remove(id);
    save();
    history.removeWhere((k, _) => ids.contains(k));
    coding.removeWhere((k, _) => ids.contains(k));
    writing.removeWhere((k, _) => ids.contains(k));
    kept.removeWhere((k, _) => ids.contains(k));
    saveKept();
    if (ids.contains(active)) leaveGone();
    unsent.removeWhere((k, _) => ids.contains(k));
    inbox.prune(ids);
  }

  void route() {
    final n = inbox.target;
    if (n == null) return;
    touched = chosen = true;
    inbox.target = null;
    if (root.all.any((p) => p.assets.any((a) => a.id == n.project))) return;
    if (!root.all.any((p) => p.id == n.project)) {
      root = root.add(root.id, child: Project(n.project, n.project));
      save();
    }
    stop();
    leave();
    enter(n.project);
    // A notification is about the newest message.
    placeNames[active] = newId();
    tab = n.tab == PageTab.assets || n.tab == PageTab.notifications
        ? PageTab.workspace
        : n.tab;
    flow = n.flow;
    unawaited(openJob(active));
  }

  void refresh() {
    if (mounted) setState(route);
  }

  /// Shows what a notification is about without waiting for the next read.
  void arrived(String id) {
    if (asleep) return;
    if (id != active || !onScreen || !coding.containsKey(id)) {
      unawaited(loadJobs());
    } else if (!following) {
      unawaited(openJob(id));
    }
  }

  void save() => inbox.prefs.setString(storage, jsonEncode(root));
  @override
  void dispose() {
    saveKept();
    WidgetsBinding.instance.removeObserver(this);
    // After a switch, the workspace of the next account listens already.
    if (inbox.onEntitlementRevision == switcher.revisionChanged) {
      inbox.onEntitlementRevision = null;
    }
    if (inbox.onArrival == arrived) inbox.onArrival = null;
    switcher.dispose();
    if (begun) car.dispose();
    inbox.removeListener(refresh);
    stop();
    poll?.cancel();
    unfollow();
    rest?.cancel();
    refreshing?.cancel();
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

  /// Clears what belongs to the session on screen. What was not sent waits
  /// until the session is open again.
  void leave() {
    poll?.cancel();
    unfollow();
    keepDraft();
    draft.clear();
    attached.clear();
    error = null;
  }

  void enter(String id) {
    active = id;
    if (unsent.remove(id) case final kept?) {
      draft.text = kept.text;
      attached.addAll(kept.files);
    }
  }

  void keepDraft() {
    if (draft.text.trim().isEmpty && attached.isEmpty) return;
    unsent[active] = (text: draft.text, files: [...attached]);
  }

  /// Puts back what was not sent, before anything typed since.
  void putBack(String id, String text, List<Asset> files) {
    String join(String later) =>
        [text, later].where((part) => part.trim().isNotEmpty).join('\n\n');
    if (id == active) {
      draft.text = join(draft.text);
      attached.insertAll(0, files);
      return;
    }
    final kept = unsent[id];
    unsent[id] =
        (text: join(kept?.text ?? ''), files: [...files, ...?kept?.files]);
  }

  void select(Project p) {
    stop();
    leave();
    enter(p.id);
    tab = PageTab.workspace;
    inbox.read(active);
  }

  /// Opens an untitled session on the current repository.
  void startSession() {
    chosen = true;
    frame.currentState?.closeDrawer();
    showArchived = false;
    keepDraft();
    final binding = this.binding;
    final spare = root.all
        .where((p) =>
            p.id != root.id &&
            !unsent.containsKey(p.id) &&
            p.name.isEmpty &&
            p.assets.isEmpty &&
            p.subprojects.isEmpty &&
            (history[p.id]?.isEmpty ?? true) &&
            !coding.containsKey(p.id) &&
            p.references.isEmpty &&
            !p.archived)
        .firstOrNull;
    final next = spare ?? Project(newId(), '');
    if (spare == null) root = root.add(root.id, child: next);
    root = root.bind(next.id, binding);
    save();
    select(next);
  }

  Future<bool> confirm(String question, String action) async =>
      await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(content: Text(question), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: Text(strings.cancel)),
                FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: Text(action))
              ])) ==
          true &&
      mounted;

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
    if (root.all.any((item) => item.id == p.id)) drop(p.id);
    setState(() {});
    unawaited(loadJobs());
  }

  /// Archives or restores a session at once, and goes back if the server does
  /// not accept it.
  Future<void> setArchived(String id, bool archived) async {
    // The server does not know a session whose first message is on its way.
    if (id == root.id || sending?.session == id || !moving.add(id)) return;
    final before = root.find(id).archivedAt, list = showArchived;
    final left = archived && active == id;
    error = null;
    root = root.archive(
        id, archived ? DateTime.now().toUtc().toIso8601String() : null);
    save();
    if (left) leaveGone();
    if (!archived) showArchived = false;
    final next = active;
    setState(() {});
    Object? failure;
    String? stamp;
    try {
      final result = archived
          ? await api?.archiveCodingJob(Worker.codingProject, id)
          : await api?.unarchiveCodingJob(Worker.codingProject, id);
      if (result?['job'] case {'archived_at': final String at}) stamp = at;
    } on WorkerError catch (error) {
      if (error.status == 404) {
        markLegacyLifecycle();
      } else {
        failure = error;
      }
    } catch (error) {
      failure = error;
    }
    moving.remove(id);
    if (!mounted) return;
    if (root.all.any((p) => p.id == id)) {
      if (failure != null) {
        root = root.archive(id, before);
      } else {
        if (archived && (stamp?.isNotEmpty ?? false)) {
          root = root.archive(id, stamp);
        }
        // The next list must not look like a change from another device.
        if (jobs[id] case final job?) {
          jobs[id] = job.archive(root.find(id).archivedAt);
        }
      }
      save();
      // Nobody is taken away from what they are writing.
      if (failure != null &&
          left &&
          active == next &&
          tab == PageTab.workspace &&
          draft.text.trim().isEmpty &&
          attached.isEmpty) {
        select(root.find(id));
        unawaited(openJob(id));
      }
    }
    setState(() {
      if (failure == null) return;
      error = failure;
      if (!archived) showArchived = list;
    });
    unawaited(loadJobs());
  }

  /// Approves a result at once, and goes back if the server does not accept it.
  /// The answer can get lost, so another try first asks whether the result
  /// still waits. No approval is sent twice.
  Future<void> approve(CodingSession session) async {
    final worker = api, id = session.id, version = session.version;
    if (worker == null || version == null || approved[id] == version) return;
    setState(() {
      error = null;
      approved[id] = version;
    });
    Object? failure;
    try {
      if (approvals.add((id, version)) || await worker.stillWaits(session)) {
        await worker.approve(session);
      }
    } catch (error) {
      failure = error;
    }
    if (!mounted) return;
    if (failure != null) {
      setState(() {
        error = failure;
        approved.remove(id);
      });
    }
    unawaited(loadJobs());
    if (id != active) return;
    await openJob(id);
    // Only the answer was lost.
    if (mounted && failure != null && (coding[id]?.approved ?? false)) {
      setState(() => error = null);
    }
  }

  /// Pauses, resumes or stops the turn of a session.
  Future<void> control(String id, SessionAction action) async {
    if (statusOf(id) == 'running' &&
        !await confirm(strings.confirmInterrupt(projectName(root.find(id))),
            actionLabel(strings, action))) {
      return;
    }
    await change(id, (worker) => worker.controlSession(id, action));
  }

  /// Changes a session on the server and shows what came of it.
  Future<void> change(String id, Future<void> Function(Worker) task) =>
      run(() async {
        await task(api!);
        unawaited(loadJobs());
        if (id == active) await openJob(id);
      });

  Future<void> merge(CodingSession session) async {
    final pull = session.pull!, sha = session.mergeHead;
    if (!await confirm(
        strings.confirmMergePull(pull.repo, '${pull.number}',
            sha.substring(0, math.min(8, sha.length))),
        strings.merge)) {
      return;
    }
    var merged = false;
    await change(session.id,
        (worker) async =>
            merged = await worker.mergePull(pull.repo, pull.number, sha));
    if (mounted && error == null && !merged) {
      setState(() => error = ExplainedError(strings.pullUnconfirmed));
    }
  }

  Future<void> openPull(Uri page) async {
    if (await widget.app.openLink(page) || !mounted) return;
    setState(() => error = ExplainedError(strings.linkFailed));
  }

  Future<void> download(SentFile file) => run(() async =>
      widget.app.save(file.name, await api!.attachment(file.id)));

  void markLegacyLifecycle() {
    if (legacyLifecycle) return;
    legacyLifecycle = true;
    inbox.prefs.setBool(legacyKey, true);
  }

  void leaveGone() {
    showArchived = false;
    final next =
        ordered.where((p) => !p.archived && p.id != active).firstOrNull;
    if (next != null) {
      select(next);
      unawaited(openJob(next.id));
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

  String statusOf(String id) =>
      (id == active ? coding[id]?.status : null) ??
      jobs[id]?.status ??
      coding[id]?.status ??
      '';

  /// The latest activity first, as on the web. Sessions that the server does
  /// not list yet come before that, and the project itself comes last.
  List<Project> get ordered {
    int rank(Project p) => p.id == root.id
        ? 2
        : api != null &&
                !jobs.containsKey(p.id) &&
                (p.name.isEmpty ||
                    unconfirmed.containsKey(p.id) ||
                    coding.containsKey(p.id))
            ? 0
            : 1;
    // Until the server answers, the list keeps the order of the last visit.
    final places = {
      if (listed == null)
        for (final (index, id) in known.indexed) id: known.length - index
    };
    int latest(Project p) =>
        jobs[p.id]?.active?.millisecondsSinceEpoch ?? places[p.id] ?? 0;
    final list = [
      for (final p in [...root.all].reversed)
        if (!(jobs[p.id]?.trashed ?? false)) p
    ];
    // Equal or missing dates keep the newest first, so the sort is stable.
    mergeSort(list, compare: (a, b) {
      final order = rank(a).compareTo(rank(b));
      return order != 0 ? order : latest(b).compareTo(latest(a));
    });
    return list;
  }

  Widget sessions() => SessionList(
      switcher: switcher,
      active: tab == PageTab.workspace ? active : null,
      demo: api == null,
      settings: tab == PageTab.settings,
      archived: showArchived,
      locked: widget.checking,
      items: [
        for (final p in ordered)
          (
            id: p.id,
            title: projectName(p),
            unread: inbox.unread(project: p.id) > 0,
            removable: p.id != root.id,
            archived: p.archived,
            status: statusOf(p.id)
          )
      ],
      onNew: startSession,
      onSelect: (id) {
        chosen = true;
        frame.currentState?.closeDrawer();
        select(root.find(id));
        unawaited(openJob(id));
      },
      onDelete: (id) => remove(root.find(id)),
      onArchive: (id) => setArchived(id, true),
      onRestore: (id) => setArchived(id, false),
      onArchived: toggleArchived,
      onAction: control,
      onSettings: () {
        frame.currentState?.closeDrawer();
        show(PageTab.settings);
      });

  /// Reads a session and follows it to its newest turn, from the job that has
  /// the last message if that is known.
  Future<void> openJob(String id,
      {String? from, Future<CodingSession?>? first}) async {
    final worker = api;
    if (worker == null || !begun || id == root.id) return;
    final request = ++reading, seen = news;
    opening =
        coding.containsKey(id) || root.find(id).name.isEmpty ? null : id;
    poll?.cancel();
    CodingSession? session;
    Object? failure;
    try {
      session = await worker.latestSession(from ?? id, first: first);
    } catch (error) {
      failure = error;
    }
    if (!mounted || api != worker || request != reading) return;
    if (opening != null) setState(() => opening = null);
    if (session != null) {
      // What the stream brought since then is newer.
      if (news == seen || session.id != id) showSession(id, session);
    } else if (failure == null && from == null && active == id && gone(id)) {
      leaveDeleted();
      return;
    } else if (failure != null && !coding.containsKey(id) && active == id) {
      setState(() => error = failure);
    }
    watch(from: session == null ? from : null, failed: session == null);
  }

  void showSession(String opened, CodingSession session) {
    final job = session.job, before = root;
    if (!root.all.any((p) => p.id == opened)) return;
    if (!root.all.any((p) => p.id == job.id)) {
      root = root.add(root.id, child: Project(job.id, job.title));
    }
    final saved = root.find(job.id).binding;
    final repos = session.repos.where(RepoBinding.named).toList();
    if (repos.isNotEmpty && !listEquals(repos, saved?.repos)) {
      root = root.bind(
          job.id,
          RepoBinding(VcsProvider.github, repos.first,
              defaultBranch: repos.first == saved?.repo
                  ? saved!.defaultBranch
                  : 'main',
              others: repos.skip(1).toList()));
    }
    if (!legacyLifecycle &&
        !moving.contains(job.id) &&
        root.find(job.id).archivedAt != job.archivedAt) {
      root = root.archive(job.id, job.archivedAt);
    }
    if (!identical(root, before)) save();
    final moved = active == opened && opened != job.id;
    if (opened != job.id) placeNames[job.id] = placeNames[opened] ?? opened;
    final text = session.writing(writing[job.id]);
    setState(() {
      coding[job.id] = session;
      if (text == null) {
        writing.remove(job.id);
      } else {
        writing[job.id] = text;
      }
      if (moved) active = job.id;
    });
    if (moved) inbox.read(active);
    if (job.id != active || widget.account.isEmpty) return;
    kept.remove(active);
    kept[active] = session;
    while (kept.length > keptSessions) {
      kept.remove(kept.keys.first);
    }
  }

  /// Writes the copies when the app leaves the screen or this workspace closes,
  /// not while people read.
  void saveKept() {
    if (widget.account.isEmpty) return;
    final text = jsonEncode([
      for (final session in kept.values)
        if (session.copy case final copy?) copy
    ]);
    if (text == keptText) return;
    keptText = text;
    widget.keep(text);
  }

  /// The stream brings the changes of the open session.
  bool get following => follower?.open ?? false;

  void unfollow() {
    follower?.close();
    follower = null;
  }

  void follow(String id) {
    if (follower?.id == id || (rest?.isActive ?? false)) return;
    unfollow();
    follower = JobStream(api!, id, onJob: (session) {
      if (session.id != id) return;
      news++;
      if (session.next != null) {
        unfollow();
        unawaited(openJob(id, first: Future.value(session)));
        return;
      }
      final changed = coding[id]?.status != session.status;
      showSession(id, session);
      watch();
      if (changed) unawaited(loadJobs());
    }, onEnd: () {
      // A server without a stream is not asked again soon.
      rest = Timer(Duration(seconds: following ? 5 : 30), () {});
      follower = null;
      if (!(poll?.isActive ?? false)) watch(failed: true);
    });
  }

  /// Stops when the page of the open session leaves the screen, and catches up
  /// when it is back.
  void look() {
    if (!onScreen) {
      watch();
    } else if (coding.containsKey(active)) {
      unawaited(openJob(active));
    }
  }

  /// Follows the open session while its answer is on the way. Reads it again
  /// until the stream brings it, when the job that has the last message could
  /// not be read, or while a pull request can still change.
  void watch({String? from, bool failed = false}) {
    poll?.cancel();
    final session = coding[active];
    if (session == null || !onScreen) return unfollow();
    final soon = session.live || from != null;
    // A merge or a conflict on GitHub shows too, only not as fast.
    if (!soon && !session.pulls.any((pull) => pull.changes)) return unfollow();
    // Nothing starts while the work is paused. The list tells when that ends.
    if (session.status == 'waiting' && from == null && listed?.paused == true) {
      return unfollow();
    }
    if (from == null && ['running', 'waiting'].contains(session.status)) {
      follow(active);
      if (following) return;
    } else {
      unfollow();
    }
    poll = Timer(Duration(seconds: !soon ? 10 : (failed ? 4 : 2)), () {
      // The server sends queued messages when it lists the sessions.
      if (session.queue.isNotEmpty && !listing) unawaited(loadJobs());
      unawaited(openJob(active, from: from));
    });
  }

  void show(PageTab page) {
    setState(() {
      if (page != PageTab.workspace) stop();
      error = null;
      tab = page;
    });
    look();
  }

  Future<void> openSchedules() async {
    await Navigator.push<void>(
        context,
        MaterialPageRoute(
            builder: (_) => SchedulesView(api, projectId: active)));
  }

  Future<Asset?> attach() async {
    final id = active;
    final picked = await widget.app.pick();
    if (picked == null || !mounted) return null;
    await checkFile(picked);
    if (!mounted) return null;
    final file = await api?.uploadAttachment(picked) ?? picked;
    if (!mounted) return null;
    root = root.add(id, asset: file);
    save();
    if (id == active) {
      attached.add(file);
    } else {
      putBack(id, '', [file]);
    }
    return file;
  }

  /// Tells before the upload what the server would refuse.
  Future<void> checkFile(Asset picked) async {
    try {
      policy ??= await api?.attachmentPolicy();
    } catch (_) {
      // The server checks every file again.
    }
    if (!mounted) return;
    final problem = policy?.problem(strings, [...attached, picked]);
    if (problem != null) throw ExplainedError(problem);
  }

  /// The server never shows a file that no message names.
  void detach(Asset file) {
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

  /// Blasto Core as the server names it, or else the one that signed this
  /// account in, or the one that belongs to the address of Vibe.
  Uri get coreHome {
    final app = switcher.apps.where((app) => app.id == 'core').firstOrNull;
    final dev = Uri.parse(api!.origin).host.endsWith('.dev.blasto.dev');
    final issuer = api!.core?.provider.issuer;
    return app?.web.replace(path: '/') ??
        (issuer == null ? null : Uri.parse(issuer).replace(path: '/')) ??
        Uri.https(dev ? 'core.dev.blasto.dev' : 'core.blasto.dev', '/');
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
      if (api != null)
        for (final (title, page) in [
          (strings.coreMachines, coreHome.replace(fragment: 'machines')),
          (strings.coreKeys, coreHome)
        ])
          ListTile(
              contentPadding: inset,
              title: Text(title),
              subtitle: Text(strings.opensInCore),
              trailing: const Icon(Icons.open_in_new, size: 20),
              onTap: () => widget.app.browse(page)),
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

  /// Messages of a signed-in account go to Coding sessions.
  bool get online => api != null && flow != FlowMode.voice;

  /// The model that the server resolved for a session.
  String resolved(CodingSession session) => [
        session.model,
        session.family,
        if (session.speed.isNotEmpty) speed(Model('', session.speed))
      ].where((part) => part.isNotEmpty).join(' · ');

  Widget picker(bool audio) {
    final selected = audio ? speaker : selection;
    final session = online ? coding[active] : null;
    final name = audio ? strings.voice : strings.model;
    final onTap = live ? null : () => pickModel(audio);
    // Blasto Core resolves the automatic choice when a session starts.
    if (session != null || online && manual == null) {
      final model = session?.model ?? '', pace = session?.speed ?? '';
      return ComposerPill(name, model.isEmpty ? strings.automatic : model,
          suffix: model.isEmpty || pace.isEmpty ? null : speed(Model('', pace)),
          onTap: onTap);
    }
    return ComposerPill(name, selected.model.id,
        suffix: speed(selected.model), onTap: onTap);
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
              automatic: !audio && online
                  ? strings.modelByCore
                  : label(resolve(flow, voice: audio)),
              describe: (m) => '${m.family} · ${speed(m)}',
              fixed: !audio && online && coding.containsKey(active)
                  ? resolved(coding[active]!)
                  : null,
              flows: api == null
                  ? FlowMode.values
                  : const [FlowMode.chat, FlowMode.voice],
              flow: audio
                  ? null
                  : online
                      ? FlowMode.chat
                      : flow,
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
    final files = [...attached];
    if (text.isEmpty && files.isEmpty) return;
    chosen = true;
    // The server also names a message without words after its files.
    final shown = CodingMessage(
        text.isEmpty ? files.map((file) => file.name).join(', ') : text,
        [for (final file in files) SentFile(file.id, file.name)]);
    // The first message of the project itself opens a session.
    if (online && active == root.id) {
      final session = Project(newId(), '', binding: binding);
      root = root.add(root.id, child: session);
      active = session.id;
    }
    final fresh = active != root.id && current.name.isEmpty;
    if (fresh) root = root.rename(active, sessionTitle(shown.text));
    if (online && !coding.containsKey(active)) {
      root = root.bind(active, binding);
    }
    save();
    draft.clear();
    attached.clear();
    if (!online) {
      setState(() => messages.insert(
          0,
          ChatMessage(shown.text, metadata,
              mine: true, files: shown.files)));
      return;
    }
    await deliver(api!, active, text, files, shown, fresh: fresh);
  }

  /// A message that the server did not accept goes back into the composer.
  Future<void> deliver(Worker worker, String id, String text,
      List<Asset> files, CodingMessage shown,
      {required bool fresh}) async {
    var session = coding[id];
    final ids = [for (final file in files) file.id];
    // A read from before this message must not replace what is on screen.
    poll?.cancel();
    unfollow();
    reading++;
    opening = null;
    setState(() => sending = (
          session: id,
          message: ChatMessage(shown.text, const [],
              mine: true,
              files: shown.files,
              caption: fresh && manual != null
                  ? label(selection)
                  : null)
        ));
    final repos = binding?.repos ?? const <String>[], model = manual;
    try {
      // A listed session that was not read yet needs a reply, not a new start.
      if (session == null && !fresh && unconfirmed[id] != text) {
        session = await worker.latestSession(id);
      }
      if (session == null) unconfirmed[id] = text;
      final job = session == null
          ? await worker.startSession(id, text,
              repos: repos, model: model, files: ids)
          : await worker.reply(session, text, files: ids);
      unconfirmed.remove(id);
      // The message stays on screen when the next read fails.
      if (session == null) {
        coding[id] = CodingSession(
            job: CodingJob(id, sessionTitle(shown.text)),
            status: 'waiting',
            turn: CodingTurn([shown], ''));
      }
      unawaited(loadJobs());
      if (mounted && active == id) await openJob(id, from: job);
    } catch (_) {
      if (mounted) {
        putBack(id, text, files);
        if (active == id && session != null) unawaited(openJob(id));
      }
      rethrow;
    } finally {
      sending = null;
    }
  }

  /// Opens the choices of a question and puts the answer into the composer.
  Future<void> answer(CodingSession session) async {
    final answers = await Navigator.push<List<Json>>(
        context,
        MaterialPageRoute(
            builder: (_) => Clarifications([
                  {
                    'question': session.turn.reply,
                    'input_type': 'select',
                    'options': session.options,
                    'allow_custom': true
                  }
                ])));
    if (answers == null || !mounted || active != session.id) return;
    setState(() => draft.text = '${answers.first['answer']}');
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

  /// The session on the server and what was said by voice, newest first.
  List<ChatMessage> get conversation {
    // Nothing said shows on its own before the account is confirmed.
    final copy = begun || touched ? kept[active] : null;
    final session = coding[active] ?? copy, sent = sending;
    final written = [
      if (sent != null && sent.session == active) sent.message,
      if (session != null)
        ...sessionMessages(strings, session, resolved(session))
    ];
    return flow == FlowMode.voice
        ? [...messages, ...written]
        : [...written, ...messages];
  }

  Widget? footer() {
    if (sending?.session == active) return StatusLine(strings.working);
    final session = coding[active];
    if (session == null) return null;
    final id = session.id;
    return SessionFooter(session,
        onAnswer: busy ? null : () => answer(session),
        onPull: openPull,
        onRemove: busy
            ? null
            : (item) =>
                change(id, (worker) => worker.removeQueued(id, item.id)),
        onSteer: busy
            ? null
            : (item) => change(id, (worker) => worker.steerQueued(id, item.id)),
        onResume: busy ? null : () => control(id, SessionAction.resume),
        onApprove: busy ? null : () => approve(session),
        approving: session.version != null && approved[id] == session.version,
        onMerge: busy ? null : () => merge(session),
        onFile: busy ? null : download);
  }

  /// The messages of the open session are on their way, and nothing shows yet.
  bool get loading =>
      opening == active || widget.checking && known.contains(active);

  Widget transcript() {
    final list = conversation;
    final foot = footer();
    if (list.isEmpty && foot == null && loading) return const ChatOutline();
    final waiting = foot == null ? 0 : 1;
    Widget line(int number, Widget child) => ChatColumn(
        key: ValueKey(number),
        child: PageStorage(bucket: inside, child: child));
    // Short conversations start at the top and long ones open at the end.
    return Align(
        alignment: Alignment.topCenter,
        child: ListView.builder(
            // Every session keeps its own place.
            key: PageStorageKey('chat:${placeNames[active] ?? active}'),
            // Messages count from the oldest, so that a new one does not make
            // the others build again. The footer is 0.
            findChildIndexCallback: (key) {
              final number = (key as ValueKey<int>).value;
              if (number == 0) return waiting == 0 ? null : 0;
              final index = list.length - number + waiting;
              return index < waiting ? null : index;
            },
            reverse: true,
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            itemCount: list.length + waiting,
            itemBuilder: (_, i) {
              if (foot != null && i == 0) {
                return line(
                    0,
                    Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      if (writing[active] case final text?)
                        WritingView(text, key: ValueKey(active)),
                      foot
                    ]));
              }
              final entry = list[i - waiting];
              final next = i == waiting ? null : list[i - waiting - 1];
              return line(
                  list.length + waiting - i,
                  MessageView(entry,
                      onFile: api == null || busy ? null : download,
                      caption: entry.caption ??
                          (entry.selections.isEmpty ||
                                  identical(next?.selections, entry.selections)
                              ? null
                              : entry.selections.map(label).join('\n'))));
            }));
  }

  void openRepository() => show(PageTab.vcs);

  /// What the composer shows and a new session uses. The server refuses
  /// repositories that are not in the project.
  RepoBinding? get binding => api == null || coding.containsKey(active)
      ? current.binding
      : projectRepos.choose(current.binding);

  /// A session keeps its repositories once it has started.
  void openRepos() => api == null || coding.containsKey(active)
      ? openRepository()
      : run(chooseRepos);

  Future<void> chooseRepos() async {
    await loadRepos();
    if (!mounted) return;
    final id = active;
    final chosen = showModalBottomSheet<List<RepoBinding>>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 480),
        builder: (_) => SessionRepos(
            worker: api!,
            project: projectRepos,
            binding: binding,
            onAdded: (repos) {
              if (mounted) setState(() => projectRepos = repos);
            },
            onActivity: openRepository));
    unawaited(chosen.then((value) {
      if (value == null || !mounted || !root.all.any((p) => p.id == id)) return;
      setState(() => root = root.bind(id, value.firstOrNull));
      save();
    }));
  }

  Widget composer(bool roomy) {
    final audio = flow == FlowMode.voice;
    final running = !audio &&
        !current.archived &&
        sending?.session != active &&
        coding[active]?.status == 'running';
    final demoVoice = api == null && !kReleaseMode;
    final typing = !audio || demoVoice && live && !muted;
    final binding = this.binding;
    final bound = binding != null && binding.valid;
    final more =
        bound && binding.others.isNotEmpty ? ' +${binding.others.length}' : '';
    final split = roomy || BlastoTokens.of(context).dark;
    final repo = !bound
        ? strings.repository
        : (roomy ? binding.repo : binding.repo.split('/').last) + more;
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
                        : conversation.isEmpty && !loading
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
                outlined: true,
                onTap: busy ? null : openRepos),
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
            ListenableBuilder(
                listenable: draft,
                builder: (context, _) => running &&
                        attached.isEmpty &&
                        draft.text.trim().isEmpty
                    ? RoundAction(
                        strings.stopTask,
                        Icons.stop,
                        busy
                            ? null
                            : () => control(active, SessionAction.stop))
                    : RoundAction(strings.send, Icons.arrow_upward,
                        busy || current.archived || moving.contains(active)
                            ? null
                            : () => run(send))),
        ]);
  }

  /// Why no session moves on, with a way out if there is one.
  Widget notice(CodingState state) {
    final time = state.synced;
    return Row(children: [
      Expanded(
          child: Semantics(
              liveRegion: true,
              child: Text(
                  !state.lost
                      ? strings.queuePaused
                      : time == null
                          ? strings.offlineCopy
                          : strings.offlineSince(formatDateTime(
                              time.toLocal(), strings.localeName)),
                  style: TextStyle(
                      color: BlastoTokens.of(context)
                          .status(StatusTone.warning)
                          .text)))),
      if (!state.lost)
        TextButton(
            onPressed: busy
                ? null
                : () => change(active, (worker) => worker.resumeWork()),
            child: Text(strings.start))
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
                        if (listed case final state?
                            when state.lost || state.paused)
                          notice(state),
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
                                          : () => setState(
                                              () => detach(file)))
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
                      ExplainedError(:final message) => message,
                      WorkerError(code: 'repo_not_in_project') =>
                        strings.repoNotInProject,
                      WorkerError(:final reason) when reason.isNotEmpty =>
                        reason,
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
    // The other pages ask the server as soon as they show.
    final tab = widget.checking ? PageTab.workspace : this.tab;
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
                    onPressed: widget.checking
                        ? null
                        : () => showModalBottomSheet<void>(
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
          if (busy && !home)
            const Later(LinearProgressIndicator(minHeight: 2)),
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
                key: ValueKey((
                  active,
                  binding?.provider,
                  binding?.repo,
                  strings.localeName
                )),
                worker: api,
                project: active,
                binding: binding,
                onOpen: openPull,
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
        child: Listener(
            onPointerDown: (_) => touched = true,
            // Screen readers and keyboards move the focus without a touch.
            child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                includeSemantics: false,
                onFocusChange: (_) => touched = true,
                child: Row(children: [
                  if (docked)
                    Material(
                        color: tokens.sunken,
                        shape: Border(right: BorderSide(color: tokens.line)),
                        child: SizedBox(width: 264, child: sessions())),
                  Expanded(
                      child: MediaQuery.removePadding(
                          context: context, removeLeft: docked, child: page)),
                ]))));
  }
}

/// First line of a message, short enough for a title.
String sessionTitle(String text) {
  final line = text.trim().split('\n').first.trim().characters;
  return line.length > 48 ? '${line.take(47)}…' : '$line';
}

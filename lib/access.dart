import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:url_launcher/url_launcher.dart';
import 'blasto_accounts.dart';
import 'blasto_login.dart';
import 'core_sso.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'qr_login.dart';
import 'qr_scan.dart';
import 'server.dart';
import 'setup_email.dart';
import 'theme.dart';

Future<bool> openBrowser(Uri url) =>
    launchUrl(url, mode: LaunchMode.inAppBrowserView);

/// Opens a page in the default browser of the phone. False means that no app
/// could open it.
Future<bool> openOutside(Uri url,
    {Future<bool> Function(Uri, {LaunchMode mode}) launch = launchUrl}) async {
  if (!url.isScheme('https')) return false;
  try {
    return await launch(url, mode: LaunchMode.externalApplication);
  } catch (_) {
    // Android throws when it has no app for the link.
    return false;
  }
}

class Access extends StatefulWidget {
  const Access(this.servers, this.connect,
      {super.key,
      this.worker,
      this.login,
      this.coreLogin,
      this.qrLogin,
      this.coreCallbacks,
      this.browse = openBrowser,
      this.onAccount,
      this.factory = Worker.new});
  final ValueChanged<Json>? onAccount;
  final Servers servers;
  final Worker? worker;
  final Worker Function(String) factory;
  final Future<void> Function(String?) connect;
  final void Function(String)? login;
  final void Function(CoreSession)? coreLogin;
  final Future<void> Function(BlastoAccount)? qrLogin;
  final Stream<Uri>? coreCallbacks;
  final Future<bool> Function(Uri) browse;
  @override
  State<Access> createState() => _AccessState();
}

class _AccessState extends State<Access> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  late final host = TextEditingController(
      text: displayBlastoUrl(widget.servers.blastoUrl, widget.servers.active));
  late final emailField = TextEditingController();
  late final passwordField = TextEditingController();
  String token = '', email = '', password = '', code = '', method = 'totp';
  Json? challenge;
  bool busy = false, awaitingToken = false, moreOpen = false;
  String status = '';
  StatusTone statusTone = StatusTone.info;
  CoreSignIn? coreSignIn;
  StreamSubscription<Uri>? callbacks;
  Worker? probe;

  Worker? get api => widget.worker;

  @override
  void initState() {
    super.initState();
    listen();
  }

  @override
  void didUpdateWidget(Access oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coreCallbacks != widget.coreCallbacks) listen();
  }

  void listen() {
    callbacks?.cancel();
    callbacks = widget.coreCallbacks?.listen((uri) {
      if (coreSignIn != null) run(() => finishCore(uri));
    });
  }

  Future<BlastoTargets> resolve() async {
    final typed = host.text;
    await widget.servers.rememberBlastoUrl(typed);
    final client =
        api?.client ?? (probe ??= widget.factory(normalize(typed))).client;
    return resolveBlasto(typed, client);
  }

  Future<Worker> readyWorker() async {
    await connectVibe();
    await WidgetsBinding.instance.endOfFrame;
    final worker = api;
    if (worker == null) throw FormatException(strings.healthFailed);
    return worker;
  }

  Future<void> connectVibe({bool start = false}) async {
    final targets = await resolve();
    host.text = displayBlastoUrl(widget.servers.blastoUrl, targets.vibe);
    if (widget.worker?.origin != targets.vibe || widget.worker?.token != null) {
      await widget.connect(targets.vibe);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (start) await startCore();
  }

  Future<void> openEmail(EmailPage page) async {
    final worker = await readyWorker();
    if (!mounted) return;
    page.open(context, worker, email: emailField.text.trim());
  }

  Future<void> startCore() async {
    final worker = api;
    if (worker == null) {
      throw FormatException(strings.healthFailed);
    }
    if (!await usesCore(worker.origin, worker.client)) {
      moreOpen = true;
      throw FormatException(strings.coreUnavailable);
    }
    coreSignIn = null;
    final provider = await CoreProvider.find(worker.origin, worker.client);
    if (!mounted) return;
    final attempt = coreSignIn = CoreSignIn(provider);
    status = strings.coreContinue;
    statusTone = StatusTone.info;
    if (widget.browse == openBrowser) {
      try {
        final callback = await FlutterWebAuth2.authenticate(
          url: attempt.url.toString(),
          callbackUrlScheme: 'blasto-vibe',
        );
        await finishCore(Uri.parse(callback));
        return;
      } on Exception {
        // Fall back to the in-app browser when the auth session is unavailable.
      }
    }
    if (!await widget.browse(attempt.url)) {
      coreSignIn = null;
      throw const CoreSsoException('Browser unavailable');
    }
  }

  Future<void> scanQr() async {
    final raw = await scanQrLogin(context);
    if (raw == null || !mounted) return;
    final QrLoginLink link;
    try {
      link = parseQrLogin(raw);
    } on FormatException {
      throw FormatException(strings.qrInvalid);
    }
    if (!link.isLink) throw FormatException(strings.qrInvalid);
    final client =
        api?.client ?? (probe ??= widget.factory(link.core)).client;
    final BlastoAccount account;
    try {
      account = await redeemQrLogin(link, client);
    } on FormatException {
      throw FormatException(strings.qrFailed);
    }
    await widget.servers.rememberBlastoUrl(account.blastoUrl);
    if (widget.qrLogin != null) {
      await widget.qrLogin!(account);
      return;
    }
    throw FormatException(strings.qrFailed);
  }

  Future<void> finishCore(Uri callback) async {
    final attempt = coreSignIn!;
    final code = attempt.code(callback);
    coreSignIn = null;
    final session = await attempt.exchange(code, api!.client);
    if (mounted) widget.coreLogin!(session);
  }

  @override
  void dispose() {
    callbacks?.cancel();
    host.dispose();
    emailField.dispose();
    passwordField.dispose();
    if (probe != null && probe!.client != widget.worker?.client) {
      probe!.client.close();
    }
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      status = '';
      statusTone = StatusTone.info;
    });
    try {
      await action();
      if (mounted && status.isEmpty) statusTone = StatusTone.success;
    } on FormatException catch (e) {
      if (!mounted) return;
      status =
          e.message == invalidHostMessage ? strings.invalidHost : e.message;
      statusTone = StatusTone.danger;
    } on CoreSsoException {
      if (mounted) {
        status = strings.coreSignInFailed;
        statusTone = StatusTone.danger;
      }
    } catch (_) {
      if (mounted) {
        status = strings.accessFailed;
        statusTone = StatusTone.danger;
      }
    }
    if (mounted) {
      setState(() {
        busy = false;
      });
    }
  }

  Future<void> test() async {
    final targets = await resolve();
    host.text = displayBlastoUrl(widget.servers.blastoUrl, targets.vibe);
    final worker = widget.factory(targets.vibe)..language = strings.localeName;
    try {
      final ok = await worker.healthy();
      if (!mounted) return;
      status = ok ? strings.serverHealthy : strings.healthFailed;
      statusTone = ok ? StatusTone.success : StatusTone.danger;
    } finally {
      if (worker.client != api?.client) worker.client.close();
    }
  }

  Future<void> authenticate() async {
    email = emailField.text;
    password = passwordField.text;
    final worker = await readyWorker();
    final data = challenge;
    final response = data == null
        ? await worker.request('/auth/login',
            data: {'email': email.trim(), 'password': password})
        : await worker.request('/auth/verify', data: {
            'challengeId': data['challengeId'],
            'method': method,
            if (method == 'totp')
              'code': code
            else
              'credential': await native.invokeMapMethod<String, dynamic>(
                  'passkey', {'origin': worker.origin, ...data})
          });
    final session = response['token'] ?? response['sessionToken'];
    if (session is String && session.isNotEmpty) {
      if (!mounted) return;
      TextInput.finishAutofillContext(shouldSave: true);
      widget.onAccount?.call(response);
      widget.login!(session);
      return;
    }
    if (!mounted) return;
    final methods = (response['methods'] as List?)
        ?.whereType<String>()
        .where(['totp', 'webauthn', 'passkey'].contains);
    if (methods == null || methods.isEmpty) {
      throw FormatException(strings.unsupportedLogin);
    }
    challenge = {...response, 'methods': methods.toList()};
    method = methods.first;
  }

  Widget button(String title, Future<void> Function() action) => FilledButton(
      onPressed: busy ? null : () => run(action), child: Text(title));

  Widget link(String title, VoidCallback onPressed) => TextButton(
      style:
          TextButton.styleFrom(foregroundColor: BlastoTokens.of(context).soft),
      onPressed: busy ? null : onPressed,
      child: Text(title));

  Widget provider(String title, String path) => OutlinedButton(
      onPressed: busy
          ? null
          : () => run(() async {
                final worker = await readyWorker();
                final uri = Uri.parse('${worker.origin}/api/auth/$path');
                if (!await launchUrl(uri,
                    mode: LaunchMode.externalApplication)) {
                  throw StateError('Browser');
                }
                awaitingToken = true;
                moreOpen = true;
                status = strings.pasteToken;
                statusTone = StatusTone.info;
              }),
      child: Text(title));

  List<Widget> secondFactor() => [
        Text(strings.twoFactor),
        for (final m in challenge!['methods'])
          ChoiceChip(
              label: Text(m == 'totp' ? strings.authenticator : strings.passkey),
              selected: method == m,
              onSelected: (_) => setState(() => method = m)),
        if (method == 'totp')
          TextField(
              onChanged: (v) => code = v,
              keyboardType: TextInputType.number,
              maxLength: 6,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: strings.currentCode)),
        button(method == 'totp' ? strings.verify : strings.usePasskey, () async {
          if (method == 'totp' && code.length != 6) {
            throw FormatException(strings.sixDigits);
          }
          await authenticate();
        }),
        TextButton(
            onPressed: () => setState(() {
                  challenge = null;
                  password = email = code = token = '';
                }),
            child: Text(strings.back)),
      ];

  List<Widget> moreOptions() => [
        OutlinedButton(
            onPressed: busy ? null : () => run(test),
            child: Text(strings.testConnection)),
        link(strings.guidedSetup, () => run(() => openEmail(EmailPage.setup))),
        link(strings.offline, () => run(() => widget.connect(null))),
        AutofillGroup(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
              TextField(
                  controller: emailField,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [
                    AutofillHints.username,
                    AutofillHints.email
                  ],
                  decoration: InputDecoration(labelText: strings.email)),
              TextField(
                  controller: passwordField,
                  obscureText: true,
                  keyboardType: TextInputType.visiblePassword,
                  textInputAction: TextInputAction.done,
                  autofillHints: const [AutofillHints.password],
                  onSubmitted: (_) => run(authenticate),
                  decoration: InputDecoration(labelText: strings.password)),
            ])),
        button(strings.signIn, authenticate),
        provider('GitHub', 'github'),
        provider('Cloudflare Access', 'cloudflare'),
        link(strings.forgotPassword,
            () => run(() => openEmail(EmailPage.forgot))),
        if (awaitingToken) ...[
          TextField(
              obscureText: true,
              onChanged: (v) => token = v,
              decoration: InputDecoration(labelText: strings.tokenLabel)),
          OutlinedButton(
              onPressed: busy
                  ? null
                  : () => run(() async {
                        final value = token
                            .trim()
                            .replaceFirst(
                                RegExp(r'^Bearer\s+', caseSensitive: false), '')
                            .trim();
                        if (value.isEmpty) {
                          throw FormatException(strings.enterToken);
                        }
                        await readyWorker();
                        widget.login!(value);
                      }),
              child: Text(strings.continueAction)),
        ],
        for (final (page, title) in [
          (EmailPage.reset, strings.resetPassword),
          (EmailPage.verify, strings.verifyEmail),
        ])
          link(title, () => run(() => openEmail(page))),
      ];

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    return Center(
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(cardRadius),
                        boxShadow: [
                          BoxShadow(
                              color: tokens.barrier.withValues(alpha: 0.08),
                              blurRadius: 24,
                              offset: const Offset(0, 8))
                        ]),
                    child: Material(
                        color: tokens.surface,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(cardRadius),
                            side: BorderSide(color: tokens.line)),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                  height: 4,
                                  decoration: BoxDecoration(
                                      gradient: LinearGradient(colors: [
                                    tokens.accent,
                                    tokens.accentStrong,
                                    const Color(0xFFF2C14E)
                                  ]))),
                              Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(24, 28, 24, 24),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      spacing: 12,
                                      children: [
                                        Center(
                                            child: ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(16),
                                                child: Image.asset(
                                                    'assets/repo-icons/vibe-512.png',
                                                    width: 72,
                                                    height: 72,
                                                    excludeFromSemantics:
                                                        true))),
                                        Text(strings.appName,
                                            textAlign: TextAlign.center,
                                            style: Theme.of(context)
                                                .textTheme
                                                .titleLarge
                                                ?.copyWith(
                                                    fontWeight:
                                                        FontWeight.w600)),
                                        if (challenge == null) ...[
                                          TextField(
                                              controller: host,
                                              keyboardType: TextInputType.url,
                                              autocorrect: false,
                                              decoration: InputDecoration(
                                                  labelText: strings.urlLabel,
                                                  hintText: strings.urlHint)),
                                          button(strings.coreSignIn,
                                              () => connectVibe(start: true)),
                                          OutlinedButton(
                                              onPressed: busy
                                                  ? null
                                                  : () => run(scanQr),
                                              child: Text(strings.scanQr)),
                                          Text(strings.oneSignIn,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                  color: tokens.muted,
                                                  fontSize: 13)),
                                        ] else
                                          ...secondFactor(),
                                        Theme(
                                            data: Theme.of(context).copyWith(
                                                dividerColor:
                                                    Colors.transparent),
                                            child: ExpansionTile(
                                                key: ValueKey(moreOpen),
                                                initiallyExpanded: moreOpen,
                                                maintainState: true,
                                                tilePadding: EdgeInsets.zero,
                                                childrenPadding:
                                                    const EdgeInsets.only(
                                                        top: 8),
                                                title: Text(strings.moreOptions,
                                                    style: TextStyle(
                                                        color: tokens.muted,
                                                        fontSize: 14)),
                                                children: [
                                                  Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .stretch,
                                                      spacing: 12,
                                                      children: moreOptions())
                                                ])),
                                        if (busy)
                                          const LinearProgressIndicator(),
                                        if (status.isNotEmpty)
                                          Text(status,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                  color: tokens
                                                      .status(statusTone)
                                                      .text)),
                                      ]))
                            ]))))));
  }
}

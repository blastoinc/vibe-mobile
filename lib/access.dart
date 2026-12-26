import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'core_sso.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'server.dart';
import 'setup_email.dart';
import 'theme.dart';

Future<bool> openBrowser(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

class Access extends StatefulWidget {
  const Access(this.servers, this.connect,
      {super.key,
      this.worker,
      this.login,
      this.coreLogin,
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
  final Stream<Uri>? coreCallbacks;
  final Future<bool> Function(Uri) browse;
  @override
  State<Access> createState() => _AccessState();
}

class _AccessState extends State<Access> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  late final host = TextEditingController(text: widget.servers.active);
  String token = '', email = '', password = '', code = '', method = 'totp';
  Json? challenge;
  bool busy = false, awaitingToken = false;
  String status = '';
  StatusTone statusTone = StatusTone.info;
  bool core = false;
  CoreSignIn? coreSignIn;
  StreamSubscription<Uri>? callbacks;
  @override
  void initState() {
    super.initState();
    if (widget.coreLogin == null) return;
    callbacks = widget.coreCallbacks?.listen((uri) {
      if (coreSignIn != null) run(() => finishCore(uri));
    });
    findCore();
  }

  Future<void> findCore() async {
    final api = widget.worker!;
    try {
      final found = await usesCore(api.origin, api.client);
      if (mounted) setState(() => core = found);
    } catch (_) {
      // The other sign-in methods stay available.
    }
  }

  Future<void> startCore() async {
    final api = widget.worker!;
    coreSignIn = null;
    final provider = await CoreProvider.find(api.origin, api.client);
    if (!mounted) return;
    final attempt = coreSignIn = CoreSignIn(provider);
    status = strings.coreContinue;
    statusTone = StatusTone.info;
    if (!await widget.browse(attempt.url)) {
      coreSignIn = null;
      throw const CoreSsoException('Browser unavailable');
    }
  }

  Future<void> finishCore(Uri callback) async {
    final attempt = coreSignIn!;
    // A callback for another attempt throws here and leaves this one open.
    final code = attempt.code(callback);
    coreSignIn = null;
    final session = await attempt.exchange(code, widget.worker!.client);
    if (mounted) widget.coreLogin!(session);
  }

  @override
  void dispose() {
    callbacks?.cancel();
    host.dispose();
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

  Future<void> test(bool save) async {
    final url = normalize(host.text);
    host.text = url;
    final api = widget.factory(url)..language = strings.localeName;
    try {
      final ok = await api.healthy();
      if (!mounted) return;
      status = ok ? strings.serverHealthy : strings.healthFailed;
      statusTone = ok ? StatusTone.success : StatusTone.danger;
      if (ok && save) await widget.connect(url);
    } finally {
      api.client.close();
    }
  }

  Future<void> authenticate() async {
    final api = widget.worker!;
    final data = challenge;
    final response = data == null
        ? await api.request('/auth/login',
            data: {'email': email.trim(), 'password': password})
        : await api.request('/auth/verify', data: {
            'challengeId': data['challengeId'],
            'method': method,
            if (method == 'totp')
              'code': code
            else
              'credential': await native.invokeMapMethod<String, dynamic>(
                  'passkey', {'origin': api.origin, ...data})
          });
    final session = response['token'] ?? response['sessionToken'];
    if (session is String && session.isNotEmpty) {
      if (!mounted) return;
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

  Widget more(List<Widget> children) => ExpansionTile(
      maintainState: true,
      shape: const Border(),
      tilePadding: const EdgeInsets.symmetric(horizontal: 12),
      childrenPadding: const EdgeInsets.symmetric(vertical: 8),
      title: Text(strings.more),
      children: [
        Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: children)
      ]);

  Widget link(String title, VoidCallback onPressed) =>
      TextButton(
          style: TextButton.styleFrom(
              foregroundColor: BlastoTokens.of(context).soft),
          onPressed: busy ? null : onPressed,
          child: Text(title));

  Widget provider(String title, String path) => OutlinedButton(
      onPressed: busy
          ? null
          : () => run(() async {
                final uri = Uri.parse('${widget.worker!.origin}/api/auth/$path');
                if (!await launchUrl(uri,
                    mode: LaunchMode.externalApplication)) {
                  throw StateError('Browser');
                }
                awaitingToken = true;
                status = strings.pasteToken;
                statusTone = StatusTone.info;
              }),
      child: Text(title));

  List<Widget> setup() => [
        TextField(
            controller: host,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
                labelText: strings.urlLabel, hintText: strings.urlHint)),
        button(strings.connect, () => test(true)),
        for (final url in widget.servers.saved)
          ListTile(
              title: Text(url),
              onTap: busy
                  ? null
                  : () {
                      host.text = url;
                      run(() => test(true));
                    }),
        more([
          OutlinedButton(
              onPressed: busy ? null : () => run(() => test(false)),
              child: Text(strings.testConnection)),
          link(strings.guidedSetup, () => EmailPage.setup.open(context, null)),
        ]),
      ];

  List<Widget> signIn() => [
        if (core) ...[
          button(strings.coreSignIn, startCore),
          const Divider(),
        ],
        TextField(
            keyboardType: TextInputType.emailAddress,
            onChanged: (v) => email = v,
            decoration: InputDecoration(labelText: strings.email)),
        TextField(
            obscureText: true,
            onChanged: (v) => password = v,
            decoration: InputDecoration(labelText: strings.password)),
        button(strings.signIn, authenticate),
        provider('GitHub', 'github'),
        provider('Cloudflare Access', 'cloudflare'),
        link(
            strings.forgotPassword,
            () => EmailPage.forgot
                .open(context, widget.worker, email: email.trim())),
        more([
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
                                  RegExp(r'^Bearer\s+', caseSensitive: false),
                                  '')
                              .trim();
                          if (value.isEmpty) {
                            throw FormatException(strings.enterToken);
                          }
                          widget.login!(value);
                        }),
                child: Text(strings.continueAction)),
          ],
          for (final (page, title) in [
            (EmailPage.reset, strings.resetPassword),
            (EmailPage.verify, strings.verifyEmail),
            (EmailPage.setup, strings.guidedSetup)
          ])
            link(
                title,
                () => page.open(context, widget.worker,
                    email: email.trim())),
        ]),
      ];

  List<Widget> secondFactor() => [
        Text(strings.twoFactor),
        for (final m in challenge!['methods'])
          ChoiceChip(
              label:
                  Text(m == 'totp' ? strings.authenticator : strings.passkey),
              selected: method == m,
              onSelected: (_) => setState(() => method = m)),
        if (method == 'totp')
          TextField(
              onChanged: (v) => code = v,
              keyboardType: TextInputType.number,
              maxLength: 6,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: strings.currentCode)),
        button(method == 'totp' ? strings.verify : strings.usePasskey,
            () async {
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

  @override
  Widget build(BuildContext context) {
    final login = widget.login != null;
    return Center(
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      Image.asset('assets/repo-icons/vibe-512.png',
                          height: 48, excludeFromSemantics: true),
                      Text(strings.appName,
                          textAlign: TextAlign.center,
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.w600)),
                      if (login)
                        Text(Uri.parse(widget.worker!.origin).authority,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: BlastoTokens.of(context).muted)),
                      const SizedBox(height: 4),
                      if (!login)
                        ...setup()
                      else if (challenge == null)
                        ...signIn()
                      else
                        ...secondFactor(),
                      if (busy) const LinearProgressIndicator(),
                      if (status.isNotEmpty)
                        Text(status,
                            style: TextStyle(
                                color: BlastoTokens.of(context)
                                    .status(statusTone)
                                    .text)),
                      if (login)
                        link(strings.switchServer,
                            () => run(() => widget.connect(''))),
                      link(strings.offline,
                          () => run(() => widget.connect(null))),
                    ]))));
  }
}

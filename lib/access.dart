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
  bool busy = false;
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
  @override
  Widget build(BuildContext context) {
    final login = widget.login != null;
    return Center(
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 14,
                    children: [
                      Icon(Icons.graphic_eq_rounded,
                          size: 46,
                          color: Theme.of(context).colorScheme.primary),
                      Text(strings.appName,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineMedium),
                      if (!login) ...[
                        Text(strings.connectWorkspace,
                            textAlign: TextAlign.center),
                        TextField(
                            controller: host,
                            keyboardType: TextInputType.url,
                            autocorrect: false,
                            decoration: InputDecoration(
                                labelText: strings.urlLabel,
                                hintText: strings.urlHint)),
                        button(strings.connect, () => test(true)),
                        OutlinedButton(
                            onPressed:
                                busy ? null : () => run(() => test(false)),
                            child: Text(strings.testConnection)),
                        for (final url in widget.servers.saved)
                          ListTile(
                              title: Text(url),
                              leading: const Icon(Icons.dns_outlined),
                              onTap: busy
                                  ? null
                                  : () {
                                      host.text = url;
                                      run(() => test(true));
                                    }),
                      ] else if (challenge == null) ...[
                        Text(widget.worker!.origin,
                            textAlign: TextAlign.center),
                        if (core) ...[
                          button(strings.coreSignIn, startCore),
                          const Divider(),
                        ],
                        TextField(
                            obscureText: true,
                            onChanged: (v) => token = v,
                            decoration:
                                InputDecoration(labelText: strings.tokenLabel)),
                        button(strings.useToken, () async {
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
                        const Divider(),
                        TextField(
                            keyboardType: TextInputType.emailAddress,
                            onChanged: (v) => email = v,
                            decoration:
                                InputDecoration(labelText: strings.email)),
                        TextField(
                            obscureText: true,
                            onChanged: (v) => password = v,
                            decoration:
                                InputDecoration(labelText: strings.password)),
                        button(strings.signIn, authenticate),
                        Wrap(alignment: WrapAlignment.center, children: [
                          for (final (page, title) in [
                            (EmailPage.forgot, strings.forgotPassword),
                            (EmailPage.reset, strings.resetPassword),
                            (EmailPage.verify, strings.verifyEmail)
                          ])
                            TextButton(
                                onPressed: busy
                                    ? null
                                    : () => page.open(context, widget.worker,
                                        email: email.trim()),
                                child: Text(title)),
                        ]),
                        for (final provider in ['Cloudflare Access', 'GitHub'])
                          OutlinedButton(
                              onPressed: busy
                                  ? null
                                  : () => run(() async {
                                        final uri = Uri.parse(
                                            '${widget.worker!.origin}/api/auth/${provider == 'GitHub' ? 'github' : 'cloudflare'}');
                                        if (!await launchUrl(uri,
                                            mode: LaunchMode
                                                .externalApplication)) {
                                          throw StateError('Browser');
                                        }
                                        status = strings.pasteToken;
                                        statusTone = StatusTone.info;
                                      }),
                              child: Text(provider)),
                      ] else ...[
                        Text(strings.twoFactor),
                        for (final m in challenge!['methods'])
                          ChoiceChip(
                              label: Text(m == 'totp'
                                  ? strings.authenticator
                                  : strings.passkey),
                              selected: method == m,
                              onSelected: (_) => setState(() => method = m)),
                        if (method == 'totp')
                          TextField(
                              onChanged: (v) => code = v,
                              keyboardType: TextInputType.number,
                              maxLength: 6,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly
                              ],
                              decoration: InputDecoration(
                                  labelText: strings.currentCode)),
                        button(
                            method == 'totp'
                                ? strings.verify
                                : strings.usePasskey, () async {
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
                      ],
                      if (challenge == null)
                        TextButton(
                            onPressed: busy
                                ? null
                                : () => EmailPage.setup.open(
                                    context, login ? widget.worker : null),
                            child: Text(strings.guidedSetup)),
                      if (busy) const LinearProgressIndicator(),
                      if (status.isNotEmpty)
                        Text(status,
                            style: TextStyle(
                                color: BlastoTokens.of(context)
                                    .status(statusTone)
                                    .text)),
                      if (login)
                        TextButton(
                            onPressed: busy
                                ? null
                                : () => run(() => widget.connect('')),
                            child: Text(strings.switchServer)),
                      TextButton(
                          onPressed: busy
                              ? null
                              : () => run(() => widget.connect(null)),
                          child: Text(strings.offline)),
                    ]))));
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'domain.dart';
import 'server.dart';
import 'setup_email.dart';

class Access extends StatefulWidget {
  const Access(this.servers, this.connect,
      {super.key, this.worker, this.login, this.factory = Worker.new});
  final Servers servers;
  final Worker? worker;
  final Worker Function(String) factory;
  final Future<void> Function(String?) connect;
  final void Function(String)? login;
  @override
  State<Access> createState() => _AccessState();
}

class _AccessState extends State<Access> {
  late final host = TextEditingController(text: widget.servers.active);
  String token = '', email = '', password = '', code = '', method = 'totp';
  Json? challenge;
  bool busy = false;
  String status = '';
  @override
  void dispose() {
    host.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      status = '';
    });
    try {
      await action();
    } on FormatException catch (e) {
      status = e.message;
    } catch (_) {
      status =
          'Could not complete request. Check your connection and credentials.';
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
    final api = widget.factory(url);
    try {
      final ok = await api.healthy();
      status = ok ? 'Server healthy' : 'Health check failed';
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
      widget.login!(session);
      return;
    }
    final methods = (response['methods'] as List?)
        ?.whereType<String>()
        .where(['totp', 'webauthn', 'passkey'].contains);
    if (methods == null || methods.isEmpty) {
      throw const FormatException('No supported sign-in method');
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
                      Text('Blasto Vibe',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineMedium),
                      if (!login) ...[
                        const Text('Connect your Cloudflare workspace',
                            textAlign: TextAlign.center),
                        TextField(
                            controller: host,
                            keyboardType: TextInputType.url,
                            autocorrect: false,
                            decoration: const InputDecoration(
                                labelText: 'Cloudflare URL',
                                hintText: 'https://vibe.blasto.dev')),
                        button('Connect', () => test(true)),
                        OutlinedButton(
                            onPressed:
                                busy ? null : () => run(() => test(false)),
                            child: const Text('Test connection')),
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
                        TextField(
                            obscureText: true,
                            onChanged: (v) => token = v,
                            decoration: const InputDecoration(
                                labelText: 'Bearer or session token')),
                        button('Use token', () async {
                          final value = token
                              .trim()
                              .replaceFirst(
                                  RegExp(r'^Bearer\s+', caseSensitive: false),
                                  '')
                              .trim();
                          if (value.isEmpty) {
                            throw const FormatException('Enter a token');
                          }
                          widget.login!(value);
                        }),
                        const Divider(),
                        TextField(
                            keyboardType: TextInputType.emailAddress,
                            onChanged: (v) => email = v,
                            decoration:
                                const InputDecoration(labelText: 'Email')),
                        TextField(
                            obscureText: true,
                            onChanged: (v) => password = v,
                            decoration:
                                const InputDecoration(labelText: 'Password')),
                        button('Sign in', authenticate),
                        Wrap(alignment: WrapAlignment.center, children: [
                          for (final page in [
                            EmailPage.forgot,
                            EmailPage.reset,
                            EmailPage.verify
                          ])
                            TextButton(
                                onPressed: busy
                                    ? null
                                    : () => page.open(context, widget.worker,
                                        email: email.trim()),
                                child: Text(page.title)),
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
                                        status =
                                            'Paste the session token returned by your server.';
                                      }),
                              child: Text(provider)),
                      ] else ...[
                        const Text('Two-factor authentication'),
                        for (final m in challenge!['methods'])
                          ChoiceChip(
                              label: Text(m == 'totp'
                                  ? 'Authenticator app'
                                  : 'Passkey / security key'),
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
                              decoration: const InputDecoration(
                                  labelText: 'Current 6-digit code')),
                        button(method == 'totp' ? 'Verify' : 'Use passkey',
                            () async {
                          if (method == 'totp' && code.length != 6) {
                            throw const FormatException('Enter six digits');
                          }
                          await authenticate();
                        }),
                        TextButton(
                            onPressed: () => setState(() {
                                  challenge = null;
                                  password = email = code = token = '';
                                }),
                            child: const Text('Back')),
                      ],
                      if (challenge == null)
                        TextButton(
                            onPressed: busy
                                ? null
                                : () => EmailPage.setup.open(
                                    context, login ? widget.worker : null),
                            child: const Text('Guided setup')),
                      if (busy) const LinearProgressIndicator(),
                      if (status.isNotEmpty) Text(status),
                      if (login)
                        TextButton(
                            onPressed: busy
                                ? null
                                : () => run(() => widget.connect('')),
                            child: const Text('Switch server')),
                      TextButton(
                          onPressed: busy
                              ? null
                              : () => run(() => widget.connect(null)),
                          child: const Text('Demo / Offline')),
                    ]))));
  }
}

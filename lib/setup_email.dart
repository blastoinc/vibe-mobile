import 'dart:convert';

import 'package:flutter/material.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'server.dart';
import 'theme.dart';

enum EmailPage {
  setup,
  forgot,
  reset,
  verify,
  preferences,
  admin;

  String get title =>
      localizedTitle(lookupAppLocalizations(const Locale('en')));

  String localizedTitle(AppLocalizations strings) => switch (this) {
        EmailPage.setup => strings.guidedSetup,
        EmailPage.forgot => strings.forgotPassword,
        EmailPage.reset => strings.resetPassword,
        EmailPage.verify => strings.verifyEmail,
        EmailPage.preferences => strings.emailPreferencesTitle,
        EmailPage.admin => strings.emailAdminTitle,
      };

  void open(BuildContext context, Worker? api, {String email = ''}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => SetupEmailPage(this, api, email: email)));
  }
}

class SetupEmailPage extends StatefulWidget {
  const SetupEmailPage(this.page, this.api, {super.key, this.email = ''});
  final EmailPage page;
  final Worker? api;
  final String email;

  @override
  State<SetupEmailPage> createState() => _SetupEmailPageState();
}

class _SetupEmailPageState extends State<SetupEmailPage> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  Walkthrough? guide;
  EmailPreferences? preferences;
  EmailStatus? status;
  late String email = widget.email;
  String token = '', password = '', message = '';
  bool busy = false;
  Worker get api => widget.api!;
  bool get remote => widget.api != null;
  bool get loadsData => const [
        EmailPage.setup,
        EmailPage.preferences,
        EmailPage.admin
      ].contains(widget.page);

  @override
  void initState() {
    super.initState();
    if (remote && loadsData) load();
  }

  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await action();
    } on WorkerError catch (error) {
      message = switch (error.status) {
        404 || 405 || 501 => 'This feature is unavailable on this server.',
        401 || 403 => 'Sign in with an account that has permission to do this.',
        429 => 'Too many requests. Try again later.',
        _ => 'Request failed. Check your details or request a fresh token.',
      };
    } on FormatException {
      message = 'This server does not support this feature yet.';
    } catch (_) {
      message =
          'Could not complete the request. Check your connection and try again.';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> load() => run(() async {
        switch (widget.page) {
          case EmailPage.setup:
            guide = await api.walkthrough();
          case EmailPage.preferences:
            preferences = await api.emailPreferences();
          case EmailPage.admin:
            status = await api.emailStatus();
          default:
            break;
        }
      });

  Widget action(String label, Future<void> Function() callback,
          {bool enabled = true}) =>
      FilledButton(
          onPressed: enabled && !busy ? () => run(callback) : null,
          child: Text(label));

  Widget field(String label, ValueChanged<String> change,
          {bool address = false}) =>
      TextFormField(
          initialValue: address ? widget.email : null,
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          obscureText: !address,
          keyboardType:
              address ? TextInputType.emailAddress : TextInputType.text,
          decoration: InputDecoration(labelText: label),
          onChanged: (value) => setState(() => change(value)));

  List<Widget> account() {
    final verify = widget.page == EmailPage.verify;
    return [
      if (widget.page != EmailPage.reset) ...[
        field('Email', (v) => email = v.trim(), address: true),
        action(verify ? 'Send verification email' : 'Send reset email',
            () async {
          if (verify) {
            await api.requestVerification(email);
          } else {
            await api.forgotPassword(email);
          }
          message =
              'If the account is eligible, check your inbox for instructions.';
        }, enabled: email.contains('@')),
      ],
      if (widget.page == EmailPage.forgot)
        TextButton(
            onPressed: busy ? null : () => EmailPage.reset.open(context, api),
            child: Text(strings.resetWithToken))
      else ...[
        field(verify ? 'Verification token' : 'Reset token',
            (v) => token = v.trim()),
        if (!verify) field('New password', (v) => password = v),
        action(verify ? 'Confirm email' : 'Reset password', () async {
          if (verify) {
            await api.confirmVerification(token);
            message = 'Email verified.';
          } else {
            await api.resetPassword(token, password);
            message =
                'Password reset. Return to sign in with your new password.';
          }
        }, enabled: token.isNotEmpty && (verify || password.isNotEmpty)),
      ]
    ];
  }

  List<Widget> testEmail(bool enabled) => [
        field('Test recipient (defaults to your account)',
            (v) => email = v.trim(),
            address: true),
        action('Send test email', () async {
          await api.sendTestEmail(email);
          message = 'Test email requested. Check the recipient inbox.';
        }, enabled: enabled && (email.isEmpty || email.contains('@'))),
      ];

  List<Widget> setup() {
    final data = guide ?? const Walkthrough();
    return [
      if (guide == null && !busy)
        Text(remote && widget.api?.token != null
            ? 'Setup preview · Live progress unavailable.'
            : 'Setup preview · Sign in and open Settings for live progress.'),
      if (guide != null)
        SwitchListTile(
            title: Text(strings.dismissWalkthrough),
            subtitle: Text(strings.reopenWalkthrough),
            value: data.dismissed,
            onChanged: busy
                ? null
                : (value) => run(() async {
                      await api.saveProgress(value);
                      guide = Walkthrough(
                          steps: data.steps,
                          dismissed: value,
                          ruleExample: data.ruleExample);
                    })),
      if (!data.dismissed) ...[
        if (data.ruleExample case final example?)
          ExpansionTile(title: Text(strings.specExample), children: [
            Text(strings.specExampleRule),
            SelectableText(
                const JsonEncoder.withIndent('  ').convert(example['spec'])),
            SelectableText(example['test'] ?? ''),
          ]),
        for (final step in data.steps)
          ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(switch (step.status) {
                StepStatus.complete => Icons.check_circle_outline,
                StepStatus.pending => Icons.schedule,
                StepStatus.optional => Icons.add_circle_outline,
              }),
              title: Text(step.title),
              subtitle: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    StatusPill(step.status.name, value: step.status.name),
                    Text(step.description),
                  ])),
        if (widget.api?.token != null) ...testEmail(true),
      ],
    ];
  }

  String categoryLabel(String key) {
    final words = key
        .replaceAllMapped(RegExp('[A-Z]'), (m) => ' ${m[0]?.toLowerCase()}')
        .replaceAll('_', ' ')
        .trim();
    return words.isEmpty
        ? 'Notifications'
        : words[0].toUpperCase() + words.substring(1);
  }

  List<Widget> settings() {
    final prefs = preferences;
    if (prefs == null) return [];
    return [
      Text(strings.securityEmailsAlwaysEnabled),
      for (final entry in prefs.categories.entries)
        SwitchListTile(
            title: Text(categoryLabel(entry.key)),
            value: entry.value,
            onChanged: busy || EmailPreferences.locked(entry.key)
                ? null
                : (v) => setState(() {
                      prefs.categories[entry.key] = v;
                      message = '';
                    })),
      action('Save preferences', () async {
        await api.savePreferences(prefs);
        message = 'Email preferences saved.';
      }),
    ];
  }

  List<Widget> admin() {
    final info = status;
    if (info == null) return [];
    return [
      ListTile(
          title: Text(!info.configured
              ? 'Not configured'
              : info.enabled
                  ? 'Sending enabled'
                  : 'Sending disabled'),
          subtitle: Text(info.from ?? 'Sender unavailable')),
      ...testEmail(info.configured && info.enabled),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar:
          AppBar(title: Text(widget.page.localizedTitle(strings)), actions: [
        if (remote && loadsData)
          IconButton(
              onPressed: busy ? null : load,
              tooltip: strings.refresh,
              icon: const Icon(Icons.refresh)),
      ]),
      body: SafeArea(
          child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Center(
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 14,
                          children: [
                            if (remote) Text(api.origin),
                            if (guide == null &&
                                widget.page == EmailPage.setup &&
                                message.isNotEmpty)
                              Text(message),
                            ...switch (widget.page) {
                              EmailPage.setup => setup(),
                              EmailPage.preferences => settings(),
                              EmailPage.admin => admin(),
                              _ => account(),
                            },
                            if (busy) const LinearProgressIndicator(),
                            if (message.isNotEmpty &&
                                (guide != null ||
                                    widget.page != EmailPage.setup))
                              Semantics(liveRegion: true, child: Text(message)),
                          ]))))));
}

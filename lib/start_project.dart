import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'access.dart' show openBrowser;
import 'domain.dart';
import 'github_connect.dart';
import 'l10n/app_localizations.dart';
import 'repo_picker.dart';
import 'server.dart';
import 'start.dart';
import 'theme.dart';

/// Asks what the person wants to make. The server names the project, makes a
/// home for it and starts on the first version. Pops with a [StartedProject].
class StartProjectPage extends StatefulWidget {
  const StartProjectPage(this.worker, this.options,
      {super.key,
      required this.prefs,
      required this.scope,
      this.idea = '',
      this.browse = openBrowser});
  final Worker worker;
  final StartOptions options;
  final SharedPreferences prefs;

  /// The workspace, because an unfinished start belongs to one.
  final String scope, idea;
  final Future<bool> Function(Uri) browse;

  @override
  State<StartProjectPage> createState() => _StartProjectPageState();
}

class _StartProjectPageState extends State<StartProjectPage> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  late final idea = TextEditingController(
      text: widget.idea.isEmpty ? saved['words'] as String? ?? '' : widget.idea);
  late GithubAccount? account = widget.options.account;
  String name = '', org = '', repo = '';
  bool private = true, busy = false, making = false;
  String? problem;

  String get key => 'coding-start:${widget.scope}';
  Json get saved {
    try {
      final data = jsonDecode(widget.prefs.getString(key) ?? '{}');
      return data is Json ? data : {};
    } on FormatException {
      return {};
    }
  }

  @override
  void dispose() {
    idea.dispose();
    super.dispose();
  }

  /// The same ID for the same words, also after the app was closed, so the
  /// server continues where the connection broke.
  String attempt(String words) {
    final last = saved;
    final id = last['words'] == words && last['attempt'] is String
        ? last['attempt'] as String
        : newId();
    unawaited(widget.prefs
        .setString(key, jsonEncode({'attempt': id, 'words': words})));
    return id;
  }

  Future<bool> connect(StartService service) async {
    setState(() => problem = null);
    final connected = await connectGithub(context, widget.worker,
        signup: service.signup, browse: widget.browse);
    if (!mounted || connected == null) return false;
    setState(() => account = connected);
    return true;
  }

  Future<StartedProject> setUp(String id, String words) =>
      widget.worker.startProject(
          attempt: id,
          idea: words,
          name: name,
          org: org,
          repo: repo,
          private: private);

  Future<void> go() async {
    final words = idea.text.trim();
    if (words.isEmpty || busy) return;
    final service = widget.options.services.first;
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      if (account == null && !await connect(service)) return;
      final id = attempt(words);
      StartedProject made;
      try {
        made = await setUp(id, words);
      } on WorkerError catch (error) {
        // GitHub no longer accepts the saved sign-in, so ask for a new one and go on.
        if (!const ['github_sign_in_ended', 'github_not_connected']
                .contains(error.code) ||
            !mounted ||
            !await connect(service)) {
          rethrow;
        }
        made = await setUp(id, words);
      }
      if (!mounted) return;
      setState(() => making = true);
      final job =
          await widget.worker.submitWork(made.project, made.repo, words, id: id);
      await widget.prefs.remove(key);
      if (mounted) Navigator.pop(context, made.withJob(job));
    } catch (error) {
      if (mounted) setState(() => problem = startProblem(strings, error));
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          making = false;
        });
      }
    }
  }

  Widget service(StartService item) {
    final tokens = BlastoTokens.of(context);
    final connected = account;
    return Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                      connected == null
                          ? strings.startAboutGithub
                          : strings.startConnected(connected.label.isEmpty
                              ? item.name
                              : connected.label),
                      style: TextStyle(color: tokens.muted)),
                  const SizedBox(height: 6),
                  OutlinedButton(
                      onPressed: busy ? null : () => connect(item),
                      child: Text(connected == null
                          ? strings.startConnect(item.name)
                          : strings.startOtherAccount)),
                  if (connected != null)
                    Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(strings.startOneAccount,
                            style:
                                TextStyle(fontSize: 13, color: tokens.muted)))
                ])));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final titles = Theme.of(context).textTheme;
    // The work opens when the server has it, so nobody leaves in that moment.
    return PopScope(
        canPop: !making,
        child: Scaffold(
        appBar: AppBar(title: Text(strings.newProject)),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: ListView(padding: const EdgeInsets.all(20), children: [
                      Text(strings.startQuestion, style: titles.titleLarge),
                      const SizedBox(height: 10),
                      TextField(
                          controller: idea,
                          enabled: !busy,
                          minLines: 3,
                          maxLines: 8,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: InputDecoration(
                              hintText: strings.startExample,
                              hintMaxLines: 4)),
                      const SizedBox(height: 6),
                      Text(strings.startHint,
                          style: TextStyle(color: tokens.muted)),
                      const SizedBox(height: 18),
                      Text(strings.startWhere, style: titles.titleMedium),
                      const SizedBox(height: 8),
                      for (final item in widget.options.services) service(item),
                      ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text(strings.startOptions),
                          children: [
                            TextFormField(
                                initialValue: name,
                                enabled: !busy,
                                maxLength: 80,
                                decoration: InputDecoration(
                                    labelText: strings.startName,
                                    hintText: strings.startNameHint),
                                onChanged: (value) => name = value),
                            TextFormField(
                                initialValue: org,
                                enabled: !busy,
                                autocorrect: false,
                                decoration: InputDecoration(
                                    labelText: strings.startOrg),
                                onChanged: (value) => org = value),
                            SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(strings.repoPrivate),
                                subtitle: Text(strings.startPrivate),
                                value: private,
                                onChanged: busy
                                    ? null
                                    : (value) =>
                                        setState(() => private = value)),
                            RepoPicker(
                                key: ValueKey(account?.id),
                                worker: widget.worker,
                                connects: false,
                                initialValue: repo,
                                labelText: strings.startExisting,
                                onChanged: (value) => repo = value),
                            const SizedBox(height: 8)
                          ]),
                      const SizedBox(height: 12),
                      if (problem != null)
                        Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Semantics(
                                liveRegion: true,
                                child: Text(problem!,
                                    style: TextStyle(
                                        color: tokens
                                            .status(StatusTone.danger)
                                            .text)))),
                      if (busy)
                        Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Semantics(
                                liveRegion: true,
                                child: Text(making
                                    ? strings.startFirstVersion
                                    : strings.startSettingUp))),
                      FilledButton(
                          onPressed: busy ? null : go,
                          child: Text(strings.start))
                    ]))))));
  }
}

/// What stopped a start, in words that say what to do.
String startProblem(AppLocalizations strings, Object error) => switch (error) {
      WorkerError(code: 'name_taken') => strings.startNameTaken,
      WorkerError(code: 'github_org_blocked') => strings.startOrgBlocked,
      WorkerError(code: 'github_sign_in_ended' || 'github_not_connected') =>
        strings.startSignInEnded,
      WorkerError(code: 'safety_blocked') => strings.startBlocked,
      WorkerError(status: 401 || 403) => strings.githubForbidden,
      WorkerError(status: 400 || 422) => strings.startInvalid,
      _ => strings.startLost
    };

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'access.dart' show openBrowser;
import 'l10n/app_localizations.dart';
import 'server.dart';
import 'start.dart';
import 'theme.dart';

/// Connects GitHub with a short code that the person types on GitHub's own
/// page. Answers with the account, or with nothing when the person stops.
Future<GithubAccount?> connectGithub(BuildContext context, Worker worker,
        {String signup = 'https://github.com/signup',
        Future<bool> Function(Uri) browse = openBrowser}) =>
    showModalBottomSheet<GithubAccount>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 480),
        builder: (_) => GithubConnect(worker, signup: signup, browse: browse));

class GithubConnect extends StatefulWidget {
  const GithubConnect(this.worker,
      {super.key, required this.signup, required this.browse});
  final Worker worker;
  final String signup;
  final Future<bool> Function(Uri) browse;

  @override
  State<GithubConnect> createState() => _GithubConnectState();
}

class _GithubConnectState extends State<GithubConnect> {
  AppLocalizations get strings => AppLocalizations.of(context)!;
  GithubCode? code;
  DateTime? ends;
  Timer? timer;

  /// What went wrong, or nothing while all is well.
  String? problem;

  /// The code no longer works, so only a new one helps.
  bool ended = false;

  @override
  void initState() {
    super.initState();
    unawaited(begin());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> begin() async {
    setState(() {
      code = null;
      problem = null;
      ended = false;
    });
    try {
      final next = await widget.worker.githubCode();
      if (!mounted) return;
      setState(() {
        code = next;
        ends = DateTime.now().add(next.lifetime);
      });
      wait(next);
    } catch (error) {
      if (mounted) stop(githubProblem(strings, error));
    }
  }

  void stop(String reason) {
    timer?.cancel();
    setState(() {
      ended = true;
      problem = reason;
    });
  }

  void wait(GithubCode current) {
    timer?.cancel();
    timer = Timer(current.interval, () => unawaited(check(current)));
  }

  /// A lost connection changes nothing on GitHub, so the app keeps asking until the code ends.
  Future<void> check(GithubCode current) async {
    var status = 'lost';
    GithubAccount? account;
    try {
      (:status, :account) = await widget.worker.githubConnected();
    } on WorkerError catch (error) {
      if (!mounted) return;
      if (error.status < 500 && error.status != 429) {
        return stop(githubProblem(strings, error));
      }
    } catch (_) {
      // The next look tells.
    }
    if (!mounted) return;
    if (status == 'connected') {
      if (widget.browse == openBrowser) {
        unawaited(closeInAppWebView().catchError((Object _) {}));
      }
      return Navigator.pop(context, account);
    }
    if (status == 'declined') return stop(strings.githubDeclined);
    if (status == 'expired' || DateTime.now().isAfter(ends!)) {
      return stop(strings.githubExpired);
    }
    setState(() => problem = status == 'lost' ? strings.githubLost : null);
    wait(current);
  }

  Future<void> open(GithubCode current) async {
    await Clipboard.setData(ClipboardData(text: current.code));
    try {
      if (await widget.browse(current.page)) return;
    } catch (_) {
      // Shown below.
    }
    if (mounted) setState(() => problem = strings.githubOpenFailed);
  }

  Widget step(int number, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 24, child: Text('$number.')),
        Expanded(child: Text(text))
      ]));

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final muted = TextStyle(fontSize: 14, color: tokens.muted);
    final current = code;
    return SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(strings.githubTitle,
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(strings.githubAbout),
              Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                      onPressed: () {
                        final page = githubPage(widget.signup);
                        if (page != null) {
                          unawaited(widget.browse(page));
                        }
                      },
                      child: Text(strings.githubSignup))),
              if (current != null && !ended) ...[
                step(1, strings.githubStepCopy),
                Center(
                    child: Semantics(
                        label: strings.githubCode,
                        child: SelectableText(current.code,
                            style: const TextStyle(
                                fontSize: 28,
                                letterSpacing: 2,
                                fontWeight: FontWeight.w600)))),
                const SizedBox(height: 6),
                step(2, strings.githubStepOpen),
                step(3, strings.githubStepWait),
                const SizedBox(height: 6),
                FilledButton(
                    onPressed: () => open(current),
                    child: Text(strings.githubOpen)),
              ],
              const SizedBox(height: 10),
              Semantics(
                  liveRegion: true,
                  child: Text(
                      problem ??
                          (current == null
                              ? strings.githubStarting
                              : strings.githubWaiting),
                      style: problem == null
                          ? muted
                          : TextStyle(
                              color: tokens.status(StatusTone.danger).text))),
              const SizedBox(height: 10),
              Text(strings.githubAccess, style: muted),
              const SizedBox(height: 10),
              if (ended)
                FilledButton(
                    onPressed: begin, child: Text(strings.githubAgain)),
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(strings.cancel)),
            ]));
  }
}

/// Why GitHub could not be connected, in words that say what to do.
String githubProblem(AppLocalizations strings, Object error) =>
    switch (error) {
      WorkerError(code: 'device_unavailable') || WorkerError(status: 404) =>
        strings.githubUnavailable,
      WorkerError(code: 'device_busy') => strings.githubBusy,
      WorkerError(status: 401 || 403) => strings.githubForbidden,
      _ => strings.githubLost
    };

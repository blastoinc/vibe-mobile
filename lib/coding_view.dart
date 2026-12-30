import 'package:flutter/material.dart';

import 'attachments.dart';
import 'chat.dart';
import 'coding.dart';
import 'l10n/app_localizations.dart';
import 'theme.dart';

/// The conversation of a session, newest first like the transcript.
List<ChatMessage> sessionMessages(
    AppLocalizations strings, CodingSession session, String caption) {
  List<ChatMessage> turn(CodingTurn turn) => [
        for (final message in turn.messages)
          ChatMessage(message.text, mine: true, files: message.files),
        if (turn.reply.isNotEmpty) ChatMessage(turn.reply)
      ];
  final messages = [
    for (final past in session.history) ...[
      ...turn(past),
      if (past.error.isNotEmpty)
        ChatMessage(failureText(strings, past.error),
            tone: StatusTone.danger),
      if (past.status == 'interrupted' || past.status == 'stopped')
        ChatMessage(
            past.status == 'stopped' ? strings.jobStopped : strings.interrupted,
            tone: StatusTone.neutral)
    ],
    ...turn(session.turn)
  ].reversed.toList();
  if (messages.isNotEmpty && caption.isNotEmpty) {
    messages[0] = messages.first.captioned(caption);
  }
  return messages;
}

final _github = RegExp(
    r'^(?:Could not get|No se pudo obtener) ([\w.-]+/[\w.-]+) (?:from|de) GitHub\b');
final _signIn = RegExp(
    r"^(?:The AI provider (?:session expired|isn't signed in)|La sesión del proveedor de IA caducó|El proveedor de IA no tiene la sesión iniciada)");

final _timeLimit = RegExp(r'^timed out after (\d+(?:\.\d+)?)s$');

/// What people can do about a failed turn. Blasto Core tells the reason in
/// the language of the account, which may differ from the app.
String failureText(AppLocalizations strings, String error) {
  final repo = _github.firstMatch(error)?[1];
  if (repo != null) return strings.jobFailedGithub(repo);
  final seconds = _timeLimit.firstMatch(error)?[1];
  if (seconds != null) {
    final minutes = (double.parse(seconds) / 60).round();
    return strings.jobFailedTime(minutes < 1 ? 1 : minutes);
  }
  return _signIn.hasMatch(error) ? strings.jobFailedSignIn : strings.jobFailed;
}

/// Null for a status that this version does not know.
String? statusLabel(AppLocalizations strings, String status) =>
    switch (status) {
      'running' => strings.working,
      'waiting' => strings.jobWaiting,
      'needs_human' => strings.jobNeedsHuman,
      'review' || 'completed' => strings.jobReview,
      'blocked' => strings.jobBlocked,
      'paused' => strings.jobPaused,
      'stopped' => strings.jobStopped,
      'validated' => strings.jobValidated,
      'pr' => strings.jobPull,
      'merged' => strings.jobMerged,
      'closed' => strings.jobClosed,
      'pushed' => strings.jobPushed,
      _ => null
    };

String actionLabel(AppLocalizations strings, SessionAction action) =>
    switch (action) {
      SessionAction.pause => strings.pauseTask,
      SessionAction.resume => strings.resumeTask,
      SessionAction.stop => strings.stopTask
    };

String pullLabel(AppLocalizations strings, String status) => switch (status) {
      'open' => strings.pullOpen,
      'conflict' => strings.pullConflict,
      'merged' => strings.jobMerged,
      'closed' => strings.jobClosed,
      'archived' => strings.pullArchived,
      _ => strings.pullUnknown
    };

/// A pull request with its status. A tap opens it on GitHub, outside the app.
class PullRow extends StatelessWidget {
  const PullRow(this.pull, {super.key, required this.onOpen});
  final SessionPull pull;
  final ValueChanged<Uri> onOpen;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    return InkWell(
        onTap: () => onOpen(pull.url),
        child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: minTouchTarget),
            child: Row(children: [
              StatusPill(pullLabel(strings, pull.status),
                  tone: switch (pull.status) {
                    'open' => StatusTone.success,
                    'conflict' => StatusTone.warning,
                    'merged' => StatusTone.info,
                    'closed' => StatusTone.danger,
                    _ => StatusTone.neutral
                  }),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      pull.title.isEmpty
                          ? '${pull.repo} #${pull.number}'
                          : pull.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis)),
            ])));
  }
}

/// What happens in a session now, under its messages. Callbacks are null while
/// a request runs.
class SessionFooter extends StatelessWidget {
  const SessionFooter(this.session,
      {super.key,
      required this.onAnswer,
      required this.onPull,
      required this.onRemove,
      required this.onSteer,
      required this.onResume,
      required this.onApprove,
      required this.onMerge,
      required this.onFile,
      this.approving = false});
  final CodingSession session;

  /// The approval is on its way to the server.
  final bool approving;
  final VoidCallback? onAnswer, onResume, onApprove, onMerge;
  final ValueChanged<Uri> onPull;
  final ValueChanged<QueuedMessage>? onRemove, onSteer;
  final ValueChanged<SentFile>? onFile;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final danger = TextStyle(
        color: BlastoTokens.of(context).status(StatusTone.danger).text);
    final running = session.status == 'running';
    final status = running
        ? null
        : session.steering
            ? strings.steering
            : session.approved || approving
                ? strings.approved
                : statusLabel(strings, session.status);
    final pull = session.pull;
    final resumable =
        SessionAction.of(session.status).contains(SessionAction.resume);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (session.status == 'blocked' || session.turn.error.isNotEmpty)
        Text(failureText(strings, session.turn.error), style: danger),
      if (session.pullFailed) Text(strings.pullFailed, style: danger),
      if (running) StatusLine(strings.working),
      for (final pull in session.pulls) PullRow(pull, onOpen: onPull),
      if (status != null ||
          pull != null ||
          session.options.isNotEmpty ||
          session.version != null)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (status != null)
                    Semantics(
                        liveRegion: true,
                        child: StatusPill(status, value: session.status)),
                  if (session.options.isNotEmpty)
                    OutlinedButton(
                        onPressed: onAnswer, child: Text(strings.chooseOption)),
                  if (resumable && !session.job.archived)
                    OutlinedButton(
                        onPressed: onResume, child: Text(strings.resumeTask)),
                  if (pull != null)
                    OutlinedButton(
                        onPressed: () => onPull(pull.url),
                        child: Text(strings.openPull)),
                  if (session.mergeHead.isNotEmpty)
                    OutlinedButton(
                        onPressed: onMerge, child: Text(strings.merge)),
                  if (session.version != null && !approving)
                    FilledButton(
                        onPressed: onApprove, child: Text(strings.approve)),
                ])),
      for (final (index, item) in session.queue.indexed)
        _Queued(item,
            label: item.failed
                ? strings.messageNotSent
                : index == 0
                    ? strings.messageNext
                    : strings.messageQueued,
            steer: running ? strings.steer : strings.sendNow,
            onSteer: session.job.archived ? null : onSteer,
            onRemove: session.job.archived ? null : onRemove,
            onFile: onFile),
    ]);
  }
}

class _Queued extends StatelessWidget {
  const _Queued(this.item,
      {required this.label,
      required this.steer,
      required this.onSteer,
      required this.onRemove,
      required this.onFile});
  final QueuedMessage item;
  final String label, steer;
  final ValueChanged<QueuedMessage>? onSteer, onRemove;
  final ValueChanged<SentFile>? onFile;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final send = onSteer, remove = onRemove;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(item.text, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(label),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton(
                onPressed: send == null ? null : () => send(item),
                child: Text(steer)),
            IconButton(
                tooltip: strings.remove,
                onPressed: remove == null ? null : () => remove(item),
                icon: const Icon(Icons.close, size: 20))
          ])),
      if (item.files.isNotEmpty) FileLinks(item.files, onFile: onFile),
    ]);
  }
}

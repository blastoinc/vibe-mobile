import 'package:flutter/material.dart';

import 'chat.dart';
import 'coding.dart';
import 'l10n/app_localizations.dart';
import 'theme.dart';

/// The conversation of a session, newest first like the transcript.
List<ChatMessage> sessionMessages(CodingSession session, String caption) {
  final messages = [
    for (final turn in [...session.history, session.turn]) ...[
      for (final text in turn.messages)
        ChatMessage(text, const [], mine: true),
      if (turn.reply.isNotEmpty) ChatMessage(turn.reply, const [])
    ]
  ].reversed.toList();
  if (messages.isNotEmpty && caption.isNotEmpty) {
    final last = messages.first;
    messages[0] = ChatMessage(last.text, const [],
        mine: last.mine, caption: caption);
  }
  return messages;
}

String? _status(AppLocalizations strings, String status) => switch (status) {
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

/// What happens in a session now, under its messages.
class SessionFooter extends StatelessWidget {
  const SessionFooter(this.session,
      {super.key,
      required this.onAnswer,
      required this.onPull,
      required this.onRemove});
  final CodingSession session;

  /// Null while a request runs.
  final VoidCallback? onAnswer;
  final ValueChanged<Uri> onPull;
  final ValueChanged<QueuedMessage>? onRemove;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final status = _status(strings, session.status);
    final pull = session.pull, remove = onRemove;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (session.status == 'blocked') Text(strings.jobFailed),
      if (session.status == 'running') StatusLine(strings.working),
      if (status != null || pull != null || session.options.isNotEmpty)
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
                  if (pull != null)
                    OutlinedButton(
                        onPressed: () => onPull(pull),
                        child: Text(strings.openPull)),
                ])),
      for (final item in session.queue)
        ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(item.text, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(item.failed
                ? strings.messageNotSent
                : strings.messageQueued),
            trailing: IconButton(
                tooltip: strings.remove,
                onPressed: remove == null ? null : () => remove(item),
                icon: const Icon(Icons.close, size: 20))),
    ]);
  }
}

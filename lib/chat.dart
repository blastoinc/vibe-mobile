import 'package:flutter/material.dart';

import 'attachments.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'markdown.dart';
import 'theme.dart';

const _column = 760.0;

class ChatMessage {
  const ChatMessage(this.text, this.selections,
      {this.mine = false, this.caption, this.files = const [], this.tone});
  final String text;
  final List<SentFile> files;

  /// Set for a note about the session, which nobody wrote.
  final StatusTone? tone;

  /// The model that the server resolved, instead of [selections].
  final String? caption;
  final List<Selection> selections;
  final bool mine;

  ChatMessage captioned(String caption) => ChatMessage(text, selections,
      mine: mine, caption: caption, files: files, tone: tone);
}

/// Keeps the conversation and the composer in one readable column.
class ChatColumn extends StatelessWidget {
  const ChatColumn({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
      heightFactor: 1,
      child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _column), child: child));
}

class MessageView extends StatelessWidget {
  const MessageView(this.message, {super.key, this.caption, this.onFile});
  final ChatMessage message;

  /// Null while a file cannot be downloaded.
  final ValueChanged<SentFile>? onFile;

  /// Resolved model details, shown once per exchange.
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final mine = message.mine;
    final body = mine
        ? LayoutBuilder(
            builder: (_, size) => ConstrainedBox(
                constraints: BoxConstraints(maxWidth: size.maxWidth * .86),
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: tokens.bubble,
                        borderRadius: const BorderRadius.only(
                            topLeft: Radius.circular(20),
                            topRight: Radius.circular(20),
                            bottomLeft: Radius.circular(20),
                            bottomRight: Radius.circular(6))),
                    child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 11),
                        child: SelectableText(message.text,
                            style:
                                const TextStyle(fontSize: 16, height: 1.45))))))
        : message.tone == null
            ? _Reply(message.text)
            : Text(message.text,
                style: TextStyle(
                    fontSize: 15,
                    height: 1.45,
                    color: tokens.status(message.tone!).text));
    return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Column(
            crossAxisAlignment:
                mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              body,
              if (message.files.isNotEmpty)
                FileLinks(message.files, onFile: onFile),
              if (caption != null)
                Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(caption!,
                        style: TextStyle(fontSize: 12, color: tokens.muted))),
            ]));
  }
}

/// An answer while it is written. The text waits while a person reads further
/// up, so that the lines they read stay in place. Screen readers read it on
/// request only.
class WritingView extends StatefulWidget {
  const WritingView(this.text, {super.key});
  final String text;

  @override
  State<WritingView> createState() => _WritingViewState();
}

class _WritingViewState extends State<WritingView> {
  late String text = widget.text;
  ScrollPosition? place;

  bool get atEnd => (place?.pixels ?? 0) < 40;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    if (next == place) return;
    place?.removeListener(catchUp);
    place = next?..addListener(catchUp);
  }

  @override
  void didUpdateWidget(WritingView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (atEnd) text = widget.text;
  }

  /// Shows what came in the meantime once the person is back at the end.
  void catchUp() {
    if (atEnd && text != widget.text) setState(() => text = widget.text);
  }

  @override
  void dispose() {
    place?.removeListener(catchUp);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      MessageView(ChatMessage(text, const []));
}

/// The files of a message.
class FileLinks extends StatelessWidget {
  const FileLinks(this.files, {super.key, this.onFile});
  final List<SentFile> files;
  final ValueChanged<SentFile>? onFile;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final download = onFile;
    return Wrap(spacing: 4, children: [
      for (final file in files)
        Tooltip(
            message: strings.downloadFile(file.name),
            child: TextButton.icon(
                onPressed: download == null ? null : () => download(file),
                icon: const Icon(Icons.attach_file, size: 16),
                label: Text(file.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis)))
    ]);
  }
}

/// Stands in for messages that are on their way.
class ChatOutline extends StatelessWidget {
  const ChatOutline({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    Widget bar(double width, {bool mine = false}) => Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: FractionallySizedBox(
            widthFactor: width,
            child: Container(
                height: mine ? 44 : 14,
                margin: EdgeInsets.symmetric(vertical: mine ? 14 : 6),
                decoration: BoxDecoration(
                    color: mine ? tokens.bubble : tokens.line,
                    borderRadius: BorderRadius.circular(mine ? 20 : 7)))));
    return Semantics(
        container: true,
        label: AppLocalizations.of(context)!.loadingSession,
        child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            child: ChatColumn(
                child: Column(children: [
              bar(.6, mine: true),
              for (final width in [.95, .9, .7]) bar(width),
              bar(.4, mine: true),
              for (final width in [.9, .5]) bar(width)
            ]))));
  }
}

/// Assistant replies render GitHub-Flavored Markdown. User messages stay plain.
class _Reply extends StatefulWidget {
  const _Reply(this.text);
  final String text;

  @override
  State<_Reply> createState() => _ReplyState();
}

class _ReplyState extends State<_Reply> {
  /// Stays the same widget until the text or the theme changes, so that an
  /// answer is not read again each time the session changes.
  Widget? view;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    view = null;
  }

  @override
  void didUpdateWidget(_Reply oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) view = null;
  }

  @override
  Widget build(BuildContext context) => view ??= markdown(context);

  Widget markdown(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final prose = TextStyle(
        fontFamily: tokens.dark ? null : 'Georgia',
        fontFamilyFallback: tokens.dark ? null : const ['serif'],
        fontSize: tokens.dark ? 15.5 : 17,
        height: 1.6,
        color: tokens.ink);
    return MarkdownView(widget.text, style: prose);
  }
}

class StatusLine extends StatelessWidget {
  const StatusLine(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    return Semantics(
        liveRegion: true,
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(children: [
              SizedBox.square(
                  dimension: 13,
                  child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: tokens.accent,
                      backgroundColor: tokens.lineStrong)),
              const SizedBox(width: 10),
              Flexible(
                  child: Text(label,
                      style: TextStyle(fontSize: 15, color: tokens.muted))),
            ])));
  }
}

/// A quiet composer control. With a [suffix] the text shrinks instead of
/// being cut, so a model always shows its speed. An [outlined] one has a
/// border and an arrow, so that it reads as a button.
class ComposerPill extends StatelessWidget {
  const ComposerPill(this.name, this.label,
      {super.key,
      this.icon,
      this.suffix,
      this.outlined = false,
      this.onTap});
  final bool outlined;
  final String name, label;
  final IconData? icon;
  final String? suffix;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final style = tokens.dark
        ? const TextStyle(
            fontFamily: fontCode,
            fontFamilyFallback: markdownMonoFallback,
            fontSize: 12.5)
        : Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14);
    final content = Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[Icon(icon, size: 16), const SizedBox(width: 6)],
      if (suffix == null)
        Flexible(
            child: Text(label,
                maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis))
      else ...[
        Text(label, maxLines: 1),
        Text(' · $suffix', maxLines: 1)
      ],
      if (outlined) const Icon(Icons.expand_more, size: 16)
    ]);
    return Tooltip(
        message: name,
        child: TextButton(
            style: TextButton.styleFrom(
                foregroundColor: tokens.dark ? tokens.muted : tokens.soft,
                disabledForegroundColor: tokens.muted,
                textStyle: style.copyWith(fontWeight: FontWeight.w400),
                minimumSize: const Size(minTouchTarget, minTouchTarget),
                side: outlined ? BorderSide(color: tokens.lineStrong) : null,
                padding: const EdgeInsets.symmetric(horizontal: 8)),
            onPressed: onTap,
            child: suffix == null
                ? content
                : FittedBox(fit: BoxFit.scaleDown, child: content)));
  }
}

/// Warm Light keeps the controls inside the card. Focused Dark keeps the card
/// to one row and puts the repository and model under it.
class ComposerFrame extends StatelessWidget {
  const ComposerFrame(
      {super.key,
      required this.field,
      required this.leading,
      required this.pills,
      required this.models,
      required this.actions});
  final Widget field;
  final List<Widget> leading, pills, models, actions;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    Widget row(double width, [List<Widget> end = const []]) => Row(children: [
          if (pills.isNotEmpty)
            Expanded(
                child: Row(children: [
              for (final pill in pills) Flexible(child: pill)
            ])),
          ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: pills.isEmpty ? width : width * .62),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: models)),
          if (pills.isEmpty) const Spacer(),
          ...end
        ]);
    final card = BoxDecoration(
        color: tokens.surface,
        border: Border.all(color: tokens.lineStrong),
        borderRadius: BorderRadius.circular(tokens.dark ? 14 : 22),
        boxShadow: tokens.dark
            ? null
            : const [
                BoxShadow(
                    color: Color(0x123C321E),
                    blurRadius: 28,
                    offset: Offset(0, 8))
              ]);
    return LayoutBuilder(
        builder: (_, size) => tokens.dark
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    decoration: card,
                    padding: const EdgeInsets.all(5),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          ...leading,
                          Expanded(
                              child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 10),
                                  child: field)),
                          ...actions
                        ])),
                row(size.maxWidth),
              ])
            : Container(
                decoration: card,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Padding(
                      padding: const EdgeInsets.fromLTRB(18, 15, 18, 6),
                      child: field),
                  Padding(
                      padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
                      child: Row(children: [
                        ...leading,
                        Expanded(
                            child: row(
                                size.maxWidth -
                                    14 -
                                    48 * (leading.length + actions.length),
                                actions))
                      ])),
                ])));
  }
}

/// The accent button at the end of the composer.
class RoundAction extends StatelessWidget {
  const RoundAction(this.tooltip, this.icon, this.onPressed, {super.key});
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    return IconButton(
        tooltip: tooltip,
        icon: Icon(icon, size: 20),
        style: IconButton.styleFrom(
            backgroundColor: tokens.accent,
            foregroundColor: tokens.onAccent,
            disabledBackgroundColor: tokens.hover,
            disabledForegroundColor: tokens.muted,
            shape: tokens.dark
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(inputRadius))
                : const CircleBorder()),
        onPressed: onPressed);
  }
}

/// Chat, Code or Voice, then the model. Every row names the resolved model,
/// family and speed.
class ModelSheet extends StatelessWidget {
  const ModelSheet(
      {super.key,
      required this.models,
      required this.selected,
      required this.automatic,
      required this.describe,
      required this.onModel,
      this.flow,
      this.flows = FlowMode.values,
      this.onFlow,
      this.fixed});
  final List<FlowMode> flows;

  /// The model of a session that has started. It cannot change any more.
  final String? fixed;
  final List<Model> models;
  final Model? selected;
  final String automatic;
  final String Function(Model) describe;
  final ValueChanged<Model?> onModel;
  final FlowMode? flow;
  final ValueChanged<FlowMode>? onFlow;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 16),
        children: [
          if (flow != null)
            Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                child: SegmentedButton<FlowMode>(
                    showSelectedIcon: false,
                    expandedInsets: EdgeInsets.zero,
                    segments: [
                      for (final item in flows)
                        ButtonSegment(
                            value: item,
                            label: Text(switch (item) {
                              FlowMode.chat => strings.chat,
                              FlowMode.code => strings.code,
                              FlowMode.voice => strings.voice
                            })),
                    ],
                    selected: {flow!},
                    onSelectionChanged: (value) => onFlow!(value.single))),
          if (fixed != null)
            ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                title: Text(fixed!),
                subtitle: Text(strings.sessionModel))
          else
            for (final model in <Model?>[null, ...models])
              ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  minVerticalPadding: 6,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(inputRadius)),
                  title: Text(model?.id ?? strings.automatic),
                  subtitle: Text(model == null ? automatic : describe(model)),
                  trailing: model == selected
                      ? const Icon(Icons.check, size: 20)
                      : null,
                  selected: model == selected,
                  onTap: () => onModel(model)),
        ]);
  }
}

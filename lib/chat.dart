import 'package:flutter/material.dart';

import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'theme.dart';

const _mono = 'Menlo';
const _monoFallback = ['monospace'];
const _column = 760.0;

class ChatMessage {
  const ChatMessage(this.text, this.selections, {this.mine = false});
  final String text;
  final List<Selection> selections;
  final bool mine;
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
  const MessageView(this.message, {super.key, this.caption});
  final ChatMessage message;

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
        : _Reply(message.text);
    return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Column(
            crossAxisAlignment:
                mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              body,
              if (caption != null)
                Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(caption!,
                        style: TextStyle(fontSize: 12, color: tokens.muted))),
            ]));
  }
}

/// Plain prose, with fenced code in its own scrollable block.
class _Reply extends StatelessWidget {
  const _Reply(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final prose = TextStyle(
        fontFamily: tokens.dark ? null : 'Georgia',
        fontFamilyFallback: tokens.dark ? null : const ['serif'],
        fontSize: tokens.dark ? 16 : 17.5,
        height: 1.55);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final (i, part) in text.split('```').indexed)
        if (part.trim().isNotEmpty)
          i.isOdd
              ? Container(
                  width: double.infinity,
                  margin: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                      color: tokens.surface,
                      border: Border.all(color: tokens.line),
                      borderRadius: BorderRadius.circular(inputRadius)),
                  child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.all(12),
                      child: SelectableText(
                          part.replaceFirst(RegExp(r'^\S*\n'), '').trimRight(),
                          style: const TextStyle(
                              fontFamily: _mono,
                              fontFamilyFallback: _monoFallback,
                              fontSize: 12.5,
                              height: 1.65))))
              : SelectableText(part.trim(), style: prose),
    ]);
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
/// being cut, so a model always shows its speed.
class ComposerPill extends StatelessWidget {
  const ComposerPill(this.name, this.label,
      {super.key, this.icon, this.suffix, this.onTap});
  final String name, label;
  final IconData? icon;
  final String? suffix;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final style = tokens.dark
        ? const TextStyle(
            fontFamily: _mono,
            fontFamilyFallback: _monoFallback,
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
      ]
    ]);
    return Tooltip(
        message: name,
        child: TextButton(
            style: TextButton.styleFrom(
                foregroundColor: tokens.dark ? tokens.muted : tokens.soft,
                disabledForegroundColor: tokens.muted,
                textStyle: style.copyWith(fontWeight: FontWeight.w400),
                minimumSize: const Size(minTouchTarget, minTouchTarget),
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
      this.onFlow});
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
                      ButtonSegment(
                          value: FlowMode.chat, label: Text(strings.chat)),
                      ButtonSegment(
                          value: FlowMode.code, label: Text(strings.code)),
                      ButtonSegment(
                          value: FlowMode.voice, label: Text(strings.voice)),
                    ],
                    selected: {flow!},
                    onSelectionChanged: (value) => onFlow!(value.single))),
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

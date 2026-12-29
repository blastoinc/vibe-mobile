import 'package:flutter/material.dart';

import 'app_switcher.dart';
import 'coding.dart';
import 'coding_view.dart';
import 'l10n/app_localizations.dart';
import 'switcher_view.dart';
import 'theme.dart';

typedef SessionItem = ({
  String id,
  String title,
  bool unread,
  bool removable,
  bool archived,
  String status,
  List<String> pulls
});

/// The drawer on phones and the left rail on wide screens.
class SessionList extends StatelessWidget {
  const SessionList(
      {super.key,
      required this.switcher,
      required this.items,
      required this.active,
      required this.demo,
      required this.settings,
      required this.archived,
      required this.locked,
      required this.onNew,
      required this.onSelect,
      required this.onDelete,
      required this.onArchive,
      required this.onRestore,
      required this.onArchived,
      required this.onAction,
      required this.onSettings});
  final AppSwitcher switcher;
  final List<SessionItem> items;
  final String? active;
  final bool demo, settings, archived;

  /// The account is not confirmed yet, so the list can only be read.
  final bool locked;
  final VoidCallback onNew, onSettings, onArchived;
  final ValueChanged<String> onSelect, onDelete, onArchive, onRestore;
  final void Function(String id, SessionAction action) onAction;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final tokens = BlastoTokens.of(context);
    Widget row(String title,
            {IconData? icon,
            Color? color,
            Widget? trailing,
            String? status,
            bool selected = false,
            VoidCallback? onLongPress,
            required VoidCallback? onTap}) =>
        ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 10),
            horizontalTitleGap: 10,
            minLeadingWidth: 20,
            minTileHeight: minTouchTarget,
            minVerticalPadding: 4,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(inputRadius)),
            leading: icon == null ? null : Icon(icon, size: 20, color: color),
            title: Text(title,
                semanticsLabel: status == null ? null : '$title, $status',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 15,
                    color: selected || color != null ? tokens.ink : tokens.soft,
                    fontWeight: selected || color != null
                        ? FontWeight.w500
                        : FontWeight.w400)),
            trailing: trailing,
            selected: selected,
            enabled: onTap != null,
            onLongPress: onLongPress,
            onTap: onTap);
    Future<void> menu(SessionItem item) async {
      final action = await showModalBottomSheet<Object>(
          context: context,
          useSafeArea: true,
          builder: (sheet) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final action in SessionAction.of(item.status))
                  ListTile(
                      minTileHeight: minTouchTarget,
                      title: Text(actionLabel(strings, action)),
                      onTap: () => Navigator.pop(sheet, action)),
                ListTile(
                    minTileHeight: minTouchTarget,
                    title: Text(item.archived ? strings.restore : strings.archive),
                    onTap: () => Navigator.pop(
                        sheet, item.archived ? 'restore' : 'archive')),
                ListTile(
                    minTileHeight: minTouchTarget,
                    title: Text(strings.delete,
                        style: TextStyle(
                            color: tokens.status(StatusTone.danger).text)),
                    onTap: () => Navigator.pop(sheet, 'delete')),
              ])));
      if (action is SessionAction) onAction(item.id, action);
      if (action == 'archive') onArchive(item.id);
      if (action == 'restore') onRestore(item.id);
      if (action == 'delete') onDelete(item.id);
    }

    final visible = [
      for (final item in items)
        if (item.archived == archived) item
    ];
    return SafeArea(
        right: false,
        child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Align(
                          alignment: Alignment.centerLeft,
                          child: SwitcherMark(switcher))),
                  row(strings.newSession,
                      icon: Icons.add, color: tokens.accent, onTap: onNew),
                  row(strings.archived,
                      icon: Icons.archive_outlined,
                      selected: archived,
                      onTap: onArchived),
                  const SizedBox(height: 8),
                  Expanded(
                      child: ListView(padding: EdgeInsets.zero, children: [
                    if (visible.isEmpty && archived)
                      Padding(
                          padding: const EdgeInsets.fromLTRB(10, 12, 10, 0),
                          child: Text(strings.noArchivedSessions,
                              style: TextStyle(
                                  fontSize: 14, color: tokens.muted))),
                    for (final item in visible)
                      Dismissible(
                          key: ValueKey('session:${item.id}'),
                          direction: item.removable && !locked
                              ? DismissDirection.endToStart
                              : DismissDirection.none,
                          confirmDismiss: (_) async {
                            if (item.archived) {
                              onRestore(item.id);
                            } else {
                              onArchive(item.id);
                            }
                            return false;
                          },
                          background: Align(
                              alignment: Alignment.centerRight,
                              child: Padding(
                                  padding: const EdgeInsets.only(right: 16),
                                  child: Text(
                                      item.archived
                                          ? strings.restore
                                          : strings.archive,
                                      style: TextStyle(
                                          color: tokens.accent,
                                          fontWeight: FontWeight.w500)))),
                          child: row(item.title,
                              selected: item.id == active,
                              status: statusLabel(strings, item.status),
                              trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    StatusDot(item.status, pulls: item.pulls),
                                    if (item.unread)
                                      Semantics(
                                          label: strings.unread,
                                          child: Container(
                                              key: ValueKey(
                                                  'unread:${item.id}'),
                                              width: 7,
                                              height: 7,
                                              decoration: BoxDecoration(
                                                  color: tokens.accent,
                                                  shape: BoxShape.circle))),
                                    if (item.removable)
                                      IconButton(
                                          tooltip: strings.sessionActions,
                                          icon: const Icon(Icons.more_horiz,
                                              size: 20),
                                          onPressed: locked
                                              ? null
                                              : () => menu(item)),
                                  ]),
                              onLongPress: item.removable && !locked
                                  ? () => item.archived
                                      ? menu(item)
                                      : onDelete(item.id)
                                  : null,
                              onTap: () => onSelect(item.id))),
                  ])),
                  row(strings.settings,
                      icon: Icons.settings_outlined,
                      selected: settings,
                      trailing: demo
                          ? Text(strings.demo,
                              style:
                                  TextStyle(fontSize: 13, color: tokens.muted))
                          : null,
                      onTap: locked ? null : onSettings),
                ])));
  }
}

/// A ring that turns while a session works. Yellow is an open pull request or
/// a question, green is all pull requests merged and red is a conflict or a
/// failure. A session with nothing merged and nothing to answer has no dot. The
/// title of the row tells the same to screen readers.
class StatusDot extends StatelessWidget {
  const StatusDot(this.status, {this.pulls = const [], super.key});
  final String status;

  /// The status of each pull request of the session.
  final List<String> pulls;

  @override
  Widget build(BuildContext context) {
    const yellow = Color(0xFFEAB308), green = Color(0xFF16A34A);
    final danger = BlastoTokens.of(context).status(StatusTone.danger).text;
    final merged = status == 'merged' ||
        pulls.contains('merged') &&
            pulls.every((pull) => ['merged', 'closed', 'archived'].contains(pull));
    final color = status == 'blocked' || pulls.contains('conflict')
        ? danger
        : status == 'needs_human' || pulls.contains('open')
            ? yellow
            : merged
                ? green
                : null;
    if (color == null && status != 'running') return const SizedBox.shrink();
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: color == null
            ? const ExcludeSemantics(child: _Ring())
            : Container(
                width: 8,
                height: 8,
                decoration:
                    BoxDecoration(color: color, shape: BoxShape.circle)));
  }
}

class _Ring extends StatefulWidget {
  const _Ring();
  @override
  State<_Ring> createState() => _RingState();
}

class _RingState extends State<_Ring> with SingleTickerProviderStateMixin {
  late final turn = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 800));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      turn.stop();
    } else if (!turn.isAnimating) {
      turn.repeat();
    }
  }

  @override
  void dispose() {
    turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
      turns: turn,
      child: const SizedBox.square(
          dimension: 8,
          child: CircularProgressIndicator(
              value: .75,
              strokeWidth: 2,
              strokeAlign: CircularProgressIndicator.strokeAlignInside,
              color: Color(0xFF2563EB))));
}

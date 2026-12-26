import 'package:flutter/material.dart';

import 'app_switcher.dart';
import 'l10n/app_localizations.dart';
import 'switcher_view.dart';
import 'theme.dart';

typedef SessionItem = ({
  String id,
  String title,
  bool unread,
  bool removable,
  bool archived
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
      required this.onNew,
      this.onProject,
      required this.onSelect,
      required this.onDelete,
      required this.onArchive,
      required this.onRestore,
      required this.onArchived,
      required this.onSettings});
  final AppSwitcher switcher;
  final List<SessionItem> items;
  final String? active;
  final bool demo, settings, archived;
  final VoidCallback onNew, onSettings, onArchived;

  /// Starts a new project. Null where the server cannot set one up.
  final VoidCallback? onProject;
  final ValueChanged<String> onSelect, onDelete, onArchive, onRestore;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final tokens = BlastoTokens.of(context);
    Widget row(String title,
            {IconData? icon,
            Color? color,
            Widget? trailing,
            bool selected = false,
            VoidCallback? onLongPress,
            required VoidCallback onTap}) =>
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
            onLongPress: onLongPress,
            onTap: onTap);
    Future<void> menu(SessionItem item) async {
      final action = await showModalBottomSheet<String>(
          context: context,
          useSafeArea: true,
          builder: (sheet) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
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
                  if (onProject != null)
                    row(strings.newProject,
                        icon: Icons.auto_awesome_outlined, onTap: onProject!),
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
                          direction: item.removable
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
                              trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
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
                                          onPressed: () => menu(item)),
                                  ]),
                              onLongPress: item.removable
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
                      onTap: onSettings),
                ])));
  }
}

import 'package:flutter/material.dart';

import 'app_switcher.dart';
import 'l10n/app_localizations.dart';
import 'switcher_view.dart';
import 'theme.dart';

typedef SessionItem = ({String id, String title, bool unread, bool removable});

/// The drawer on phones and the left rail on wide screens.
class SessionList extends StatelessWidget {
  const SessionList(
      {super.key,
      required this.switcher,
      required this.items,
      required this.active,
      required this.demo,
      required this.settings,
      required this.onNew,
      required this.onSelect,
      required this.onDelete,
      required this.onSettings});
  final AppSwitcher switcher;
  final List<SessionItem> items;
  final String? active;
  final bool demo, settings;
  final VoidCallback onNew, onSettings;
  final ValueChanged<String> onSelect, onDelete;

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
                  const SizedBox(height: 8),
                  Expanded(
                      child: ListView(padding: EdgeInsets.zero, children: [
                    for (final item in items)
                      row(item.title,
                          selected: item.id == active,
                          trailing: item.unread
                              ? Semantics(
                                  label: strings.unread,
                                  child: Container(
                                      key: ValueKey('unread:${item.id}'),
                                      width: 7,
                                      height: 7,
                                      decoration: BoxDecoration(
                                          color: tokens.accent,
                                          shape: BoxShape.circle)))
                              : null,
                          onLongPress: item.removable
                              ? () => onDelete(item.id)
                              : null,
                          onTap: () => onSelect(item.id)),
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

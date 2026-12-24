import 'package:flutter/material.dart';

import 'app_switcher.dart';
import 'l10n/app_localizations.dart';

bool _dark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color _muted(BuildContext context) =>
    Color(_dark(context) ? 0xffa9a79d : 0xff5b5c53);

Widget _icon(BuildContext context, String id) {
  final image = Image.asset(
    'assets/repo-icons/$id-512.png',
    width: 24,
    height: 24,
    excludeFromSemantics: true,
  );
  if (!_dark(context)) return image;
  return DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(5.25),
      border: Border.all(color: const Color.fromRGBO(169, 167, 157, 0.70)),
    ),
    child: image,
  );
}

ButtonStyle _style(BuildContext context, bool pill) {
  final colors = Theme.of(context).colorScheme;
  return TextButton.styleFrom(
    foregroundColor: colors.onSurface,
    minimumSize: Size(48, pill ? 48 : 56),
    padding: pill
        ? const EdgeInsets.fromLTRB(8, 0, 12, 0)
        : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    shape: pill
        ? const StadiumBorder()
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
  ).copyWith(
    overlayColor: WidgetStatePropertyAll(colors.onSurface.withAlpha(26)),
    side: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? BorderSide(color: colors.primary, width: 2)
          : BorderSide.none,
    ),
  );
}

class SwitcherMark extends StatelessWidget {
  const SwitcherMark(this.controller, {super.key});
  final AppSwitcher controller;

  Future<void> _show(BuildContext context) async {
    if (controller.apps.length <= 1) return;
    final target = await showModalBottomSheet<SwitcherApp>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).cardColor,
      barrierLabel: AppLocalizations.of(context)!.switcher_close,
      barrierColor: Color(_dark(context) ? 0x8f000000 : 0x661f1e1d),
      constraints: const BoxConstraints(maxWidth: 480),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(duration: Duration(milliseconds: 240)),
      builder: (_) => _Sheet(controller),
    );
    if (target == null || target.id == 'vibe' || !context.mounted) return;
    final opened = await controller.open(target);
    if (!opened && context.mounted && controller.apps.contains(target)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.switcher_error)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final enabled = controller.apps.length > 1;
    final mark = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _icon(context, 'vibe'),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            strings.appName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Inter',
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (enabled) ...[
          const SizedBox(width: 8),
          Icon(Icons.keyboard_arrow_down, size: 16, color: _muted(context)),
        ],
      ],
    );
    if (!enabled) {
      return Padding(padding: const EdgeInsets.only(left: 8), child: mark);
    }
    return Semantics(
      label: strings.switcher_aria_label,
      button: true,
      child: TextButton(
        style: _style(context, true),
        onPressed: () => _show(context),
        child: mark,
      ),
    );
  }
}

class _Sheet extends StatelessWidget {
  const _Sheet(this.controller);
  final AppSwitcher controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (controller.apps.length <= 1) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
            Navigator.pop(context);
          }
        });
        return const SizedBox.shrink();
      }
      final strings = AppLocalizations.of(context)!;
      return Semantics(
        container: true,
        label: strings.switcher_menu_label,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            8,
            12,
            8,
            16 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 32,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: _muted(context),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Semantics(
                  header: true,
                  child: Text(
                    strings.switcher_sheet_title,
                    style: const TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              for (final app in controller.apps) _row(context, app),
            ],
          ),
        ),
      );
    },
  );

  Widget _row(BuildContext context, SwitcherApp app) {
    final current = app.id == 'vibe';
    final active = Color(_dark(context) ? 0xff2e2521 : 0xfffff1e6);
    return Semantics(
      selected: current,
      child: TextButton(
        style: _style(context, false).copyWith(
          backgroundColor: WidgetStatePropertyAll(
            current ? active : Colors.transparent,
          ),
        ),
        onPressed: () => Navigator.pop(context, app),
        child: Row(
          children: [
            _icon(context, app.id),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                app.name,
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 16,
                  fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
            if (current)
              Icon(
                Icons.check,
                size: 20,
                color: Theme.of(context).colorScheme.primary,
                semanticLabel: AppLocalizations.of(context)!
                    .switcher_current_badge,
              ),
          ],
        ),
      ),
    );
  }
}

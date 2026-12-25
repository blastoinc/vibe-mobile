import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the drawer on narrow screens. Wide screens already show the rail.
Future<void> openSessions(WidgetTester t) async {
  final menu = find.byIcon(Icons.menu);
  if (menu.evaluate().isEmpty) return;
  await t.tap(menu);
  await t.pumpAndSettle();
}

Future<void> openSettings(WidgetTester t, {bool more = false}) async {
  await openSessions(t);
  await t.tap(find.byIcon(Icons.settings_outlined));
  await t.pumpAndSettle();
  if (!more) return;
  await t.dragUntilVisible(find.byType(ExpansionTile),
      find.byType(ListView).last, const Offset(0, -80));
  await t.pumpAndSettle();
  await t.tap(find.byType(ExpansionTile));
  await t.pumpAndSettle();
}

Future<void> goBack(WidgetTester t) async {
  await t.tap(find.byType(BackButton));
  await t.pumpAndSettle();
}

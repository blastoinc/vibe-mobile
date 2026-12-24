import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../server.dart';

const themePreferenceKey = 'theme_preference';
const legacyThemeKey = 'theme';
const themeValues = {'system', 'light', 'dark'};

String normalizeTheme(String? value) {
  final code = value?.trim().toLowerCase();
  return themeValues.contains(code) ? code! : 'system';
}

ThemeMode themeModeOf(String preference) => switch (preference) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };

class ThemeController extends ChangeNotifier {
  ThemeController(this.prefs);

  final SharedPreferences prefs;
  Worker? _worker;
  int _revision = 0;
  Future<void> _writes = Future.value();

  String get preference => normalizeTheme(
      prefs.getString(themePreferenceKey) ?? prefs.getString(legacyThemeKey));
  ThemeMode get mode => themeModeOf(preference);

  void applyAccount(Map<String, dynamic> data) {
    final user = data['user'];
    final value = data[themePreferenceKey] ??
        (user is Map ? user[themePreferenceKey] : null);
    if (value is! String || !themeValues.contains(value.trim().toLowerCase())) {
      return;
    }
    _store(normalizeTheme(value));
    notifyListeners();
  }

  Future<void> attach(Worker? worker) async {
    final revision = ++_revision;
    _worker = worker;
    if (worker == null || worker.token == null) return;
    try {
      final data = await worker.request('/profile/theme');
      if (_revision != revision) return;
      applyAccount(data);
    } on Exception {
      // Older Workers may omit Core profile sync. Keep the local choice.
    }
  }

  Future<void> select(String? value) async {
    ++_revision;
    await _store(normalizeTheme(value));
    notifyListeners();
    await _publish();
  }

  Future<void> _store(String value) async {
    await prefs.setString(themePreferenceKey, value);
    await prefs.setString(legacyThemeKey, value);
  }

  Future<void> _publish() {
    final worker = _worker;
    if (worker == null || worker.token == null) return Future.value();
    final value = preference;
    return _writes = _writes.then((_) async {
      try {
        await worker.request('/profile/theme',
            method: 'PUT', data: {themePreferenceKey: value});
      } on Exception {
        // Keep the local choice when Core profile sync is unavailable.
      }
    });
  }
}

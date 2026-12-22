import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../server.dart';
import 'languages.dart';

class LocaleController extends ChangeNotifier with WidgetsBindingObserver {
  LocaleController(this.prefs) {
    WidgetsBinding.instance.addObserver(this);
  }

  final SharedPreferences prefs;
  static const key = 'preferred_language';
  Worker? _worker;
  int _revision = 0;
  Future<void> _writes = Future.value();

  String? get preference => normalizeLanguage(prefs.getString(key));
  String get language => resolveLanguage(
        preference: preference,
        devices: WidgetsBinding.instance.platformDispatcher.locales
            .map((l) => l.languageCode),
      );

  void applyAccount(Map<String, dynamic> data) {
    if (prefs.getString(key) == 'system') return;
    final user = data['user'];
    final code = normalizeLanguage(data['preferred_language']) ??
        normalizeLanguage(data['locale']) ??
        (user is Map
            ? normalizeLanguage(user['preferred_language']) ??
                normalizeLanguage(user['locale'])
            : null);
    if (code == null) return;
    prefs.setString(key, code);
    _worker?.language = code;
    notifyListeners();
  }

  Future<void> attach(Worker? worker) async {
    final revision = ++_revision;
    _worker = worker;
    if (worker == null) return;
    worker.language = language;
    if (worker.token == null) return;
    if (prefs.getString(key) == 'system') {
      await _publish();
      return;
    }
    try {
      final data = await worker.request('/preferences');
      if (_revision != revision) return;
      applyAccount(data);
    } on Exception {
      // Older Workers may not expose preferences.
    }
  }

  Future<void> select(String? value) async {
    ++_revision;
    final saved = prefs.setString(key, normalizeLanguage(value) ?? 'system');
    _worker?.language = language;
    notifyListeners();
    await saved;
    await _publish();
  }

  Future<void> _publish() {
    final worker = _worker;
    if (worker == null || worker.token == null) return Future.value();
    final code = language;
    return _writes = _writes.then((_) async {
      try {
        await worker.request('/preferences',
            data: {'locale': code, 'preferred_language': code});
      } on Exception {
        // Keep the local choice when sync is unavailable.
      }
    });
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (preference != null) return;
    _worker?.language = language;
    notifyListeners();
    if (prefs.getString(key) == 'system') _publish();
  }

  @override
  void dispose() {
    ++_revision;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

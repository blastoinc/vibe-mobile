import 'dart:convert';
import 'dart:io';

import 'core_sso.dart';
import 'domain.dart';

/// The newest messages of the sessions that were opened last, so that they show
/// at once. Every account has its own files in the temporary folder of the app,
/// which other apps cannot read and backups leave out.
class SavedSessions {
  const SavedSessions([this.folder]);

  /// Another place for the files in tests.
  final String? folder;

  String get _root => '${folder ?? Directory.systemTemp.path}/blasto-sessions';
  String _name(String text) => [
        for (final byte in sha256(utf8.encode(text)))
          byte.toRadixString(16).padLeft(2, '0')
      ].join();
  File _file(String account, String origin) =>
      File('$_root/${_name(account)}/${_name(origin)}.json');

  List<Json> read(String account, String origin) {
    try {
      final data = jsonDecode(_file(account, origin).readAsStringSync());
      return data is List ? data.whereType<Json>().toList() : const [];
    } on Exception {
      // Nothing was kept, or the system cleared it.
      return const [];
    }
  }

  void write(String account, String origin, String sessions) {
    try {
      _file(account, origin)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(sessions);
    } on FileSystemException {
      // Without a copy the session only shows later.
    }
  }

  void forget(String account) => _delete((name) => name == _name(account));

  /// Removes the copies of accounts that this device does not have any more.
  void prune(Iterable<String> accounts) {
    final names = accounts.map(_name).toSet();
    _delete((name) => !names.contains(name));
  }

  void _delete(bool Function(String name) test) {
    final root = Directory(_root);
    try {
      if (!root.existsSync()) return;
      for (final item in root.listSync()) {
        if (test(item.uri.pathSegments.lastWhere((part) => part.isNotEmpty))) {
          item.deleteSync(recursive: true);
        }
      }
    } on FileSystemException {
      // The system may clear the folder at the same time.
    }
  }
}

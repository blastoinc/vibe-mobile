import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import 'domain.dart';
import 'l10n/app_localizations.dart';

const _megabyte = 1048576;

/// Asks where to keep a downloaded file.
Future<void> saveFile(String name, List<int> bytes) => FilePicker.platform
    .saveFile(fileName: name, bytes: Uint8List.fromList(bytes));

/// A file on a message.
class SentFile {
  const SentFile(this.id, this.name);
  final String id, name;

  static List<SentFile> list(Object? value) => [
        if (value is List)
          for (final item in value.whereType<Json>())
            if (item case {'id': final String id, 'name': final String name})
              SentFile(id, name)
      ];
}

/// The uploads that the server accepts. The app keeps no list of its own. The
/// server checks again and also reads the content.
class AttachmentPolicy {
  const AttachmentPolicy._(this.count, this.total, this.limits, this.blocked);
  final int count, total;

  /// The largest size for each accepted extension.
  final Map<String, int> limits;
  final Set<String> blocked;

  /// Null when the server has no policy. Then only the server checks.
  static AttachmentPolicy? read(Json data) {
    if (data['policy']
        case {
          'max_attachments_per_message': final int count,
          'max_total_bytes': final int total,
          'categories': final Json categories,
          'blocked_extensions': final List blocked
        }) {
      final limits = <String, int>{};
      for (final category in categories.values) {
        if (category case {'max_bytes': final int size, 'types': final List types}) {
          for (final type in types) {
            if (type case {'extensions': final List extensions}) {
              for (final name in extensions.whereType<String>()) {
                limits[name] = math.max(size, limits[name] ?? 0);
              }
            }
          }
        }
      }
      return AttachmentPolicy._(
          count, total, limits, blocked.whereType<String>().toSet());
    }
    return null;
  }

  static final _extension = RegExp(r'\.tar\.(?:gz|bz2|xz)$|\.[^.]*$');

  /// Why these files cannot go out with one message.
  String? problem(AppLocalizations strings, List<Asset> files) {
    if (files.length > count) return strings.fileCount('$count');
    for (final file in files) {
      final extension =
          _extension.firstMatch(file.name.toLowerCase())?[0] ?? '';
      final limit = limits[extension];
      final reason = blocked.contains(extension)
          ? strings.fileBlocked
          : limit == null
              ? strings.fileType
              : file.size == 0
                  ? strings.fileEmpty
                  : file.size > limit
                      ? strings.fileTooLarge('${limit ~/ _megabyte}')
                      : null;
      if (reason != null) return '${file.name} · $reason';
    }
    final size = files.fold(0, (sum, file) => sum + file.size);
    return size > total ? strings.fileTotal('${total ~/ _megabyte}') : null;
  }
}

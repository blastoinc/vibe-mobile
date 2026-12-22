const supportedLanguages = ['en', 'es'];
const defaultLanguage = 'en';
const intlLocales = {'en': 'en-US', 'es': 'es-ES'};
const atTimeWord = {'en': 'at', 'es': 'a las'};

String? normalizeLanguage(Object? tag) {
  if (tag is! String) return null;
  final primary = tag.trim().toLowerCase().split(RegExp('[-_]')).first;
  return supportedLanguages.contains(primary) ? primary : null;
}

String? languageFromAcceptLanguage(String? header) {
  String? best;
  var weight = 0.0;
  for (final entry in (header ?? '').split(',')) {
    final parts = entry.toLowerCase().split(';');
    final language = normalizeLanguage(parts.first);
    if (language == null) continue;
    var quality = 1.0;
    for (final parameter in parts.skip(1)) {
      final pair = parameter.split('=');
      if (pair.first.trim() == 'q') {
        quality = double.tryParse(pair.last.trim()) ?? 0;
      }
    }
    if (quality > weight && quality <= 1) {
      weight = quality;
      best = language;
    }
  }
  return best;
}

String resolveLanguage(
        {String? preference,
        String? header,
        Iterable<String> devices = const []}) =>
    normalizeLanguage(preference) ??
    languageFromAcceptLanguage(header) ??
    devices.map(normalizeLanguage).whereType<String>().firstOrNull ??
    defaultLanguage;

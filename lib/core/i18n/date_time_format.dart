import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import '../../l10n/app_localizations.dart';
import 'languages.dart';

Future<void> initializeDates() => initializeDateFormatting();

String _locale(String language) => Intl.canonicalizedLocale(
    intlLocales[normalizeLanguage(language) ?? defaultLanguage]!);

String formatDate(DateTime date, String language, {bool numeric = false}) {
  final locale = _locale(language);
  return (numeric ? DateFormat.yMd(locale) : DateFormat.yMMMd(locale))
      .format(date);
}

String formatTime(DateTime time, String language) =>
    DateFormat.jm(_locale(language)).format(time);

String formatDateTime(DateTime value, String language) {
  final lang = normalizeLanguage(language) ?? defaultLanguage;
  return '${formatDate(value, lang)} ${atTimeWord[lang]} ${formatTime(value, lang)}';
}

String formatDateOnly(String date, String language) =>
    formatDate(DateTime.parse('${date}T12:00:00Z'), language);

String formatWallTime(String time, String language) =>
    formatTime(DateTime.parse('2000-01-01T$time:00Z'), language);

String formatWeekday(int weekday, String language) =>
    DateFormat.EEEE(_locale(language))
        .format(DateTime.utc(2026, 1, 4 + weekday.clamp(1, 7)));

String formatPipelineDuration(String value, AppLocalizations strings) =>
    value.replaceAllMapped(
        RegExp(r'([0-9]+)([hms])\b'),
        (match) => switch (match[2]) {
              'h' => strings.hours(match[1]!),
              'm' => strings.minutes(match[1]!),
              _ => strings.seconds(match[1]!)
            });

String formatRelativeTime(DateTime value, AppLocalizations strings,
    {DateTime? now}) {
  final delta = value.difference(now ?? DateTime.now());
  final span = delta.abs();
  final elapsed = span.inDays > 0
      ? strings.days(span.inDays.toString())
      : span.inHours > 0
          ? strings.hours(span.inHours.toString())
          : span.inMinutes > 0
              ? strings.minutes(span.inMinutes.toString())
              : strings.seconds(span.inSeconds.toString());
  return delta.isNegative ? strings.ago(elapsed) : strings.inTime(elapsed);
}

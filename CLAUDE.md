# Blasto Vibe mobile

@AGENTS.md

Read `spec/service.json` before making any change.

## Blasto Vibe localization

- Follow spec/i18n.json for every PR. Put all UI copy in both lib/l10n/app_en.arb and app_es.arb. Use generated AppLocalizations and maintain 100% key and placeholder parity with non-empty values.
- Use lib/core/i18n/date_time_format.dart with the active locale for all displayed dates and times. Never hardcode English formats, calendar names, AM/PM or ISO timestamps in UI.
- Preserve System Default, English and Español, device and weighted Accept-Language negotiation, and English fallback. Keep locale and preferred_language optional and additive.
- Run flutter gen-l10n, flutter analyze and flutter test. The i18n parity and date checks in test/i18n_test.dart must pass.

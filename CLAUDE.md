# Blasto Vibe mobile

@AGENTS.md

Read `spec/service.blastospec` before making any change.

## Scheduled tasks

Follow [spec/schedules.blasto.blastospec](spec/schedules.blasto.blastospec) for project schedules.
Use the authenticated Vibe Worker and leave scheduling to Blasto Core.

## Blasto Core sign-in

Keep the OIDC client in lib/core_sso.dart and follow the core-sso invariant in
spec/service.json. Offer it only when the workspace reports sso_enabled. Use the
system browser, PKCE S256 and blasto-vibe://auth/callback, declared in Info.plist
and AndroidManifest.xml. Keep tokens in memory and send them only to the
workspace origin. Sign-out must end the Core session in every Blasto app.
Password, token, GitHub and Cloudflare sign-in must keep working without Core.
Update test/core_sso_test.dart with every change.

## Voice and car integrations

Keep phone, Apple CarPlay, Siri AppIntents and Android Auto commands in parity.
Every change must support English (en) and Spanish (es) prompts, templates,
shortcut phrases and Voice & Car Mode controls. Keep speech within two short
sentences and 220 characters, preserve offline behavior and test both locales.
Update spec/service.blastospec, docs/CAR_VOICE.md and test/car_voice_test.dart together.
Preserve the badge channel and authenticated workspace boundary. Leave Flutter
analysis and tests to GitHub Actions. Validate native integrations on signed builds.

## Blasto Vibe localization

- Follow spec/i18n.blastospec for every PR. Put all UI copy in both lib/l10n/app_en.arb and app_es.arb. Use generated AppLocalizations and maintain 100% key and placeholder parity with non-empty values.
- Use lib/core/i18n/date_time_format.dart with the active locale for all displayed dates and times. Never hardcode English formats, calendar names, AM/PM or ISO timestamps in UI.
- Preserve System Default, English and Español, device and weighted Accept-Language negotiation, and English fallback. Keep locale and preferred_language optional and additive.
- GitHub Actions runs flutter gen-l10n, flutter analyze and flutter test. The i18n parity and date checks in test/i18n_test.dart must pass.

## Help & Docs

Keep the six article IDs and release in lib/help_docs.dart and spec/service.blastospec
aligned with the Blasto Vibe help API. Update both ARB snapshots and
test/help_test.dart together. Preserve offline search and citation links.
Keep Help history in memory within the active session. Send questions through
the authenticated Worker only. Blasto Core credentials stay on the server.

## Customer releases

Follow the `compiled-only-distribution` invariant in [spec/service.blastospec](spec/service.blastospec) for every customer release.

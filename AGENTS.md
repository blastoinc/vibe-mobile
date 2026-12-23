# Blasto Vibe mobile: agent guide

For Claude Code, Codex and every other coding agent. This is the Flutter app for iOS and Android.

## Before any change

Read [`spec/service.blastospec`](spec/service.blastospec). It defines what the app consumes from `blastoinc/vibe` and the invariants. A declared contract is a target, not proof that the app or server implements it.

## Contracts

- Preserve every `provides` and `consumes` contract and strict backward compatibility.
- API changes are additive, with sensible defaults. Never remove or rename an endpoint, field or capability, or change a response shape or type. Un-updated apps must keep working.
- Ignore unknown response fields and default missing ones. Keep Demo / Offline mode working.
- Change the spec in the **same PR** as any change to an API, contract, capability, storage rule or invariant.

Validate from the repo root, with `BLASTO`, `VIBE` and `CORE` pointing at checkouts of `blastoinc/blasto`, `blastoinc/vibe` and `blastoinc/core`:

```sh
node "$BLASTO/spec/contracts.mjs" check spec/service.blastospec

# Cross-repo contracts
node "$BLASTO/spec/contracts.mjs" check spec/service.blastospec "$VIBE/spec/service.blastospec" "$CORE/spec/service.blastospec" --strict-all

# Breaking changes against main (skip only while main has no spec)
# The fallback covers a main branch that still has the old .json name
git fetch origin main && base=$(mktemp) &&
  { git show origin/main:spec/service.blastospec > "$base" 2>/dev/null || git show origin/main:spec/service.json > "$base"; } &&
  node "$BLASTO/spec/contracts.mjs" check spec/service.blastospec --against "$base"
```

## App parity

When a feature or API changes, keep the Flutter app in step with its web counterpart: `blastoinc/vibe-mobile` with `blastoinc/vibe`, and `blastoinc/bots-mobile` with `blastoinc/bots`.

## Collaboration

- **Tenancy:** each user's tenant is isolated by default. Share projects only explicitly, with RBAC checked on the server. Bot `system_wide` scope is opt-in only.
- **Identity:** shared spaces clearly tell humans from bots. Bot activity and item or milestone marks reach Vibe with server-side attribution.
- **Setup:** keep the guided setup walkthrough current.
- **Email:** Cloudflare Email Sending, with user preferences.

## Branding

Use only: Blasto, Blasto Core, Blasto Vibe, Blasto Bots, Blasto Inc, blastoinc, blasto.dev. Never use personal GitHub handles or legacy foreman branding in user-facing surfaces.

## Standing rules

- Write clean, minimal code. No bloat and no unrequested refactoring.
- Never commit secrets.
- Never run Playwright or browser smoke tests locally; rely on GitHub Actions CI.
- Work on a separate branch and open a ready-for-review PR. Never push directly to `main`.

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

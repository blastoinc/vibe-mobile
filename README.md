# Blasto Vibe

Flutter workspace for Android and iOS. Use the Flutter stable channel with Dart 3.13 or newer. The native projects target Android API 24+ and iOS 15+. Building for iOS requires macOS and Xcode.

[Follow the setup and architecture guide](docs/SETUP.md) to deploy and pair the services, connect your device and check transactional email.

## Run locally

```sh
flutter pub get
flutter analyze
flutter test
flutter run
```

Open **More options** and choose **Demo / Offline** to explore without credentials. Demo keeps project and asset metadata on the device and displays your messages locally. Messages are session-only. File picker paths can point to temporary files. Release builds do not offer demo transcript controls.

The app starts on your latest session. On phones the menu button opens the others. From 900 logical pixels they stay in a rail that the same button hides. **New session** starts on the current repository and takes its title from your first message. Long-press a session to delete it. Sessions are listed by latest activity and show whether they are working, need you, finished or failed. A running session shows its answer while it is written. Each session keeps your place in the conversation and what you have not sent while the app is open. Pause, resume or stop a task from the session menu. The composer holds attachments, the repository, the branch and the model that Blasto Core chose, which is read-only. Tap the mode to choose Chat, Code or Voice. Settings controls appearance, language, the workspace and sign-out, and links to Machines and AI keys in Blasto Core. Push, email preferences, guided setup, Voice & Car Mode and Help & Docs are under **More**.

**Settings → More** includes push, email preferences, guided setup, Voice & Car Mode, Help & Docs and Schedules. Schedules offer Daily and Weekly in the time zone of this device.

Appearance uses `theme_preference`: System (default, follows the device), Light (Warm Light) or Dark (Focused Dark). The app stores the choice locally. After sign-in it reads and writes optional `GET`/`PUT /api/profile/theme` when the Worker exposes Core profile sync. Older deployments can omit that route.

Open **Settings → More → Voice & Car Mode** to try spoken commands in English or Spanish. Voice input uses the device speech service even in Demo. See [CarPlay, Siri and Android Auto setup](docs/CAR_VOICE.md).

## Source control

Tap the repository in the composer to choose up to 10 repositories for a new session, set the main one and add repositories to the project. Choose **Pull requests** there, or tap the repository of a session that has started, to see its open GitHub pull requests. In Demo the repository opens that screen directly. Set the repository (such as `blastoinc/core`, `blastoinc/vibe` or `blastoinc/bots`) and default branch separately for each session. When GitHub is connected, search the repository list or create a new private repository. If GitHub is not connected, enter owner/repo manually. Tap a pull request to open it on GitHub in the default browser of the device. Drafts cannot be merged. Every merge requires confirmation of the repository, number and commit, and GitHub decides about conflicts and required checks. Demo actions are simulated while the view is open.

## Connect a Worker

Enter your Blasto URL, such as `blasto.yourdomain.com`. A bare hostname defaults to HTTPS. HTTP is allowed only for localhost and 127.0.0.1, which refer to the device itself. The app strips trailing slashes, remembers the saved Blasto URL and resolves the Vibe workspace with `GET /api/health` before saving. Allow this endpoint through access controls and return a successful JSON object such as `{"ok":true}`.

Choose **Sign in with Blasto Core**. A system browser auth session at your self-hosted URL shares one Core login across Blasto apps, and **Sign out of all Blasto apps** ends it everywhere. **Scan QR code** accepts a `blasto://qr-login` link from your Core host. Email, password, GitHub and other options stay under **More options**, and password managers can fill those fields. Saved accounts live in the shared `blasto_accounts_v1` store so signing in on one Blasto app makes that account available in the others. On launch the app uses `activeAccountId` when a saved account is present. The avatar menu lists saved accounts, **Add another account**, **Scan QR to sign in another device** and **Sign out**. Saved servers, local trees and notification history use shared preferences. Every account has its own list of sessions. Notification history is kept by origin and shared across accounts on that origin. The app opens with the saved sessions and checks the account behind them. It keeps the newest messages of the last 5 opened sessions in its temporary folder, so that they show at once, and deletes them on sign-out. Signing out removes the push registration when the server is reachable. Disable push before retiring a server.

### Expected integration contract

Settings → Language saves System Default, English or Español locally. Requests carry Accept-Language. After login, the client reads optional preferred_language or locale from GET /api/preferences on the configured server. Changes use POST /api/preferences with both fields. An explicit System Default stays local and syncs the resolved device language because Core accepts en or es. Older deployments can omit this route.

Settings → Appearance saves `theme_preference` as `system`, `light` or `dark`. After login, the client reads optional `theme_preference` from GET /api/profile/theme and writes changes with PUT /api/profile/theme. Older deployments can omit this route.

The following routes are client assumptions to verify against your deployment. Server requests use JSON and authenticated requests carry an Authorization bearer header. Adjust the integration in lib/access.dart, lib/app.dart, lib/server.dart and lib/voice.dart if your deployment differs.

| Route | Behavior |
| --- | --- |
| POST /api/auth/login | Send email and password. Return token or sessionToken, or challengeId and methods drawn from totp, passkey and webauthn. |
| POST /api/auth/verify | Send challengeId, method and a current six-digit code or credential. The server verifies TOTP. The passkey hook calls passkey on dev.blasto.vibe/mobile with origin and challenge. Supply a native WebAuthn handler and associated domains for your relying party. |
| GET /api/auth/status or /api/auth/session | Return sso_enabled. When true, also return sso_login_url as /api/auth/sso/login, which redirects to /authorize on the Core origin. Core sign-in stays hidden otherwise. |
| POST /api/auth/logout | End the session of the bearer token. With a Core access token, end the Core session too. |
| GET /api/auth/github or /api/auth/cloudflare | Start browser sign-in. The provider flow must offer a session token on completion. |
| POST /api/coding/tasks/submit | Start a session with id, spec, repo and optional repos and attachment_ids. The app sends no provider or model. |
| GET /api/coding/jobs/{id} | Return the messages, status, report and queue of a session. The app reads an open session again while it is live. |
| POST /api/coding/jobs/{id}/messages, /answer or /append | Continue a session. DELETE /api/coding/jobs/{id}/messages/{messageId} removes a queued message and POST to its /steer sends it now. |
| POST /api/coding/jobs/{id}/pause, /stop or /resume | Control the turn of a session. |
| GET /api/coding/github/pulls | Return the open pull requests of repo as the JSON array that GitHub returns. |
| POST /api/coding/review or /api/coding/github/pulls/merge | Approve a result, or squash its pull request after another check on the server. |
| GET and PUT /api/coding/projects | Read the repositories of the project and add one. |
| POST /api/attachments | Multipart file. Return attachment.id for attachment_ids. The project tree itself is local. |
| GET /api/attachments/policy or /api/attachments/{id} | Return the accepted types and limits, or the bytes of a file on a message. |
| POST /api/chat | Used by Voice & Car Mode only. Send projectId, flow, model (always auto) and message. Return a reply string in a JSON object. |
| WebSocket /api/voice | Send projectId, flow and model (always auto) in the first JSON frame, without a voice choice, then mono 24 kHz PCM16 audio. Return transcript lines as text frames. Mute suspends audio transmission. The client displays text replies and does not play synthesized audio. |

For Core sign-in, register a public client in Core with the ID `vibe-mobile`, the app `vibe`, and `blasto-vibe://auth/callback` as both a redirect URI and a post-logout redirect URI. The app uses Authorization Code with PKCE S256 and sends the Core access token to the workspace as a bearer token. The workspace must accept it.

The pull requests screen needs a GitHub account in Blasto Core. Vibe has no routes for pipelines, reviews, Bitbucket or Origin, so the app does not offer them.

Users cannot choose the model or the voice. The app always sends model auto and Blasto Core picks both. The composer shows the resolved model and speed read-only once a session has one.

## Push and unread counts

Configure Firebase for dev.blasto.vibe_app on Android and dev.blasto.vibeApp on iOS. Supply android/app/google-services.json or add GoogleService-Info.plist to the Runner target. For iOS enable Push Notifications, provision the entitlement and configure APNs in Firebase. Keep configuration and signing credentials out of Git. The app can run without Firebase configuration. Device delivery requires a configured build.

In **Settings → More → Push notifications**, grant permission to register. The adapter tracks notDetermined, granted and denied. After denial, allow notifications in OS settings and retry. The Worker must accept authenticated POST requests to /api/push/register and /api/push/unregister with the same JSON shape and return a 2xx response with an empty body or JSON object.

```json
{"token":"FCM direct-send identifier","platform":"android","deviceId":"persistent installation ID"}
```

The app persists the permission result, enabled flag, device ID and registered identifier. Disabling push unregisters before clearing local registration. Switching origins or entering Demo also unregisters. Failed unregister requests retain the registration for retry.

Send a notification with a data payload like this one. Use string values for FCM data.

```json
{"id":"event-42","title":"Build finished","body":"Open the result","projectId":"root","tab":"workspace","flow":"code","unreadDelta":"1"}
```

Use the local project ID, including for a nested project. Tabs are workspace, vcs and settings. Assets and inbox tabs open the session. Flows are chat, code and voice. Unknown project IDs open as children of the root. Foreground arrivals update unread counts. Background and cold-start notifications enter through the system notification tap. Repeated event IDs count once. A dot marks a session with unread items. Opening the session or its notification clears them.

The injectable badge updater sends the total to setBadgeCount on dev.blasto.vibe_app/badges. iOS sets the app badge. Android posts a low-priority summary with a count, whose display depends on the launcher. Missing handlers are tolerated.

## CI and releases

GitHub Actions checks pushes and pull requests to main. Codemagic runs dependency resolution, analysis and tests before building APK and AAB on Linux or IPA on mac_mini_m2. Import codemagic.yaml and select the workflow. Configure environment groups using the commented placeholders as needed.

* For distribution, upload an Android keystore and enable the android_signing reference. Gradle reads CM_KEYSTORE_PATH, CM_KEYSTORE_PASSWORD, CM_KEY_ALIAS and CM_KEY_PASSWORD. Without a keystore Android uses debug signing for evaluation only.
* Upload matching Apple distribution credentials and an App Store provisioning profile for dev.blasto.vibeApp to Codemagic before running the iOS workflow. Supply Firebase configuration before building push-enabled variants.

Tests use mock HTTP, shared preferences, push, badge and file selection adapters. They require no Worker, signing secrets or live Firebase project. Check native permission prompts, background delivery, launcher badges and microphone capture on configured devices.

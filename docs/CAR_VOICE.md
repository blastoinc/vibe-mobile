# Blasto Vibe voice and car setup

## Try it on the phone

While parked, sign in or open More options and choose Demo / Offline. Select a session, open **Settings → More → Voice & Car Mode**, choose English or Spanish and grant microphone and speech permissions when prompted. Tap an action or use **Speak a command** and wait for the prompt to finish. Capture asks for the idea separately. Auto-read controls replies. Listening prompts and Siri dialogs remain audible according to system settings.

Voice follows the app language until you choose a voice language. The phone remembers that choice for commands, car templates and spoken replies, even when the app language changes.

| English | Español |
| --- | --- |
| Check project status | Estado del proyecto |
| Capture new app idea | Capturar nueva idea |
| Read next clarifying question | Leer siguiente pregunta |
| Read worksheet summary | Leer resumen de hoja de trabajo |

The bridge status identifies the native handler that acknowledged the templates. It cannot confirm a connected head unit or an approved entitlement. Keep the workspace open. The service and scene share the phone engine. Cold launches without an active workspace ask you to open the app when parked. Sign in again after process termination. Avoid simultaneous use of the separate live Voice conversation.

The device speech provider may process audio online. The app sends text through authenticated `POST /api/chat` using the selected project ID and default chat model. Commands keep to the project until someone chooses a session, starts one, sends a message or opens a notification. The session that the app opens on its own at the start does not count. Live status, question and worksheet accuracy depend on the Worker having that context. After seven seconds or an invalid response the client uses local project metadata, a sample question and the latest local idea. Capture replaces the previous idea in device preferences for that origin and project, shared across accounts on the origin. Avoid sensitive content. There is no automatic retry or sync queue. A timed-out request may still complete remotely.

## Apple CarPlay and Siri

Customer iOS builds omit the CarPlay scene and CarPlay capability until Apple grants a CarPlay entitlement. Phone voice and Siri stay available. Adding an entitlement alone does not restore CarPlay. Restoring it also requires a CarPlay scene in `Info.plist` and a CarPlay scene delegate on the Runner target.

1. Request the [CarPlay entitlement](https://developer.apple.com/carplay/) for [voice-based conversation](https://developer.apple.com/documentation/carplay/voice-based-conversation). Explain the four actions and provide a review account. Enable the approved capability for the Runner App ID, add the exact granted `com.apple.developer.carplay-*` key to Runner's signed entitlements and regenerate provisioning profiles. The wildcard is descriptive. Never sign with a literal wildcard.
2. After the entitlement is granted, restore the CarPlay scene and scene delegate, then check the Runner target contains the Swift sources and English and Spanish strings. Use a signed build on a supported OS. Confirm the CarPlay scene loads a list and a voice template, test disconnect and reconnect, then verify phone badges still update.
3. On iOS 16 or later enable Siri and Shortcuts for Blasto Vibe. Confirm the four [App Shortcuts](https://developer.apple.com/documentation/appintents/app-shortcuts) appear after installation. Set Siri and app language to match the voice picker. Say “Capture idea in Blasto Vibe”, “Check Blasto Vibe status” and “Capturar idea en Blasto Vibe”. Verify the idea prompt and a single dialog. Test the question and summary shortcuts in each language.

## Android Auto

Google requires a [supported category](https://developer.android.com/training/cars/apps/library/set-up-project). Project assistance has no dedicated category in that list. Confirm eligibility with Google before projection. Set the build environment's `ORG_GRADLE_PROJECT_blastoCarCategory` to the full eligible category string. Without this property the manifest disables the service. Phone voice remains available. Do not claim an unrelated category.

1. Install the Android SDK [Desktop Head Unit (DHU)](https://developer.android.com/training/cars/testing/dhu) and an eligible build. Enable Android Auto developer mode on the phone, start the head unit server and authorize USB debugging.
2. With the phone connected, run `adb forward tcp:5277 tcp:5277` and start `desktop-head-unit` under the SDK's `extras/google/auto` directory. Open the workspace on the phone, grant microphone access while parked, then select Blasto Vibe on the DHU.
3. Test every row and speech input in both languages. Check denied permissions, missing speech services, loss of audio focus, muted replies, offline mode, server switching and reconnection. Confirm playback returns audio focus. Verify actual microphone routing and background restrictions on physical hardware.

### Google Play Auto review checklist

- [ ] Verify category, track eligibility, host signatures and [car quality criteria](https://developer.android.com/docs/quality-guidelines/car-app-quality).
- [ ] Check readable labels, limited list length, short replies and absence of typing or setup while driving.
- [ ] Verify microphone disclosure, privacy policy, Data safety answers and permission denial behavior.
- [ ] Provide review credentials, screenshots, testing instructions and results from both languages. Check the signed release manifest.

## Bridge contract

The workspace owns `dev.blasto.vibe_app/car_voice`. Native clients request `getTemplates` or receive `templates` with locale, listening label and four ID/title pairs. They send `voiceCommand` with source, command and optional idea. Flutter returns a string and uses `listen` for prompted recognition or `speak` for playback. Siri supplies dictation and owns its dialog. Workspace disposal sends `disconnect`. Keep [the service spec](../spec/service.blastospec) and mock channel tests in sync.

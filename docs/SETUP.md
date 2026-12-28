# Set up Blasto Vibe on your phone

If your team already runs Blasto Vibe, ask for the Blasto URL and an account, then skip to [Connect the app](#connect-the-app). To explore without an account, open **More options** and choose **Demo / Offline**. Demo shows a setup preview and sends no mail.

## How the services fit together

This is the deployment layout the mobile client expects. The example hosts belong to the Blasto deployment. Use domains you control for a separate installation.

```text
vibe-mobile (Android or iOS)
    | HTTPS /api/* and secure WebSocket /api/voice
    v
Blasto Vibe (vibe.blasto.dev) ---- Blasto Core (core.blasto.dev)
    |                                account and shared workspace services
    +---- Blasto Bots (bots.blasto.dev, optional automation)

Worker handling an email event --> Cloudflare Email Sending --> inbox
```

The phone stores one active origin. Blasto Vibe must serve or forward the mobile API there, including account routes handled by Blasto Core. Service pairing happens on the server. Entering a second URL in the app switches workspaces. The phone never needs a Cloudflare sending key or a Blasto Bots service credential.

## Deploy and pair the Workers

1. Get access to the Cloudflare account and DNS zone for the deployment. Obtain the matching releases of [Blasto Core](https://github.com/blastoinc/core), [Blasto Vibe](https://github.com/blastoinc/vibe) and, optionally, [Blasto Bots](https://github.com/blastoinc/bots). This Flutter repository contains the mobile client. Use each service's deployment instructions for its exact binding names, provisioning commands and migrations.
2. Deploy Blasto Core first. In its Worker project, provision the storage listed in its configuration, apply migrations and set the deployment secrets. Attach the custom domain `core.blasto.dev`. Create the initial administrator using that release's account setup procedure.
3. Configure Blasto Vibe to use the deployed Core Worker through the service binding or HTTPS origin supported by your release. For HTTPS use `https://core.blasto.dev`. Configure the corresponding service authorization in Core and store credentials as Worker secrets. Set the public Vibe origin to `https://vibe.blasto.dev` for links and callbacks. Deploy Vibe and attach that hostname.
4. For automation, deploy Blasto Bots at `bots.blasto.dev` and authorize the workspace to call it through the server integration. Leave this step optional if you only need the mobile workspace.
5. Check the public entry point from a terminal with `curl -i https://vibe.blasto.dev/api/health`. Look for HTTP 200 and a JSON object such as `{"ok":true}`. Keep the health check reachable without a browser redirect. A successful health check verifies the entry point. Sign in with a Core-backed account and load email preferences to check the account integration separately.

## Connect the app

1. Install Flutter stable and prepare an Android device or iOS simulator. From the `vibe-mobile` directory run `flutter pub get`, then `flutter run`. See the [README](../README.md) for platform requirements and release builds.
2. Open **More options → Guided setup** for a preview. Go back, enter your Blasto URL such as `blasto.yourdomain.com` and choose **Sign in with Blasto Core**. **More options → Test connection** checks a host without saving it. The app adds HTTPS, strips trailing slashes, remembers the Blasto URL and saves the workspace after a successful health check.
3. Finish Blasto Core sign-in in the browser. If Core is unavailable, open **More options** and sign in with email and password, complete any second factor, or paste a session token. The signed-in account is saved in the shared Blasto account store, so the next launch can restore it and the other Blasto apps can use it. After a successful authenticated connection the app posts `{"client":"vibe-mobile"}` once to `/api/setup/walkthrough/progress` so Blasto Core can mark **Mobile app pairing** complete. A missing route or network error does not block sign-in.
4. Open **Settings → More → Guided setup**. The six steps cover connection, account, verification, Core pairing, email and optional Bots in the preview. The server supplies live titles, descriptions and progress. **Complete** means done, **pending** needs attention and **optional** can be skipped. Tap **Refresh** after making changes. Turn **Dismiss walkthrough** on to hide the steps and off to reopen them.
5. To change hosts, disable push first and use **Settings → Workspace**. Every account has its own list of sessions. Notification history is shared across accounts on the same origin.

## Configure and check email

The server that handles each event chooses the recipient and template. Configure the sending Worker for every service that sends directly, or route those events through one shared sender.

1. Follow [Cloudflare's Email Sending setup](https://developers.cloudflare.com/email-service/get-started/send-emails/) to onboard the sending domain, publish the requested DNS records and verify a test recipient. Wait for the domain to be ready.
2. Add the sending binding expected by the Worker, or configure its supported API credentials as secrets. Set a sender on the verified domain and check that links point to your public deployment. Redeploy the affected service.
3. As an administrator use a build with the `emailAdmin` feature and open **Settings → More → Cloudflare Email · Admin**. Check the configuration, sending state and sender. Enter a verified test recipient or leave it blank to use your account. Tap **Send test email** here or in the signed-in walkthrough. Confirm receipt in the inbox. An accepted request alone does not prove delivery.
4. Create a test account through your deployment's registration flow. Check for the server's welcome message and verification instructions. On the app's sign-in screen choose **More → Verify email**, request another message if needed, paste the verification token and tap **Confirm email**.
5. Choose **Forgot password**, enter the account address and request a reset. Open **More → Reset password**, paste the reset token and enter a new password. Return to sign-in and try the new password. If the email provides only a web link, follow it in the browser. The app accepts a token directly.
6. Open **Settings → More → Email notification preferences**. Change a category, save and refresh to verify persistence. Trigger a matching event in the workspace. The sending service should honor the saved categories and always allow security and password-reset messages. Push settings are independent.

## Mobile API assumptions

Confirm these JSON shapes against the deployed Worker. Paths below include the `/api` prefix. The app sends a bearer token when signed in. The server must enforce account ownership, admin permissions for status and tests, and mandatory security mail.

| Method and path | Expected data |
| --- | --- |
| GET /api/setup/walkthrough | `{"dismissed":false,"steps":[{"id":"vibe","title":"Connect","description":"Check the host","status":"complete"}]}` with up to six steps |
| POST /api/setup/walkthrough/progress | `{"dismissed":true}` or `false` for the flag. After sign-in the app also sends `{"client":"vibe-mobile"}` once. |
| POST /api/auth/forgot-password | `{"email":"user@example.com"}` |
| POST /api/auth/reset-password | `{"token":"…","newPassword":"…"}` |
| POST /api/auth/verify-email/request | `{"email":"user@example.com"}` |
| POST /api/auth/verify-email/confirm | `{"token":"…"}` |
| GET /api/profile/theme | Optional. `{"theme_preference":"system"}` with `system`, `light` or `dark`. |
| PUT /api/profile/theme | Optional. Send `{"theme_preference":"dark"}`. Keep the local appearance if the route is missing. |
| GET /api/notifications/email/preferences | Boolean category map, optionally inside `preferences` |
| PUT /api/notifications/email/preferences | Flat map such as `{"builds":false,"security":true,"passwordReset":true}` |
| GET /api/email/status | `{"configured":true,"enabled":true,"from":"hello@blasto.dev"}` |
| POST /api/email/test | `{"to":"user@example.com"}` or `{}` for the current account |

Successful writes may return an empty 2xx response or a JSON object. Adapt [the Worker client](../lib/server.dart) and [domain models](../lib/domain.dart) if your deployment uses different fields.

## Troubleshooting

- **Health check fails.** Enter the bare hostname without a path. Check DNS, TLS and Cloudflare Access rules. A browser login page cannot satisfy the JSON check. On a phone, localhost refers to the phone.
- **Health succeeds but sign-in fails.** Check the Vibe-to-Core binding, service authorization and account environment. For 401 or 403 responses, sign in again and verify the role required by the action.
- **Preview or unavailable feature.** Older Workers may lack these routes. Existing sign-in and workspace features remain usable. Upgrade the relevant Worker, check route forwarding and refresh.
- **Mail missing.** Check spam, the sender domain, recipient restrictions and the sending Worker's delivery logs. Verify the notification category. For expired or used tokens, request a fresh message from the same workspace. Keep passwords, tokens and message links out of support logs.

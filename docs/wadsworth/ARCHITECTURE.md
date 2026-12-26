# Wadsworth fork architecture

This document records the fork-specific boundaries. Upstream's Android architecture rules in
[`android/AGENTS.md`](../../android/AGENTS.md) and design notes in `android/docs/` remain the
source of truth for the app itself.

## Assistant role (Android system integration)

Android lets an app hold `android.app.role.ASSISTANT`; the user grants it through Settings, no
root is needed. The fork currently imports the implementation from upstream experimental PR
`anomalyco/opencode-mobile#131` (`android/assistant`):

| Piece | Location | Purpose |
|---|---|---|
| Assistant service | `android/app/src/main/kotlin/ai/opencode/app/assistant/OpenCodeAssistantService.kt` | `VoiceInteractionService`; runs while OpenCode holds the assistant role. |
| Session service | same file (`OpenCodeAssistantSessionService`) | Opens an `OpenCodeAssistantSession` for each invocation. |
| Recognition stub | same file (`OpenCodeRecognitionService`) | Required service declaration; not offered as the phone's speech recognizer. |
| Overlay/flow | `assistant/AssistantFlow.kt`, `assistant/AssistantOverlay.kt` | Shows the compact assistant panel/call UI and handles list/session/voice setup. |
| Setup entry | `android/feature/system/.../assistant/AssistantSetupClient.kt` and `AssistantSettingsView.kt` | Checks role/side-button state and opens the system Digital assistant / side-button settings. |
| Manifest/XML | `android/app/src/main/AndroidManifest.xml`, `res/xml/assistant_service.xml`, `assistant_recognition.xml` | Declares the assistant services, exported with system permissions, and `supportsAssist="true"`. |

Control flow:

1. The user enables **Settings › Experimental › Assistant** (off by default).
2. **Settings › Assistant › Use OpenCode as Assistant** opens Android's
   `ACTION_VOICE_INPUT_SETTINGS` (with fallbacks) so the user can select OpenCode.
3. **Side Button** opens the OEM/Android screen for the power/side-button long-press and points
   the user to choose Digital assistant.
4. Holding the side button/assistant trigger shows `AssistantOverlay`; if configured, it starts or
   follows the app's normal voice call against the connected OpenCode server. The still-locked
   case shows an unlock prompt (`AssistantActivity`) and returns to the panel after unlocking.
5. The imported XML currently sets `supportsLaunchVoiceAssistFromKeyguard="false"` and has no
   hotword/always-on wake word. This is intentional active-user invocation, not a Google
   Assistant hotword replacement; test whether keyguard launch works on the target phone.

No root, bootloader unlock or Play Integrity modification is required. The role may be hidden or
behave differently on some OEM builds; see [ASSISTANT_ROLE_TEST.md](ASSISTANT_ROLE_TEST.md).

## Voice and sessions

Voice sessions use OpenCode Mobile's existing voice stack (`feature/voice`, `VoiceCallService`,
Gemini/realtime voice models as configured by the connected OpenCode server) and existing session
plumbing. The assistant panel starts an OpenCode voice call to the configured session choice
(new / most recent / pinned session). Context and memory stay in the connected OpenCode server
(Assistinator on the NAS), so the phone does not maintain a separate memory store.

Side-button assistant calls have a configurable **End Idle Calls** timeout (default 10 seconds,
Never available) under Settings › Assistant. After the assistant finishes speaking, quiet hangs
up the call; speech, questions, pending permissions, confirmation cards and user input pause or
reset the countdown. If server work is still pending when it expires, the call ends and the
prompt is handed to a WorkManager watcher instead of keeping Gemini Live open; the finished reply
is posted as a notification and spoken by the phone's local TTS (no extra voice-model call).

Prerequisites on the server side:

- the OpenCode server must be reachable from the phone (HTTPS reverse proxy or private
  Tailscale/VPN route; pairing or manual connection as in upstream docs);
- a voice-capable model must be configured in OpenCode if a spoken call is used;
- the server must support the client-MCP endpoints used by OpenCode Mobile's phone tools (the
  fork's imported code targets the current OpenCode V2 API; check `/api/experimental/client-mcp`
  and server version compatibility when deploying).

## Phone-local tools over client-MCP

The imported assistant feature is not an IM bridge and does not require a separate inbound server
on the phone. It uses OpenCode's **client-MCP** channel in an outbound WebSocket from the app:

- `android/server/.../clienttools/ClientToolsClient.kt` attaches the phone as a client MCP
  provider to the active OpenCode server/directory.
- `android/server/.../clienttools/PhoneToolSpecs.kt` defines the `android_*` phone tools presented
  to the session (upstream PR describes ~40 tools; the fork adds `send_whatsapp`).
- `android/feature/voice/PhoneTools.kt` parses calls, executes the local Android operation and
  returns structured results. `PhoneAccess.kt` handles runtime and special permissions.
- The app/panel asks for confirmation with an on-phone card for sensitive actions (calls, texts,
  reading private data, risky notification actions). Settings › Assistant › Permissions lets the
  owner decide what still asks first; check the exact defaults on the device before use.

What the current imported tools can do (grouped):

- **Timers / clock / media / device**: set/cancel alarms and timers, show clock, flashlight, media
  playback and controls, ringer/volume, display/brightness/rotation/timeout, Do Not Disturb,
  phone status and basic device info, take photo, open settings, clipboard, open apps/links/maps.
- **Comms**: contacts lookup/add, calls (with confirmation), SMS/text send/draft/read, call log
  (with permissions/assistant role), WhatsApp send (with confirmation), draft email, calendar
  read/write, location, share to another app.
- **Notifications**: notification-listener read/dismiss/reply/actions, including replying via
  notification `RemoteInput` where the source app supports it.
- **Screen context**: Android `AssistStructure` screen reading via `read_screen` (user-controlled
  `Use Text From Screen` setting), not blanket accessibility scraping.

**WhatsApp:** there is no public Android API for an app to send new messages from the personal
WhatsApp account, and WhatsApp exposes its direct Assistant send path only to Google-signed
callers. The fork's `send_whatsapp` uses WhatsApp's own `whatsapp://send?phone=…&text=…` chat to
prefill the exact recipient and message, then a debug-only `WhatsAppAccessibilityService`
scoped to `com.whatsapp` waits for that draft and clicks Send once. `send_whatsapp_group`
supports a manual phone-local allowlist in **Settings › Assistant › WhatsApp Groups** (alias +
`https://chat.whatsapp.com/…` invite link); the link opens the group chat directly for a member,
Accessibility sets the composer text with `ACTION_SET_TEXT` and clicks Send, and invite codes
stay local and out of logs. The service does nothing unless an assistant request is pending,
never uses the keyboard, searches, scrolls, opens chats, or performs global gestures. Settings ›
Assistant › Permissions controls “Send WhatsApp” (Ask First/Always) and the service's special
access; it requires an unlocked phone (Extend Unlock with the car's Bluetooth is the driving
setup) and fails if an invite link is reset or a different draft is open. Existing notification
reply still handles incoming WhatsApp notification replies via `RemoteInput`. No NAS bridge or
account credentials are involved. Use only for explicit owner-requested messages (no
bulk/automated spam), respecting WhatsApp's terms.

A separate NAS bridge protocol is **not required** for these phone tools while the app can attach
to the OpenCode server's client-MCP endpoint. The companion Assistinator repo remains the home
for server-side sessions, scheduler, email/calendar/memory tools and any future server-side
approval/audit extensions.

## Security and privacy boundaries

- Assistant role, phone tools and approvals run on the phone; no root is used.
- The app never exposes an inbound listener for tool calls; it connects outbound to the configured
  OpenCode server. Keep server credentials in Keystore-backed app storage and out of git/logs.
- Sensitive tools require confirmation by default. Do not "Always allow" calls/texts/notifications
  or screen access without understanding the risk. Locked-device actions must not silently send
  messages or approve sensitive operations.
- Screen reading is restricted to Android assist data and the app's own UI where applicable; it
  is not a general accessibility reader of all apps.
- Accessibility-based WhatsApp automation is a high-privilege capability and may be noticed by
  banking/security apps even without root. It is scoped to `com.whatsapp`, only active while a
  send is pending, debug-only, and separately switched on in Android Accessibility settings.
  Keep its permission and “Send WhatsApp” confirmation settings deliberate.
- No credentials, pairing codes, server URLs, signing keys or personal transcripts should be
  committed to this public repo or included in logs/screenshots.
- Use the existing OpenCode approvals/permissions for server-side tools. Phone tools should
  remain an extension of the same owner-controlled model, not a bypass of Assistinator's
  permission policy.

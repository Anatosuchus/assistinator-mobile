# Assistant role capture test (no root)

Goal: prove that the fork's OpenCode build can capture Android's Digital assistant role and be
invoked from the system assistant gesture/side button on the actual phone, without root and
without breaking banking/Play Integrity. The imported assistant experiment is deliberately behind
an off-by-default setting.

## Build and install

Build a debug APK from this repo (see [DEVELOPMENT.md](DEVELOPMENT.md) for prerequisites):

```bash
export JAVA_HOME=/path/to/jdk-17
export ANDROID_HOME=/path/to/Android/Sdk
cd android
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Debug package: `ai.opencode.mobilecode.debug` (installs beside the Play OpenCode app; label
`OpenCode`). The upstream Android build requires Android 13+.

Optional sanity checks before opening Settings:

```bash
adb shell pm list packages | grep opencode
adb shell dumpsys package ai.opencode.mobilecode.debug | grep -E 'versionName|versionCode'
```

## On-phone test

1. Open the debug app once. Complete connection/onboarding enough to have a server available
   (manual HTTPS connection to the Assistinator OpenCode endpoint or pair link). Assistant role
   capture itself is a system setting, but the panel needs a server for a real call.
2. Open **Settings › Experimental › Android** and turn on **Assistant**.
3. Open **Settings › Assistant**.
   - Tap **Use OpenCode as Assistant**. Android should open the system *Digital assistant app*
     picker (or fall back to Default apps / Settings). Select **OpenCode** (it may be listed as
     `ai.opencode.mobilecode.debug` if the label is not shown).
   - Tap **Side Button**. Choose the screen that makes **Press & hold power button** /
     **Side button** open the **Digital assistant** (not the Power menu).
   - Check the status of the three rows: Assistant (selected), Side Button (set), Voice (ready).
     If Voice is off, enable Voice for a full spoken call test; without it the panel should still
     open and explain what is needed.
4. Lock/unlock behavior can be tested separately; the imported assistant sets
   `supportsLaunchVoiceAssistFromKeyguard="false"`, so do not assume lock-screen invocation works.
5. Hold the side/power button (or use the phone's assistant gesture, e.g. corner swipe/Power hold
   on Pixel). Expected:
   - instead of Gemini, the OpenCode assistant overlay/panel opens;
   - the panel shows the assistant flow (ready to speak / sign-in or setup notice);
   - if a voice-capable server/model is configured, holding and speaking starts a voice call to
     the chosen session; otherwise it explains the missing setup;
   - no root prompt, no Play Integrity change.
6. Test a benign phone action only if you want to exercise the imported phone tools (e.g. ask
   "set a timer for one minute"); calls/texts/notifications should show an on-phone approval card
   by default. Do not approve sensitive actions during the role-capture test.
   For WhatsApp: open **Settings › Assistant › Permissions**, allow Contacts, set **Send
   WhatsApp** to **Always**, then under **Special App Access** enable **WhatsApp Accessibility**
   (on a sideloaded debug build, allow restricted settings from OpenCode's App info if Android
   blocks it). With the phone unlocked, ask the assistant to send a test contact a WhatsApp
   message; WhatsApp should open the exact chat with the message prefilled, Accessibility should
   click Send once, and the result should only report Sent after the composer clears. For a
   configured group, add its alias and invite link in **Settings › Assistant › WhatsApp Groups**
   first, then ask the assistant to send the message to that group alias; WhatsApp should open
   the group chat directly, Accessibility should fill the composer and click Send, and the result
   should only report Sent after the composer clears.
7. Test restoration: **Settings › Apps › Default apps › Digital assistant app** and select Google
   (Gemini) or None, and restore the side-button setting to Power menu if desired. This leaves the
   fork installed but not the default assistant.

## Evidence to collect

Record on the test PR/issue (no tokens or personal message content):

- Phone model, Android version/build, OEM skin and whether side button/corner gesture triggers it.
- Screenshot or exact outcome of **Settings › Assistant** status rows and the system Digital
  assistant picker showing OpenCode.
- Outcome of holding the side button/assistant gesture, and any overlay/panel behavior.
- Whether Gemini can be reselected afterwards; whether banking apps/Play Integrity still behave.
- If it fails: `adb shell cmd role get-role-holders --user 0 android.app.role.ASSISTANT`, the
  relevant `adb shell dumpsys role`/`dumpsys voiceinteraction` output (redact personal data), and
  `adb logcat` lines around the trigger.

Useful adb checks:

```bash
adb shell cmd role get-role-holders --user 0 android.app.role.ASSISTANT
adb shell dumpsys voiceinteraction | head -80
adb logcat | grep -iE 'assistant|voiceinteraction|opencode'
```

## Local emulator verification (23 December 2026)

Verified on the local Android 17 / SDK 37 emulator (`sdk_gphone16k_x86_64`) with the debug build of
commit `d622968d`:

- `adb install -r android/app/build/outputs/apk/debug/app-debug.apk` installed
  `ai.opencode.mobilecode.debug`.
- `adb shell cmd role get-role-holders --user 0 android.app.role.ASSISTANT` initially reported
  Google (`com.google.android.googlequicksearchbox`). After
  `adb shell cmd role add-role-holder --user 0 android.app.role.ASSISTANT ai.opencode.mobilecode.debug`,
  the holder became `ai.opencode.mobilecode.debug`.
- `dumpsys voiceinteraction` then showed:
  - `mComponent=ai.opencode.mobilecode.debug/ai.opencode.app.assistant.OpenCodeAssistantService`
  - `Session service=ai.opencode.app.assistant.OpenCodeAssistantSessionService`
  - `Recognition service=ai.opencode.app.assistant.OpenCodeRecognitionService`
  - `Supports assist=true`, `mBound=true`
- Logcat showed `OpenCode/app: Assistant service ready` when the system bound the service.
- Triggering with `adb shell input keyevent --longpress KEYCODE_ASSIST` produced
  `VoiceInteractionManager: showSessionForActiveService()`, `OpenCode/app: Assistant opened`, and a
  `VoiceInteractionSession` window. The preview build then logged `Assistant is off` because the
  experimental **Assistant** toggle is off by default. `MainActivity` launched without a crash.
- The emulator was run read-only and shut down afterwards; its temporary role grant did not touch
  any physical device.

This proves the manifest/service declarations qualify for and capture the assistant role on
current Android and that the system binds the `VoiceInteractionService`. It does **not** replace the
physical-phone test below: the emulator used an adb role grant rather than the Settings picker, and
side-button behavior, a configured server/voice model, lock-screen behavior and OEM skins remain
to be exercised on the phone.

## Expected failure modes and notes

- **OpenCode not listed in the Digital assistant picker:** the app's assistant services/XML may
  not be registered/bound, or the OEM hides third-party assistants; ensure the experimental
  toggle/setup ran and inspect `dumpsys role`/`dumpsys voiceinteraction`. On some OEMs third-party
  assistants are unavailable or restricted.
- **Side button still opens Gemini:** change the OEM's power/side-button long-press action (Pixel:
  **Settings › System › Gestures › Press & hold power button → Digital assistant**; Samsung:
  **Settings › Advanced features › Side button**), and keep the Digital assistant role set to
  OpenCode.
- **Gemini returns after reboot:** confirm the role holder and OEM side-button setting; report if
  the OS resets it. Do not root to work around it.
- **No voice model / call won't start:** the assistant panel should show a Needs Voice/No Server
  notice; configure a voice-capable model or use the text/panel setup before retesting.
- **Side button while locked:** the imported XML disables voice-assist launch from keyguard;
  this test targets unlocked invocation. Treat lock-screen/always-on hotword as separate future
  work, not part of role capture.
- **Play Store release:** the debug APK uses a different package suffix so it can coexist; the
  fork is sideloaded at this stage. Upstream Play release workflows are not used.
- **Banking apps:** no root is used, so Play Integrity should be unaffected. The assistant role
  itself does not require accessibility; phone-tool permissions are requested separately later.

# Wadsworth fork of OpenCode Mobile

This is an unofficial **public fork** of [OpenCode Mobile](https://github.com/anomalyco/opencode-mobile)
for using OpenCode as a personal Android assistant (Wadsworth) without root. Upstream remains the
source of the iOS/Android/relay codebase, releases and architecture rules. The fork is MIT-licensed
and keeps upstream's `LICENSE` and copyright notices.

## Why this fork exists

We want the phone to be a first-class assistant surface, not an IM bridge:

- registered with Android as a **Digital assistant app** (`android.app.role.ASSISTANT`), invoked
  without root from the side/power button or the system assistant gesture;
- existing OpenCode Mobile voice conversation, session continuity, approvals and notifications;
- phone-local tools exposed to the model through OpenCode's client-MCP channel, including
  explicit on-phone confirmation for calls, texts, notification replies and future WhatsApp
  actions;
- compatible with the companion **Assistinator** deployment (OpenCode server + MCP tools on the
  NAS). The phone is the user-facing assistant client; sessions, memory, email, calendar and
  long-term state stay on the server.

The fork is **not** an official OpenCode release. Do not report fork bugs to upstream unless they
also reproduce on an unmodified upstream build.

## Current state

- Based on upstream `dev`.
- The current development branch imports upstream's open experimental assistant work
  (`anomalyco/opencode-mobile#131`, branch `android/assistant`) onto current `dev`:
  - `VoiceInteractionService` / `VoiceInteractionSessionService` / stub `RecognitionService`
  - Settings › Experimental › **Assistant** toggle (off by default) and Settings › **Assistant**
    setup page
  - assistant overlay/panel opened from the system assistant trigger, backed by the app's voice
    call
  - phone-local tools over OpenCode client-MCP, with approval cards for sensitive actions
- Verification so far: debug APK assembles and the Android JVM unit-test suite passes locally
  (see [DEVELOPMENT.md](DEVELOPMENT.md)). A debug APK also captured Android's assistant role and
  bound its `VoiceInteractionService` on an Android 17 (SDK 37) emulator; see the recorded
  evidence in [ASSISTANT_ROLE_TEST.md](ASSISTANT_ROLE_TEST.md). Physical-phone role capture and
  side-button/voice testing is the next gate.

## What exists now vs. future work

Already supplied by the imported experimental assistant work:

- Android assistant-role services and side-button/assistant invocation
- voice call session UI, wake phrase/on-device voice as provided by OpenCode Mobile
- phone tools for alarms/timers, clock, flashlight, media, ringer/volume/DND/display, device
  info, settings, clipboard, opening apps/links/maps, contacts/calls/call log, SMS/texts,
  calendar, location, notifications (read/dismiss/reply/actions), sharing, screen reading via
  Android assist data, and approval prompts.

Fork work still to do:

- confirm the assistant role and side-button/gesture takeover on the actual phone, including OEM
  behavior (Pixel/Samsung/etc.);
- decide whether to keep or replace upstream's assistant UI/UX and make it clearly Wadsworth;
- add a precise WhatsApp-send tool (and other explicitly allowlisted local actions) with
  recipient/message confirmation, rate limits and audit logging. Existing notification reply and
  share tools are useful building blocks, but starting a new WhatsApp chat from the personal
  account needs a dedicated implementation and accessibility trade-off review;
- add end-to-end tests with the NAS server and document fallback/degraded behavior;
- maintain a small, rebase-friendly patch set while following upstream `dev`.

## Documentation map

- [ARCHITECTURE.md](ARCHITECTURE.md) — how the fork's assistant role, phone tools and OpenCode
  client-MCP bridge work; security boundaries; relationship to the Assistinator server.
- [DEVELOPMENT.md](DEVELOPMENT.md) — local build/test commands, upstream sync workflow, signing
  and fork rules.
- [ASSISTANT_ROLE_TEST.md](ASSISTANT_ROLE_TEST.md) — initial no-root phone test for capturing the
  Digital assistant role, evidence to collect, and how to restore Gemini.
- [PUBLISHING.md](PUBLISHING.md) — publishing the debug APK to the Assistinator download endpoint
  for browser install without USB.

Upstream Android rules still apply for Android code: [`android/AGENTS.md`](../../android/AGENTS.md).

# Wadsworth fork development guide

## Rules for this fork

- Follow [`android/AGENTS.md`](../../android/AGENTS.md) for Android code and upstream's root
  [`AGENTS.md`](../../AGENTS.md) for repo-wide conventions. Upstream owns the iOS app, relay and
  shared packages; do not modify them for Wadsworth work unless strictly required.
- Work on feature branches and open PRs against this fork's `dev`; never commit directly to `dev`
  or push to `upstream`.
- Keep custom changes modular and small so upstream `dev` can be merged/rebaselined:
  put our work near `android/app/.../assistant`, `feature/voice/Phone*`, `server/clienttools/Phone*`
  and `docs/wadsworth/`. Avoid broad refactors of upstream files.
- Do not add credentials, server addresses, pairing tokens, personal screenshots, keystores or
  `local.properties` to git. Android `.gitignore` already excludes the usual build/signing files.
- Upstream does not accept outside pull requests. Do not open PRs or issues upstream on behalf of
  this fork unless a bug is confirmed in unmodified upstream.
- Preserve `LICENSE` and attribution; this is an unofficial MIT fork.

## Build and test

Prerequisites:

- JDK 17 (AGP/Kotlin toolchain requires 17; a newer JDK can run Gradle but the toolchain still
  resolves 17)
- Android SDK with platform 37 / build tools, `ANDROID_HOME` set
- Python 3 for translation scripts run by `android/scripts/check.sh`

Example on this workstation:

```bash
export JAVA_HOME=/path/to/jdk-17
export ANDROID_HOME=/home/matt/Android/Sdk
cd android
./gradlew :app:assembleDebug          # app/build/outputs/apk/debug/app-debug.apk
./gradlew testDebugUnitTest           # all JVM unit tests
./gradlew lintDebug                   # lint
scripts/check.sh                      # translations + assemble + lint + tests (upstream CI)
```

Debug application ID is `ai.opencode.mobilecode.debug` and the display name is `OpenCode`, so it
installs beside a Play Store OpenCode build. The APK is at
`android/app/build/outputs/apk/debug/app-debug.apk`.

Install on a connected phone (developer options + USB debugging):

```bash
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

To publish the debug APK for browser install without USB, run `scripts/publish-apk.sh` from the
repository root. See [PUBLISHING.md](PUBLISHING.md) for targets, overrides and verification.

The imported assistant experiment is off by default. On the phone, use
**Settings › Experimental › Android › Assistant** to enable it, then **Settings › Assistant** to
set the default assistant and side button. See [ASSISTANT_ROLE_TEST.md](ASSISTANT_ROLE_TEST.md).

Known test note: `:server:testDebugUnitTest` has an upstream timeout-sensitive
`MultipleWindowsTests.aStalledWindowOverflowsWithoutDroppingTheOtherWindow` that can flake under
parallel load; rerun the module/test before treating it as a fork regression.

## Upstream sync workflow

`origin` is `Anatosuchus/assistinator-mobile` (this public fork); `upstream` is
`anomalyco/opencode-mobile`.

```bash
git fetch upstream --tags
git switch dev
git merge --no-ff upstream/dev
git push origin dev          # via PR if branch protection is enabled
```

For feature branches, create them from our `dev`, not directly from upstream. Do not force-push
`dev`. If an upstream change touches one of our small modified files (`AppFeature.kt`,
`AndroidManifest.xml`, settings/voice files, parity docs), resolve by keeping upstream behavior and
our additive assistant changes, run the checks, and record the upstream commit in the PR.

The fork copies upstream's release workflows, but they depend on Anomaly's AWS/Play secrets and
signing identities and must not be run from this fork. Build and test debug APKs locally; if
release signing is set up later, use a fork-owned keystore kept outside git (password manager / CI
secret) and a fork-specific tag/release workflow.

## Source map for fork work

- `android/app/src/main/kotlin/ai/opencode/app/assistant/` — assistant services, session,
  overlay/flow and phone-tool lab.
- `android/feature/system/src/main/kotlin/ai/opencode/feature/system/assistant/` — role/side-button
  setup helpers.
- `android/feature/settings/.../AssistantSettingsView.kt`, `ExperimentalSettingsView.kt` —
  experimental toggle and assistant setup/permissions pages.
- `android/feature/voice/src/main/kotlin/ai/opencode/feature/voice/Phone*.kt` — phone-local tool
  parsing/execution, permissions and notification listener.
- `android/server/src/main/kotlin/ai/opencode/server/clienttools/` — client-MCP websocket and
  tool schemas exposed to OpenCode sessions.
- `android/docs/parity/` — upstream parity maps; keep updated when touching ported areas.

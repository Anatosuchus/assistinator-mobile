# Publishing the debug APK

`scripts/publish-apk.sh` builds the fork's debug APK and copies it to the companion
Assistinator deployment's public download directory. The phone can then install it from a
browser without a USB connection.

This is **debug distribution only** for now: no release-key signing. The versioned debug
builds power the fork's in-app updater. The published files are:

- `opencode-debug-<versionCode>.apk` — each published build, for the update manifest and rollback
- `opencode-debug.apk` — the latest friendly URL
- `opencode-debug.apk.sha256` — `<64 lowercase hex>  opencode-debug.apk\n`
- `version.json` — the update manifest read by fork debug builds

The default public URLs are
`https://savigear.com:18091/wadsworth/opencode-debug.apk` and
`https://savigear.com:18091/wadsworth/version.json`. The download is public and
unauthenticated; the debug APK contains no credentials, but do not put secrets, server URLs,
tokens or personal data into the APK or publishing directory.

## Publish

From the repository root:

```bash
scripts/publish-apk.sh                       # bump the version, build and publish
scripts/publish-apk.sh --notes "voice fixes" # notes shown in the update prompt
scripts/publish-apk.sh --dry-run             # show the version/target/URL without changing anything
scripts/publish-apk.sh --no-build            # publish the existing debug APK at its current version
scripts/publish-apk.sh --no-bump             # rebuild without bumping android/version.properties
```

The script:

1. bumps `android/version.properties` (`YYYYMMDDnn`) and builds `:app:assembleDebug` with that
   version unless `--no-bump`/`--no-build` is passed;
2. finds JDK 17 (`JAVA_HOME` or the system JDK 17) and the Android SDK (`ANDROID_HOME`,
   `ANDROID_SDK_ROOT` or `sdk.dir` in `android/local.properties`);
3. verifies the APK with the SDK's `apksigner` when available;
4. computes its SHA-256 with `sha256sum` or `shasum -a 256`;
5. writes temporary files in the target directory, sets mode `644`, and moves them into place
   atomically; the manifest is written last so a client never sees a version before its APK;
6. prunes old versioned APKs to the newest `--keep` (default 3);
7. prints the versioned URL, latest URL, manifest URL, SHA-256, size and an `adb install -r` hint.

The APK stays in the mobile repository's build tree and is copied outside git. Never commit
the APK, build outputs, signing keys or `local.properties`; **commit the changed
`android/version.properties` with each publish** (as the script reminds you). The manifest
contains `versionCode`, `versionName`, `url`, `file`, `sha256`, `sizeBytes`, `notes` and
`publishedAt`.

## Targets and overrides

The default target is the local deployment mount:

```text
${ASSISTINATOR_DEPLOY_MOUNT:-/mnt/docker/assistinator}/data/downloads/wadsworth
```

If that mount directory is absent, the script falls back to SSH and creates the directory as
needed:

```text
${ASSISTINATOR_DEPLOY_HOST:-zhar}:${ASSISTINATOR_DEPLOY_PATH:-/volume1/docker/assistinator}/data/downloads/wadsworth
```

The SSH path streams uploads with `ssh "$host" "cat > 'temp'" < file`, not `scp`, because
DSM's SFTP subsystem is disabled. Temporary remote files are removed if an upload fails.

Overrides:

| Setting | Environment | Flag |
| --- | --- | --- |
| Local deployment mount | `ASSISTINATOR_DEPLOY_MOUNT` | `--mount PATH` |
| SSH fallback host | `ASSISTINATOR_DEPLOY_HOST` | `--host HOST` |
| SSH deployment path | `ASSISTINATOR_DEPLOY_PATH` | `--path PATH` |
| Printed public URL | `ASSISTINATOR_PUBLIC_URL` | `--url URL` |
| Build toolchain | `JAVA_HOME`, `ANDROID_HOME` / `ANDROID_SDK_ROOT` | — |

Example with a different download URL:

```bash
scripts/publish-apk.sh --url https://savigear.com:18091/wadsworth/opencode-debug.apk
```

## Install on the phone

Open `https://savigear.com:18091/wadsworth/opencode-debug.apk` in the phone's browser and
allow installing from the browser when Android asks. The debug package is
`ai.opencode.mobilecode.debug`, so it installs alongside a Play Store OpenCode build.

Once installed, fork debug builds check `version.json` once per app process and also have
**Settings › Check for Updates**. A newer `versionCode` shows an update prompt; the APK is
streamed to `cacheDir/updates/`, checked against the manifest size and SHA-256, then handed to
Android's installer through a FileProvider. Android still asks the user to confirm the install
and requires the "install unknown apps" permission; there is no silent install.

With a connected device, the local build can also be installed over adb:

```bash
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

## Debug signing and updates

Debug builds are signed with the workstation's Android debug key (normally
`~/.android/debug.keystore`). Any later APK published over the same installed app must be
signed with that **same debug key**, or Android will refuse the update and the app must be
uninstalled and reinstalled. Back up and protect the publishing machine's debug keystore,
and keep it out of git. Release-key signing is separate future work.

## Verify a published build

```bash
URL="https://savigear.com:18091/wadsworth/opencode-debug.apk"

# Headers: expect HTTP 200 and the APK content type/length.
curl -I "$URL"

# Published sidecar and actual downloaded hash.
curl -fsS "$URL.sha256"
tmp="$(mktemp)"
curl -fsS -o "$tmp" "$URL"
if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$tmp"
else
    shasum -a 256 "$tmp"
fi
rm -f "$tmp"

# Range request: expect HTTP 206 and Content-Range.
curl -fsS -r 0-3 -D - -o /dev/null "$URL" | head -n 10
```

The downloaded hash must match the `.sha256` sidecar. The range check should return
`206 Partial Content` with `Content-Range: bytes 0-3/...`, and the first bytes should be the
APK's ZIP header (`PK`). Also verify the update manifest:

```bash
curl -sS https://savigear.com:18091/wadsworth/version.json | python3 -m json.tool
```

Its `sizeBytes` and `sha256` must match the versioned APK it points to.

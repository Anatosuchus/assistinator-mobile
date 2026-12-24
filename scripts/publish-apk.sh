#!/usr/bin/env bash
# Build the Wadsworth debug APK and publish it with the in-app update manifest.
# Run scripts/publish-apk.sh --help for options.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
android_dir="$repo_root/android"
version_file="$android_dir/version.properties"
apk="$android_dir/app/build/outputs/apk/debug/app-debug.apk"
apk_name="opencode-debug.apk"
sha_name="$apk_name.sha256"
manifest_name="version.json"

mount="${ASSISTINATOR_DEPLOY_MOUNT:-/mnt/docker/assistinator}"
host="${ASSISTINATOR_DEPLOY_HOST:-zhar}"
remote_path="${ASSISTINATOR_DEPLOY_PATH:-/volume1/docker/assistinator}"
url="${ASSISTINATOR_PUBLIC_URL:-https://savigear.com:18091/wadsworth/opencode-debug.apk}"
build=1
dry_run=0
bump=1
keep=3
notes=""

usage() {
    cat <<'EOF'
Usage: scripts/publish-apk.sh [options]

Build the debug APK, bump android/version.properties, and publish:
  opencode-debug-<versionCode>.apk, opencode-debug.apk, its .sha256 sidecar,
  and version.json (the in-app update manifest).

Options:
  --dry-run          show the version/build/publish plan without changing anything
  --no-build         publish the existing APK at the current version.properties
  --no-bump          keep the current version.properties (no new version)
  --notes TEXT       release notes included in version.json
  --keep N           keep the newest N versioned APKs (default 3)
  --url URL          public latest-APK URL (default: ASSISTINATOR_PUBLIC_URL or
                     https://savigear.com:18091/wadsworth/opencode-debug.apk)
  --host HOST        SSH host for the fallback (default: ASSISTINATOR_DEPLOY_HOST or zhar)
  --path PATH        deployment path on the SSH host (default: ASSISTINATOR_DEPLOY_PATH
                     or /volume1/docker/assistinator)
  --mount PATH       local deployment mount (default: ASSISTINATOR_DEPLOY_MOUNT or
                     /mnt/docker/assistinator)
  -h, --help         show this help

Environment:
  JAVA_HOME                  JDK 17 installation (found automatically when unset)
  ANDROID_HOME, ANDROID_SDK_ROOT
                             Android SDK (or sdk.dir in android/local.properties)
  ASSISTINATOR_PUBLIC_URL    overrides the latest-APK URL (its directory hosts version.json)
  ASSISTINATOR_DEPLOY_MOUNT  local deployment mount; SSH is used when it is absent
  ASSISTINATOR_DEPLOY_HOST   SSH fallback host
  ASSISTINATOR_DEPLOY_PATH   SSH fallback deployment path

The local target is <mount>/data/downloads/wadsworth. The fallback is
<host>:<path>/data/downloads/wadsworth. See docs/wadsworth/PUBLISHING.md.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

say() {
    echo "==> $*"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) dry_run=1; shift ;;
        --no-build) build=0; shift ;;
        --no-bump) bump=0; shift ;;
        --notes)
            [ $# -ge 2 ] || die "--notes needs a value"
            notes="$2"
            shift 2
            ;;
        --keep)
            [ $# -ge 2 ] || die "--keep needs a value"
            keep="$2"
            shift 2
            ;;
        --url)
            [ $# -ge 2 ] || die "--url needs a value"
            url="$2"
            shift 2
            ;;
        --host)
            [ $# -ge 2 ] || die "--host needs a value"
            host="$2"
            shift 2
            ;;
        --path)
            [ $# -ge 2 ] || die "--path needs a value"
            remote_path="$2"
            shift 2
            ;;
        --mount)
            [ $# -ge 2 ] || die "--mount needs a value"
            mount="$2"
            shift 2
            ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
done

[ -n "$url" ] || die "the public URL cannot be empty"
url="${url%/}"
case "$keep" in
    ''|*[!0-9]*) die "--keep must be a positive integer" ;;
esac
[ "$keep" -ge 1 ] || die "--keep must be a positive integer"

# --no-build publishes the APK that was built at the current version.
if [ "$build" = 0 ]; then
    bump=0
fi

[ -f "$version_file" ] || die "$version_file is missing"

current_code="$(sed -n 's/^versionCode=//p' "$version_file" | tr -d '[:space:]')"
current_name="$(sed -n 's/^versionName=//p' "$version_file" | tr -d '[:space:]')"
[ -n "$current_code" ] || die "versionCode is missing from $version_file"
[ -n "$current_name" ] || die "versionName is missing from $version_file"

today="$(date -u +%Y%m%d)"
base_code=$((10#$today * 100))
if [ "$bump" = 1 ]; then
    if [ "$base_code" -gt "$current_code" ]; then
        version_code=$((base_code + 1))
    else
        version_code=$((current_code + 1))
    fi
    suffix=$((version_code % 100))
    version_name="${today:0:4}.${today:4:2}.${today:6:2}"
    [ "$suffix" -gt 1 ] && version_name="$version_name.$suffix"
else
    version_code="$current_code"
    version_name="$current_name"
fi

versioned_name="opencode-debug-${version_code}.apk"
url_dir="${url%/*}"
versioned_url="$url_dir/$versioned_name"
manifest_url="$url_dir/$manifest_name"

if [ -d "$mount" ]; then
    publish_mode="local"
    target_dir="$mount/data/downloads/wadsworth"
else
    publish_mode="ssh"
    remote_dir="${remote_path%/}/data/downloads/wadsworth"
fi

if [ "$dry_run" = 1 ]; then
    say "Dry run: no files changed, built, or uploaded"
    echo "  Version  $version_code ($version_name)$([ "$bump" = 1 ] && echo ' (would bump)' || echo '')"
    if [ "$build" = 1 ]; then
        echo "  Build    :app:assembleDebug"
    else
        echo "  Build    skipped (--no-build)"
    fi
    if [ "$publish_mode" = "local" ]; then
        echo "  Target   $target_dir (local mount)"
    else
        echo "  Target   $host:$remote_dir (SSH fallback)"
    fi
    echo "  Files    $versioned_name, $apk_name, $sha_name, $manifest_name"
    echo "  URL      $versioned_url"
    echo "  Manifest $manifest_url"
    exit 0
fi

if [ "$bump" = 1 ]; then
    tmp_version="$(mktemp "$android_dir/version.XXXXXX")"
    trap 'rm -f "$tmp_version"' EXIT
    awk -v code="$version_code" -v name="$version_name" '
        /^versionCode=/ { print "versionCode=" code; next }
        /^versionName=/ { print "versionName=" name; next }
        { print }
    ' "$version_file" > "$tmp_version"
    mv "$tmp_version" "$version_file"
    trap - EXIT
fi

find_java_home() {
    local candidate=""
    local version=""

    if [ -n "${JAVA_HOME:-}" ]; then
        candidate="$JAVA_HOME"
        if [ ! -x "$candidate/bin/java" ]; then
            echo "JAVA_HOME does not contain a JDK: $candidate" >&2
            return 1
        fi
    elif [ -x /usr/libexec/java_home ]; then
        candidate="$(/usr/libexec/java_home -v 17 2>/dev/null || true)"
    fi

    if [ -z "$candidate" ] && command -v java >/dev/null 2>&1; then
        candidate="$(java -XshowSettings:properties -version 2>&1 |
            sed -n 's/^[[:space:]]*java\.home = //p' | head -1)"
    fi

    if [ -z "$candidate" ]; then
        for path in /usr/lib/jvm/java-17-openjdk /usr/lib/jvm/java-17-openjdk-amd64; do
            if [ -x "$path/bin/java" ]; then
                candidate="$path"
                break
            fi
        done
    fi

    if [ -z "$candidate" ] || [ ! -x "$candidate/bin/java" ]; then
        echo "JDK 17 not found; set JAVA_HOME to a JDK 17 installation" >&2
        return 1
    fi

    version="$("$candidate/bin/java" -version 2>&1 |
        sed -n 's/.*version "\([^"]*\)".*/\1/p' | head -1)"
    case "$version" in
        17|17.*) ;;
        *)
            echo "JDK 17 is required (found ${version:-an unknown version} at $candidate)" >&2
            return 1
            ;;
    esac

    printf '%s\n' "$candidate"
}

if ! java_home="$(find_java_home)"; then
    exit 1
fi
export JAVA_HOME="$java_home"
export PATH="$JAVA_HOME/bin:$PATH"

sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$sdk" ] && [ -f "$android_dir/local.properties" ]; then
    sdk="$(sed -n 's/^sdk\.dir=//p' "$android_dir/local.properties" | head -1)"
fi
[ -n "$sdk" ] || die "Android SDK not found; set ANDROID_HOME or ANDROID_SDK_ROOT (or sdk.dir in android/local.properties)"
[ -d "$sdk" ] || die "Android SDK directory does not exist: $sdk"
export ANDROID_HOME="$sdk"
export ANDROID_SDK_ROOT="$sdk"

if [ "$build" = 1 ]; then
    say "Building debug APK $version_code ($version_name) with JDK $JAVA_HOME"
    (cd "$android_dir" && ./gradlew :app:assembleDebug \
        "-Popencode.versionCode=$version_code" \
        "-Popencode.versionName=$version_name" \
        --console=plain)
else
    say "Using existing debug APK at version $version_code (--no-build)"
fi

[ -f "$apk" ] || die "APK not found at $apk; run without --no-build to build it"

apksigner=""
if [ -d "$sdk/build-tools" ]; then
    apksigner="$(ls -1d "$sdk"/build-tools/*/apksigner 2>/dev/null | sort | tail -1 || true)"
fi
if [ -n "$apksigner" ] && [ -x "$apksigner" ]; then
    "$apksigner" verify "$apk" >/dev/null || die "apksigner verification failed for $apk"
    say "APK signature verified"
else
    say "Warning: apksigner not found under $sdk/build-tools; skipping signature check"
fi

if command -v sha256sum >/dev/null 2>&1; then
    sha="$(sha256sum "$apk" | awk '{print $1}')"
elif command -v shasum >/dev/null 2>&1; then
    sha="$(shasum -a 256 "$apk" | awk '{print $1}')"
else
    die "no SHA-256 tool found (need sha256sum or shasum)"
fi
sha="$(printf '%s' "$sha" | tr '[:upper:]' '[:lower:]')"
case "$sha" in
    *[!0-9a-f]*) die "could not compute a lowercase SHA-256 hash" ;;
esac
[ "${#sha}" -eq 64 ] || die "could not compute a 64-character SHA-256 hash"
size="$(wc -c < "$apk" | tr -d '[:space:]')"

src_sha="$(mktemp "${TMPDIR:-/tmp}/opencode-debug-sha.XXXXXX")"
src_manifest="$(mktemp "${TMPDIR:-/tmp}/opencode-debug-version.XXXXXX.json")"
local_tmp_versioned=""
local_tmp_friendly=""
local_tmp_sha=""
local_tmp_manifest=""
remote_tmp_versioned=""
remote_tmp_friendly=""
remote_tmp_sha=""
remote_tmp_manifest=""

cleanup() {
    for path in "$src_sha" "$src_manifest" \
        "$local_tmp_versioned" "$local_tmp_friendly" "$local_tmp_sha" "$local_tmp_manifest"; do
        if [ -n "$path" ]; then
            rm -f "$path"
        fi
    done
    if [ -n "$remote_tmp_versioned" ]; then
        ssh "$host" "rm -f '$remote_tmp_versioned' '$remote_tmp_friendly' '$remote_tmp_sha' '$remote_tmp_manifest'" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

printf '%s  %s\n' "$sha" "$apk_name" > "$src_sha"
python3 - "$src_manifest" "$version_code" "$version_name" "$versioned_url" "$versioned_name" "$sha" "$size" "$notes" <<'PY'
import json
import sys
from datetime import datetime, timezone

path, code, name, url, file_name, digest, size, notes = sys.argv[1:9]
with open(path, "w", encoding="utf-8") as handle:
    json.dump(
        {
            "versionCode": int(code),
            "versionName": name,
            "url": url,
            "file": file_name,
            "sha256": digest,
            "sizeBytes": int(size),
            "notes": notes,
            "publishedAt": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
        },
        handle,
        indent=2,
    )
    handle.write("\n")
PY

if [ "$publish_mode" = "local" ]; then
    say "Publishing to $target_dir"
    mkdir -p "$target_dir"
    local_tmp_versioned="$target_dir/$versioned_name.tmp.$$"
    cp "$apk" "$local_tmp_versioned"
    chmod 644 "$local_tmp_versioned"
    mv -f "$local_tmp_versioned" "$target_dir/$versioned_name"
    local_tmp_versioned=""
    local_tmp_friendly="$target_dir/$apk_name.tmp.$$"
    cp "$apk" "$local_tmp_friendly"
    chmod 644 "$local_tmp_friendly"
    mv -f "$local_tmp_friendly" "$target_dir/$apk_name"
    local_tmp_friendly=""
    local_tmp_sha="$target_dir/$sha_name.tmp.$$"
    cp "$src_sha" "$local_tmp_sha"
    chmod 644 "$local_tmp_sha"
    mv -f "$local_tmp_sha" "$target_dir/$sha_name"
    local_tmp_sha=""
    local_tmp_manifest="$target_dir/$manifest_name.tmp.$$"
    cp "$src_manifest" "$local_tmp_manifest"
    chmod 644 "$local_tmp_manifest"
    mv -f "$local_tmp_manifest" "$target_dir/$manifest_name"
    local_tmp_manifest=""
    # Keep only the newest versioned APKs after the manifest is live.
    old_files="$(ls -1t "$target_dir"/opencode-debug-[0-9]*.apk 2>/dev/null | tail -n +$((keep + 1)) || true)"
    for old in $old_files; do
        rm -f "$old"
    done
else
    say "Publishing to $host:$remote_dir over SSH"
    ssh "$host" "mkdir -p '$remote_dir'"
    remote_tmp_versioned="$remote_dir/$versioned_name.tmp.$$"
    remote_tmp_friendly="$remote_dir/$apk_name.tmp.$$"
    remote_tmp_sha="$remote_dir/$sha_name.tmp.$$"
    remote_tmp_manifest="$remote_dir/$manifest_name.tmp.$$"
    upload() {
        ssh "$host" "cat > '$1'" < "$2"
    }
    upload "$remote_tmp_versioned" "$apk"
    ssh "$host" "chmod 644 '$remote_tmp_versioned' && mv -f '$remote_tmp_versioned' '$remote_dir/$versioned_name'"
    upload "$remote_tmp_friendly" "$apk"
    ssh "$host" "chmod 644 '$remote_tmp_friendly' && mv -f '$remote_tmp_friendly' '$remote_dir/$apk_name'"
    upload "$remote_tmp_sha" "$src_sha"
    ssh "$host" "chmod 644 '$remote_tmp_sha' && mv -f '$remote_tmp_sha' '$remote_dir/$sha_name'"
    # Manifest last: a client must never see a version before its APK exists.
    upload "$remote_tmp_manifest" "$src_manifest"
    ssh "$host" "chmod 644 '$remote_tmp_manifest' && mv -f '$remote_tmp_manifest' '$remote_dir/$manifest_name'"
    remote_tmp_versioned=""
    remote_tmp_friendly=""
    remote_tmp_sha=""
    remote_tmp_manifest=""
    ssh "$host" "cd '$remote_dir' && ls -1t opencode-debug-[0-9]*.apk 2>/dev/null | tail -n +$((keep + 1)) | while read -r f; do rm -f \"\$f\"; done"
fi

say "Published $version_name ($version_code)"
echo "  URL      $versioned_url"
echo "  Latest   $url"
echo "  Manifest $manifest_url"
echo "  SHA-256  $sha"
echo "  Size     $size bytes"
echo "  Install  adb install -r \"$apk\""
if [ "$bump" = 1 ]; then
    echo
    echo "Commit android/version.properties ($version_code)."
fi

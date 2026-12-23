#!/usr/bin/env bash
# Build the Wadsworth debug APK and publish it to the Assistinator download directory.
# Run scripts/publish-apk.sh --help for options.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
android_dir="$repo_root/android"
apk="$android_dir/app/build/outputs/apk/debug/app-debug.apk"
apk_name="opencode-debug.apk"
sha_name="$apk_name.sha256"

mount="${ASSISTINATOR_DEPLOY_MOUNT:-/mnt/docker/assistinator}"
host="${ASSISTINATOR_DEPLOY_HOST:-zhar}"
remote_path="${ASSISTINATOR_DEPLOY_PATH:-/volume1/docker/assistinator}"
url="${ASSISTINATOR_PUBLIC_URL:-https://savigear.com:18091/wadsworth/opencode-debug.apk}"
build=1
dry_run=0

usage() {
    cat <<'EOF'
Usage: scripts/publish-apk.sh [options]

Build the debug APK and publish opencode-debug.apk plus its .sha256 sidecar.

Options:
  --dry-run          show the build/publish target without building or uploading
  --no-build         publish the existing debug APK instead of building first
  --url URL          public URL to print (default: ASSISTINATOR_PUBLIC_URL or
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
  ASSISTINATOR_PUBLIC_URL    overrides the printed download URL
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

if [ -d "$mount" ]; then
    publish_mode="local"
    target_dir="$mount/data/downloads/wadsworth"
else
    publish_mode="ssh"
    remote_dir="${remote_path%/}/data/downloads/wadsworth"
fi

if [ "$dry_run" = 1 ]; then
    say "Dry run: no build or upload"
    if [ "$build" = 1 ]; then
        echo "  Build    :app:assembleDebug"
    else
        echo "  Build    skipped (--no-build)"
    fi
    echo "  APK      $apk"
    if [ "$publish_mode" = "local" ]; then
        echo "  Target   $target_dir (local mount)"
    else
        echo "  Target   $host:$remote_dir (SSH fallback)"
    fi
    echo "  Files    $apk_name, $sha_name"
    echo "  URL      $url"
    exit 0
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
    say "Building debug APK with JDK $JAVA_HOME"
    (cd "$android_dir" && ./gradlew :app:assembleDebug --console=plain)
else
    say "Using existing debug APK (--no-build)"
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
local_tmp_apk=""
local_tmp_sha=""
remote_tmp_apk=""
remote_tmp_sha=""

cleanup() {
    if [ -n "$src_sha" ]; then
        rm -f "$src_sha"
    fi
    if [ -n "$local_tmp_apk" ]; then
        rm -f "$local_tmp_apk"
    fi
    if [ -n "$local_tmp_sha" ]; then
        rm -f "$local_tmp_sha"
    fi
    if [ -n "$remote_tmp_apk" ]; then
        ssh "$host" "rm -f '$remote_tmp_apk' '$remote_tmp_sha'" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

printf '%s  %s\n' "$sha" "$apk_name" > "$src_sha"

if [ "$publish_mode" = "local" ]; then
    say "Publishing to $target_dir"
    mkdir -p "$target_dir"
    local_tmp_apk="$target_dir/$apk_name.tmp.$$"
    local_tmp_sha="$target_dir/$sha_name.tmp.$$"
    cp "$apk" "$local_tmp_apk"
    chmod 644 "$local_tmp_apk"
    mv -f "$local_tmp_apk" "$target_dir/$apk_name"
    cp "$src_sha" "$local_tmp_sha"
    chmod 644 "$local_tmp_sha"
    mv -f "$local_tmp_sha" "$target_dir/$sha_name"
    local_tmp_apk=""
    local_tmp_sha=""
else
    say "Publishing to $host:$remote_dir over SSH"
    ssh "$host" "mkdir -p '$remote_dir'"
    remote_tmp_apk="$remote_dir/$apk_name.tmp.$$"
    remote_tmp_sha="$remote_dir/$sha_name.tmp.$$"
    upload() {
        ssh "$host" "cat > '$1'" < "$2"
    }
    upload "$remote_tmp_apk" "$apk"
    ssh "$host" "chmod 644 '$remote_tmp_apk' && mv -f '$remote_tmp_apk' '$remote_dir/$apk_name'"
    upload "$remote_tmp_sha" "$src_sha"
    ssh "$host" "chmod 644 '$remote_tmp_sha' && mv -f '$remote_tmp_sha' '$remote_dir/$sha_name'"
    remote_tmp_apk=""
    remote_tmp_sha=""
fi

say "Published $apk_name"
echo "  URL      $url"
echo "  SHA-256  $sha"
echo "  Size     $size bytes"
echo "  Install  adb install -r \"$apk\""

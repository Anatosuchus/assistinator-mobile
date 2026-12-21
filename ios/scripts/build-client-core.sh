#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$IOS_DIR/.." && pwd)"
DEFAULT_CLIENT_CORE_DIR="$(cd "$REPO_ROOT/.." && pwd)/client-core-rs"
PINNED_COMMIT="72eacd3bbc7b33b8520b584ebe70364c0f774835"
CLIENT_CORE_REPO_URL="${CLIENT_CORE_RS_URL:-git@github.com:anomalyco/client-core-rs.git}"

BUILD_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dev)
      BUILD_ARGS+=("--dev")
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--dev]"
      echo "  --dev   Build with the faster mobile-dev profile instead of mobile"
      echo ""
      echo "Environment:"
      echo "  CLIENT_CORE_RS_DIR  Path to anomalyco/client-core-rs checkout"
      echo "                      (default: $DEFAULT_CLIENT_CORE_DIR; cloned at $PINNED_COMMIT if absent)"
      echo "  ALLOW_UNPINNED_CLIENT_CORE=1"
      echo "                      Allow building a checkout whose HEAD is not $PINNED_COMMIT"
      echo "                      or that has uncommitted changes (skips the pin/clean checks)"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

CLIENT_CORE_DIR="${CLIENT_CORE_RS_DIR:-$DEFAULT_CLIENT_CORE_DIR}"
ALLOW_UNPINNED_CLIENT_CORE="${ALLOW_UNPINNED_CLIENT_CORE:-0}"

if [[ ! -d "$CLIENT_CORE_DIR" ]]; then
  echo "==> Cloning anomalyco/client-core-rs ($PINNED_COMMIT) into $CLIENT_CORE_DIR"
  git clone --no-checkout "$CLIENT_CORE_REPO_URL" "$CLIENT_CORE_DIR"
  git -C "$CLIENT_CORE_DIR" fetch --depth=1 origin "$PINNED_COMMIT" || true
  git -C "$CLIENT_CORE_DIR" checkout "$PINNED_COMMIT"
fi

if [[ "$ALLOW_UNPINNED_CLIENT_CORE" != "1" ]]; then
  if ! actual_commit="$(git -C "$CLIENT_CORE_DIR" rev-parse --verify HEAD 2>/dev/null)"; then
    echo "Error: $CLIENT_CORE_DIR is not a git checkout with a HEAD commit" >&2
    exit 1
  fi
  if [[ "$actual_commit" != "$PINNED_COMMIT" ]]; then
    echo "Error: client-core-rs checkout at $CLIENT_CORE_DIR is at $actual_commit, expected pinned $PINNED_COMMIT" >&2
    echo "       Check out $PINNED_COMMIT or set ALLOW_UNPINNED_CLIENT_CORE=1 to build this checkout anyway." >&2
    exit 1
  fi
  if [[ -n "$(git -C "$CLIENT_CORE_DIR" status --porcelain)" ]]; then
    echo "Error: client-core-rs checkout at $CLIENT_CORE_DIR has uncommitted changes:" >&2
    git -C "$CLIENT_CORE_DIR" status --short >&2
    echo "       Commit or stash them, or set ALLOW_UNPINNED_CLIENT_CORE=1 to build dirty sources anyway." >&2
    exit 1
  fi
else
  echo "==> ALLOW_UNPINNED_CLIENT_CORE=1: skipping pinned-commit and clean-tree checks for $CLIENT_CORE_DIR (HEAD $(git -C "$CLIENT_CORE_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown))"
fi

BUILD_HELPER="$CLIENT_CORE_DIR/scripts/build-ios-xcframework.sh"
if [[ ! -x "$BUILD_HELPER" ]]; then
  echo "Error: build script not found or not executable at $BUILD_HELPER" >&2
  exit 1
fi

echo "==> Building opencode_core.xcframework from $CLIENT_CORE_DIR"
(cd "$CLIENT_CORE_DIR" && "$BUILD_HELPER" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"})

SRC_XCFRAMEWORK="$CLIENT_CORE_DIR/target/ios/opencode_core.xcframework"
DST_DIR="$IOS_DIR/Vendor/OpenCodeCore"
DST_XCFRAMEWORK="$DST_DIR/opencode_core.xcframework"

if [[ ! -d "$SRC_XCFRAMEWORK" ]]; then
  echo "Error: expected XCFramework not found at $SRC_XCFRAMEWORK" >&2
  exit 1
fi

mkdir -p "$DST_DIR"
rm -rf "$DST_XCFRAMEWORK"
cp -R "$SRC_XCFRAMEWORK" "$DST_XCFRAMEWORK"

# Xcode's ProcessXCFramework flattens each static XCFramework's Headers/ into
# the shared build-products include/ directory. RuneKit also ships a
# top-level module.modulemap, so nest this framework's header and module map
# under OpenCodeCoreFFI/ to keep both frameworks linkable in the app target.
for slice in "$DST_XCFRAMEWORK"/*; do
  headers="$slice/Headers"
  [[ -d "$headers" ]] || continue
  mkdir -p "$headers/OpenCodeCoreFFI"
  [[ ! -f "$headers/module.modulemap" ]] || mv "$headers/module.modulemap" "$headers/OpenCodeCoreFFI/module.modulemap"
  [[ ! -f "$headers/opencode_core.h" ]] || mv "$headers/opencode_core.h" "$headers/OpenCodeCoreFFI/opencode_core.h"
done

echo "==> Copied XCFramework to $DST_XCFRAMEWORK"

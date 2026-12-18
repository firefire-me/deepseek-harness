#!/usr/bin/env bash
# Build the macOS Computer Use native helper with Swift 5 language mode.
#
# Why this exists: on macOS 26 / Swift 6.2+ the package's Swift 6 code fails
# with SendingRisksDataRace errors. Forcing -swift-version 5 compiles it.
# This script temporarily injects the flag into native/build_app.py, builds the
# signed dev helper, then ALWAYS restores build_app.py so the repo stays clean.
#
# Usage: build-cua-helper.sh [arch]   (arch defaults to arm64; also x86_64)
set -euo pipefail

ARCH="${1:-arm64}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
PKG_DIR="$REPO_ROOT/packages/computer-use/cua-macos"
BUILD_APP="$PKG_DIR/native/build_app.py"

if [ ! -f "$BUILD_APP" ]; then
  echo "ERROR: build_app.py not found at $BUILD_APP" >&2
  exit 1
fi

# Preflight: require the Apple toolchain the native build depends on.
for tool in xcrun swift node; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "ERROR: required tool '$tool' is not on PATH" >&2
    exit 1
  fi
done

BACKUP="$(mktemp)"
cp "$BUILD_APP" "$BACKUP"
restore() { cp "$BACKUP" "$BUILD_APP"; rm -f "$BACKUP"; }
trap restore EXIT

# Inject the Swift 5 language-mode flags into the single swift build invocation.
python3 - "$BUILD_APP" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
old = '"--product", "dsh-cua-native", "--arch", args.arch], check=True)'
new = ('"--product", "dsh-cua-native", "--arch", args.arch,\n'
       '                    "-Xswiftc", "-swift-version", "-Xswiftc", "5"], check=True)')
if text.count(old) != 1:
    raise SystemExit("ERROR: expected exactly one swift build anchor in build_app.py; aborting without changes")
path.write_text(text.replace(old, new))
PY

cd "$PKG_DIR"
# dev variant gives the helper its own bundle id (DSH Computer Use Dev.app),
# matching how the source checkout activates it.
xcrun python3 native/build_app.py --variant dev --arch "$ARCH"

# Verify the receipt and print the resolved executable path.
RECEIPT_DIR="$PKG_DIR/native/bin/darwin-$ARCH"
BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print :bundle' "$RECEIPT_DIR/current.json" 2>/dev/null)"
HELPER="$RECEIPT_DIR/$BUNDLE/DSH Computer Use Dev.app/Contents/MacOS/dsh-cua-native"
if [ ! -x "$HELPER" ]; then
  echo "ERROR: build reported success but helper is missing or not executable: $HELPER" >&2
  exit 1
fi
echo
echo "BUILD_OK"
echo "helperPath: $HELPER"

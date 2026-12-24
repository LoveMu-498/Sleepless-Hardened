#!/usr/bin/env bash
# Assemble a local ad-hoc signed app without installing or launching it.
# Requires full Xcode with the macOS 26 SDK or later.

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="Sleepless"
# macOS arm64 target. Sleepless is verified on macOS 26 (Tahoe) / Apple Silicon.
# Override with a macOS target triple if needed.
TARGET="${TARGET:-arm64-apple-macos26.0}"

DEST="${1:-$REPO/build}"

APP="$DEST/$APP_NAME.app"
mkdir -p "$DEST"
LOCK="$DEST/.sleepless-build-lock"
mkdir "$LOCK" || { echo "Sleepless build already in progress at $DEST" >&2; exit 1; }
STAGING=""
cleanup() {
    if [ -n "$STAGING" ]; then
        if [ -e "$STAGING/previous.app" ] && [ ! -e "$APP" ]; then
            mv "$STAGING/previous.app" "$APP" || return
        fi
        rm -rf -- "$STAGING"
    fi
    rmdir "$LOCK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
STAGING="$(mktemp -d "$DEST/.bundle-XXXXXXXX")"
CANDIDATE="$STAGING/$APP_NAME.app"
CONTENTS="$CANDIDATE/Contents"

echo "==> Building $APP_NAME.app"
echo "    repo:   $REPO"
echo "    dest:   $DEST"
echo "    target: $TARGET"

if ! xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    echo "error: select a full Xcode installation with the macOS 26 SDK or later" >&2
    exit 1
fi

# Build the executable and the pinned dependency with localized resources.
echo "==> Compiling Sleepless and KeyboardShortcuts"
SWIFT_BUILD_DIR="$REPO/build/swiftpm/$TARGET"
SWIFT_BUILD=(xcrun swift build --package-path "$REPO" --scratch-path "$SWIFT_BUILD_DIR"
             --build-system swiftbuild --configuration release --triple "$TARGET"
             --only-use-versions-from-resolved-file)
"${SWIFT_BUILD[@]}"
PRODUCTS="$("${SWIFT_BUILD[@]}" --show-bin-path)"

# Assemble the bundle and generate the App Intents registry before signing.
echo "==> Assembling bundle"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$REPO/Info.plist" "$CONTENTS/Info.plist"
cp "$PRODUCTS/$APP_NAME" "$CONTENTS/MacOS/$APP_NAME"
mkdir "$CONTENTS/Resources/Sounds"
cp "$REPO/assets/Sounds/End.wav" "$CONTENTS/Resources/Sounds/"
cp "$REPO/LICENSE" "$CONTENTS/Resources/Sleepless-LICENSE.txt"
ditto "$PRODUCTS/KeyboardShortcuts_KeyboardShortcuts.bundle" \
      "$CONTENTS/Resources/KeyboardShortcuts_KeyboardShortcuts.bundle"
cmp "$REPO/KeyboardShortcuts-LICENSE.txt" "$SWIFT_BUILD_DIR/checkouts/KeyboardShortcuts/license"
cp "$REPO/KeyboardShortcuts-LICENSE.txt" "$CONTENTS/Resources/KeyboardShortcuts-LICENSE.txt"

printf '%s\n' "$REPO/PowerIntents.swift" > "$STAGING/intent-sources"
find "$SWIFT_BUILD_DIR/out/Intermediates.noindex/Sleepless.build/Release" \
    -type f -name '*.swiftconstvalues' > "$STAGING/intent-constants"
test -s "$STAGING/intent-constants"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TOOLCHAIN="$(dirname "$(dirname "$(xcrun --find swiftc)")")"
XCODE_BUILD="$(xcodebuild -version | awk '/^Build version / { print $3 }')"
xcrun appintentsmetadataprocessor --output "$CONTENTS/Resources" \
    --toolchain-dir "$TOOLCHAIN" --module-name "$APP_NAME" --sdk-root "$SDK" \
    --xcode-version "$XCODE_BUILD" --platform-family macOS --deployment-target "${TARGET##*macos}" \
    --target-triple "$TARGET" --source-file-list "$STAGING/intent-sources" \
    --swift-const-vals-list "$STAGING/intent-constants" \
    --bundle-identifier "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$CONTENTS/Info.plist")" \
    --binary-file "$CONTENTS/MacOS/$APP_NAME"
test -s "$CONTENTS/Resources/Metadata.appintents/extract.actionsdata"
# Hardened build: never ship a mutable script that the GUI could execute as root.

# Sign the bundle ad-hoc for local use.
echo "==> Signing"
codesign --force --deep --sign - "$CANDIDATE"
codesign --verify --deep --strict "$CANDIDATE"
if [ -e "$APP" ]; then mv "$APP" "$STAGING/previous.app"; fi
mv "$CANDIDATE" "$APP"

echo ""
echo "✅ Built $APP"
echo "   Launch it:  open \"$APP\""
echo "   Clamshell keep-awake uses the externally installed, pmset-only sudoers grant."

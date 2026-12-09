#!/bin/bash
# Builds Aiguillage.app (menu-bar agent + embedded daemon) and a drag-to-install .dmg.
#
# Environment:
#   AIGUILLAGE_SIGN_IDENTITY  code signing identity, e.g. "Developer ID Application: Jane Doe (TEAMID)"
#                             or its SHA-1 from `security find-identity -v -p codesigning`.
#                             Default: "-", an ad-hoc signature, which needs no Apple Developer
#                             account; Gatekeeper then blocks the first launch until the user allows
#                             it (the steps are in the README.txt placed in the DMG). With an
#                             identity, the daemon and the app get the hardened runtime and a secure
#                             timestamp, which notarization requires, and the DMG is signed too.
#   AIGUILLAGE_NOTARIZE       "1" to have Apple notarize the app, then the DMG, and staple both.
#                             Needs an identity and the credentials scripts/notarize.sh reads.
set -euo pipefail

IDENTITY="${AIGUILLAGE_SIGN_IDENTITY:--}"
NOTARIZE="${AIGUILLAGE_NOTARIZE:-0}"
if [ "$NOTARIZE" = 1 ] && [ "$IDENTITY" = "-" ]; then
  echo "AIGUILLAGE_NOTARIZE=1 needs AIGUILLAGE_SIGN_IDENTITY: Apple does not notarize an ad-hoc signature" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Aiguillage"
BUNDLE_ID="com.qdequelen.aiguillage"
VERSION="$(git -C "$ROOT" describe --tags --always 2>/dev/null || echo 0.1.0)"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"

DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
DMG="$DIST/$APP_NAME.dmg"

# Universal (Apple silicon + Intel) when the toolchain can do it, else this Mac's architecture.
# The products' location depends on the SwiftPM version and on these flags, so ask for it.
ARCH_FLAGS=(--arch arm64 --arch x86_64)
echo "==> swift build -c release ${ARCH_FLAGS[*]}"
if ! swift build -c release "${ARCH_FLAGS[@]}" >/dev/null 2>&1; then
  echo "    universal build not available with this toolchain: building for $(uname -m) only"
  ARCH_FLAGS=()
  swift build -c release >/dev/null
fi
BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"
[ -x "$BIN_DIR/aiguillage" ] || { echo "missing daemon binary"; exit 1; }
[ -x "$BIN_DIR/aiguillage-menubar" ] || { echo "missing menubar binary"; exit 1; }

echo "==> assembling $APP_NAME.app ($VERSION, build $BUILD, $(lipo -archs "$BIN_DIR/aiguillage-menubar"))"
rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Menu-bar app is the bundle executable; the daemon sits next to it (resolveDaemonBinary()
# looks for a sibling named "aiguillage"). The executable is named "AiguillageAgent" — NOT
# "Aiguillage" — because the filesystem is case-insensitive, so "Aiguillage" and "aiguillage"
# would be the same file and one binary would clobber the other.
EXE="${APP_NAME}Agent"
cp "$BIN_DIR/aiguillage-menubar" "$APP/Contents/MacOS/$EXE"
cp "$BIN_DIR/aiguillage"         "$APP/Contents/MacOS/aiguillage"
chmod +x "$APP/Contents/MacOS/$EXE" "$APP/Contents/MacOS/aiguillage"

# Icon: drawn at every size iconutil expects, then packed to .icns. The renderer is compiled with
# the menu-bar glyph so that both show the same switch.
echo "==> icon"
ICONSET="$DIST/AppIcon.iconset"
rm -rf "$ICONSET"
swiftc -parse-as-library "$ROOT/scripts/appicon.swift" \
  "$ROOT/Sources/aiguillage-menubar/SwitchGlyph.swift" -o "$DIST/appicon"
"$DIST/appicon" "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>${APP_NAME}Agent</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Aiguillage</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

# Signatures, inside out: the daemon, then the app. A failure stops the build: on Apple silicon a
# binary with a missing or broken signature is killed at launch, and the in-app updater refuses a
# bundle that does not verify.
SIGN=(codesign --force --sign "$IDENTITY")
if [ "$IDENTITY" = "-" ]; then
  echo "==> ad-hoc codesign"
else
  echo "==> codesign ($IDENTITY)"
  SIGN+=(--timestamp --options runtime)
fi
"${SIGN[@]}" --identifier "$BUNDLE_ID.daemon" "$APP/Contents/MacOS/aiguillage"
"${SIGN[@]}" "$APP"
codesign --verify --deep --strict "$APP"

# Before the DMG is built, so that it takes the stapled app: the app then opens offline too.
if [ "$NOTARIZE" = 1 ]; then
  bash "$ROOT/scripts/notarize.sh" "$APP"
fi

# An ad-hoc signed app is blocked by Gatekeeper on first launch; one signed with a Developer ID and
# notarized opens like any other app.
if [ "$IDENTITY" = "-" ]; then
  FIRST_LAUNCH='2. First launch, once only. This build is not signed by Apple, so macOS refuses
   to open it until you allow it:
   - macOS 15 and later: double-click the app and dismiss the warning. Then
     open System Settings > Privacy & Security, scroll down to the message
     saying Aiguillage was blocked, click "Open Anyway" and confirm.
   - macOS 14: right-click the app > Open, then "Open" in the dialog.'
else
  FIRST_LAUNCH='2. Open Aiguillage from Applications.'
fi

echo "==> building $APP_NAME.dmg"
STAGE="$DIST/dmg"
mkdir -p "$STAGE"
# ditto keeps the code signature, the stapled ticket and extended attributes.
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/README.txt" <<TXT
Installing Aiguillage
=====================
Requires macOS 14 or later.

1. Drag Aiguillage.app into the Applications folder (next to this file).
$FIRST_LAUNCH
3. The icon (a railway switch) appears in the menu bar, top right.
4. "Start the daemon…" asks for the admin password (network routing requires
   root). The daemon then runs in the background.

Tip: to avoid the password at every startup, you can install the daemon as a
launchd service — see the README.
TXT

rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE" "$ICONSET" "$DIST/appicon"
if [ "$IDENTITY" != "-" ]; then
  codesign --force --sign "$IDENTITY" --timestamp "$DMG"
fi
if [ "$NOTARIZE" = 1 ]; then
  bash "$ROOT/scripts/notarize.sh" "$DMG"
fi

echo
echo "OK -> $DMG"
ls -lh "$DMG" | awk '{print $5, $NF}'

#!/usr/bin/env bash
# Build, optionally Developer-ID sign + Apple-notarize, and package HoloDisc for macOS:
#   - HoloDisc-<ver>-macOS-<arch>.pkg  (double-click native macOS installer → /Applications + auto-launch)
#   - HoloDisc-<ver>-macOS-<arch>.dmg  (double-click Install HoloDisc.app DMG with custom Retina layout)
#   - HoloDisc-<ver>-macOS-<arch>.zip  (direct archive for CLI / Homebrew / fallback)
#   - HoloDisc-macOS.dmg               (stable latest-release download alias)
#   - SHA256SUMS.txt
#
# <arch> is "universal" (arm64 + x86_64, the default) so one download runs natively on Apple
# silicon and Intel Macs. Set HOLODISC_ARCHS=arm64 (or x86_64) for a single-architecture build.
#
# Usage:
#   ./script/release.sh                          (auto-detects Developer ID + holodisc-notary profile if installed)
#   HOLODISC_SKIP_SIGN=1 ./script/release.sh     (unsigned/ad-hoc local package)
#   HOLODISC_SKIP_NOTARIZE=1 ./script/release.sh (Developer ID sign only, skip Apple Notary submission)
#   DEVELOPER_ID_APP="Developer ID Application: Name (TEAMID)" \
#     DEVELOPER_ID_INSTALLER="Developer ID Installer: Name (TEAMID)" \
#     NOTARY_PROFILE="holodisc-notary" \
#     ./script/release.sh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/HoloDisc.app"
WORK_DIR="$(mktemp -d /tmp/holodisc-release.XXXXXX)"
cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT

if [ -z "${DEVELOPER_ID_APP:-}" ] && [ "${HOLODISC_SKIP_SIGN:-0}" != "1" ]; then
  DEVELOPER_ID_APP="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/{print $2; exit}' || true)"
fi
if [ -z "${DEVELOPER_ID_INSTALLER:-}" ] && [ "${HOLODISC_SKIP_SIGN:-0}" != "1" ]; then
  DEVELOPER_ID_INSTALLER="$(security find-identity -v -p basic 2>/dev/null | awk -F'"' '/Developer ID Installer:/{print $2; exit}' || true)"
fi
if [ -z "${NOTARY_PROFILE:-}" ] && [ -n "${DEVELOPER_ID_APP:-}" ] && [ "${HOLODISC_SKIP_NOTARIZE:-0}" != "1" ]; then
  if security find-generic-password -a "com.apple.gke.notary.tool.saved-creds.holodisc-notary" >/dev/null 2>&1; then
    NOTARY_PROFILE="holodisc-notary"
  fi
fi

# Architectures: Universal by default. ARCH names the artifacts; HOST_ARCHS feeds the
# distribution.xml hostArchitectures attribute, which accepts only real architecture names
# ("x86_64 arm64"), never "universal".
case "${HOLODISC_ARCHS:-universal}" in
  universal|"arm64 x86_64"|"x86_64 arm64"|arm64,x86_64|x86_64,arm64)
    ARCH="universal"; HOST_ARCHS="x86_64 arm64"; RELEASE_ARCHS=(arm64 x86_64) ;;
  arm64) ARCH="arm64"; HOST_ARCHS="arm64"; RELEASE_ARCHS=(arm64) ;;
  x86_64) ARCH="x86_64"; HOST_ARCHS="x86_64"; RELEASE_ARCHS=(x86_64) ;;
  *) echo "✗ Unsupported HOLODISC_ARCHS='${HOLODISC_ARCHS}' (use universal, arm64 or x86_64)" >&2; exit 2 ;;
esac
SWIFTPM_ARCH_ARGS=()
for a in "${RELEASE_ARCHS[@]}"; do SWIFTPM_ARCH_ARGS+=(--arch "$a"); done

# Fail unless the binary contains every architecture in RELEASE_ARCHS.
assert_release_archs() {
  local binary="$1" found a
  found="$(lipo -archs "$binary" 2>/dev/null || true)"
  for a in "${RELEASE_ARCHS[@]}"; do
    if [[ " $found " != *" $a "* ]]; then
      echo "✗ $binary has architectures '$found'; expected ${RELEASE_ARCHS[*]}" >&2
      exit 1
    fi
  done
  echo "✓ $(basename "$binary"): $found"
}

echo "▸ Building Release HoloDisc.app ($ARCH: ${RELEASE_ARCHS[*]})"
if [ -z "${DEVELOPER_ID_APP:-}" ]; then
  # Public GitHub DMGs without Developer ID must remain ad-hoc signed rather than
  # embedding a personal Apple Development provisioning profile (which AMFI blocks on other Macs).
  HOLODISC_SIGN_IDENTITY="-" HOLODISC_ARCHS="${RELEASE_ARCHS[*]}" "$ROOT_DIR/script/build_and_run.sh" --build-only --release
else
  HOLODISC_REQUIRE_LIVE_ACTIVITY=1 HOLODISC_SIGN_IDENTITY="$DEVELOPER_ID_APP" HOLODISC_ARCHS="${RELEASE_ARCHS[*]}" "$ROOT_DIR/script/build_and_run.sh" --build-only --release
fi

assert_release_archs "$APP_BUNDLE/Contents/MacOS/HoloDisc"
assert_release_archs "$APP_BUNDLE/Contents/MacOS/holodisc-mcp"
if [ -n "${DEVELOPER_ID_APP:-}" ] && [ "$ARCH" != x86_64 ]; then
  source "$ROOT_DIR/script/live_activity.sh"
  verify_live_activity "$APP_BUNDLE"
fi

VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$APP_BUNDLE/Contents/Info.plist")"
PKG_NAME="HoloDisc-${VERSION}-macOS-${ARCH}.pkg"
DMG_NAME="HoloDisc-${VERSION}-macOS-${ARCH}.dmg"
DMG_ALIAS_NAME="HoloDisc-macOS.dmg"
ZIP_NAME="HoloDisc-${VERSION}-macOS-${ARCH}.zip"
PKG_PATH="$DIST_DIR/$PKG_NAME"
DMG_PATH="$DIST_DIR/$DMG_NAME"
DMG_ALIAS_PATH="$DIST_DIR/$DMG_ALIAS_NAME"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"

has_dev_id_runtime_sig() {
  local target="$1"
  local info
  info="$(codesign -dvv "$target" 2>&1 || true)"
  [[ "$info" == *"Authority=$DEVELOPER_ID_APP"* ]] \
    && [[ "$info" == *"(runtime)"* ]] \
    && [[ "$info" == *"Timestamp="* ]]
}

if [ -n "${DEVELOPER_ID_APP:-}" ]; then
  EXT_BUNDLE="$APP_BUNDLE/Contents/PlugIns/HoloDiscLiveActivity.appex"
  MCP_BINARY="$APP_BUNDLE/Contents/MacOS/holodisc-mcp"
  ALREADY_SIGNED=0
  if has_dev_id_runtime_sig "$APP_BUNDLE" \
     && { [ ! -d "$EXT_BUNDLE" ] || has_dev_id_runtime_sig "$EXT_BUNDLE"; } \
     && { [ ! -f "$MCP_BINARY" ] || has_dev_id_runtime_sig "$MCP_BINARY"; }; then
    ALREADY_SIGNED=1
  fi

  if [ "$ALREADY_SIGNED" -eq 1 ]; then
    echo "▸ Verified Developer ID + Hardened Runtime signature on HoloDisc.app ($DEVELOPER_ID_APP)"
    codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
  else
    echo "▸ Signing HoloDisc.app with Developer ID ($DEVELOPER_ID_APP, Hardened Runtime + timestamp)"
    if [ -d "$EXT_BUNDLE" ]; then
      EXT_ENTS="$WORK_DIR/live-activity.entitlements"
      if ! codesign -d --entitlements :- "$EXT_BUNDLE" > "$EXT_ENTS" 2>/dev/null || [ ! -s "$EXT_ENTS" ]; then
        cat > "$EXT_ENTS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key>
  <true/>
</dict>
</plist>
PLIST
      fi
      codesign --force --options runtime --timestamp \
        --entitlements "$EXT_ENTS" \
        --sign "$DEVELOPER_ID_APP" "$EXT_BUNDLE"
    fi
    if [ -f "$MCP_BINARY" ]; then
      codesign --force --options runtime --timestamp \
        --sign "$DEVELOPER_ID_APP" "$MCP_BINARY"
    fi
    APP_SIGN_ARGS=(--force --options runtime --timestamp)
    APP_ENTS="$WORK_DIR/app.entitlements"
    if codesign -d --entitlements :- "$APP_BUNDLE" > "$APP_ENTS" 2>/dev/null && [ -s "$APP_ENTS" ]; then
      APP_SIGN_ARGS+=(--entitlements "$APP_ENTS")
    elif [ -f "$ROOT_DIR/../../../packages/feedback-swift/Package.swift" ] && [ -f "$ROOT_DIR/script/HoloDisc.entitlements" ]; then
      APP_SIGN_ARGS+=(--entitlements "$ROOT_DIR/script/HoloDisc.entitlements")
    fi
    codesign "${APP_SIGN_ARGS[@]}" \
      --sign "$DEVELOPER_ID_APP" "$APP_BUNDLE"
    codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
  fi
else
  echo "▸ Using ad-hoc signature (set DEVELOPER_ID_APP for Developer ID distribution)"
fi

# 1. Direct zip archive (notarized & stapled first so .pkg and .dmg contain a stapled .app)
rm -f "$ZIP_PATH"
echo "▸ Packaging $ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

if [ -n "${DEVELOPER_ID_APP:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "▸ Notarizing and stapling HoloDisc.app (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
fi

# 2. Double-click native macOS .pkg installer (installs to /Applications and auto-opens HoloDisc)
echo "▸ Building double-click installer $PKG_NAME"
PKG_SCRIPTS="$WORK_DIR/pkg-scripts"
PKG_RESOURCES="$WORK_DIR/pkg-resources"
mkdir -p "$PKG_SCRIPTS" "$PKG_RESOURCES"

cat > "$PKG_SCRIPTS/postinstall" <<'POSTINSTALL'
#!/bin/sh
# Launch HoloDisc for the active desktop user after installation.
TARGET_DIR="${2:-/Applications}"
APP_PATH="${TARGET_DIR%/}/HoloDisc.app"
if [ -d "$APP_PATH" ] && [ ! -L "$APP_PATH" ]; then
  CONSOLE_USER="$(/usr/bin/stat -f '%Su' /dev/console 2>/dev/null || true)"
  if [ -n "$CONSOLE_USER" ] && [ "$CONSOLE_USER" != "root" ] && [ "$CONSOLE_USER" != "loginwindow" ]; then
    /usr/bin/sudo -u "$CONSOLE_USER" /usr/bin/open -a "$APP_PATH" >/dev/null 2>&1 || true
  fi
fi
exit 0
POSTINSTALL
chmod +x "$PKG_SCRIPTS/postinstall"

cat > "$PKG_RESOURCES/welcome.html" <<HTML
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8" />
<style>
  body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; color: #1d1d1f; margin: 20px 16px; line-height: 1.5; }
  h1 { font-size: 22px; font-weight: 600; margin: 0 0 8px; }
  p { font-size: 13px; color: #424245; margin: 0 0 10px; }
  @media (prefers-color-scheme: dark) {
    body { color: #f5f5f7; }
    p { color: #a1a1a6; }
  }
</style>
</head>
<body>
  <h1>Install HoloDisc ${VERSION}</h1>
  <p>Installs HoloDisc Studio into your <strong>Applications</strong> folder and opens it automatically.</p>
  <p>Design, simulate, and burn real 3D optical diffraction holograms onto standard 25 GB Blu-ray BD-R discs.</p>
</body>
</html>
HTML

cat > "$PKG_RESOURCES/conclusion.html" <<'HTML'
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8" />
<style>
  body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; color: #1d1d1f; margin: 20px 16px; line-height: 1.5; }
  h1 { font-size: 20px; font-weight: 600; margin: 0 0 8px; }
  p { font-size: 13px; color: #424245; margin: 0; }
  @media (prefers-color-scheme: dark) {
    body { color: #f5f5f7; }
    p { color: #a1a1a6; }
  }
</style>
</head>
<body>
  <h1>HoloDisc is Ready</h1>
  <p>HoloDisc has been installed in Applications and launched for you.</p>
</body>
</html>
HTML

COMPONENT_PKG="$WORK_DIR/HoloDisc-component.pkg"
pkgbuild \
  --component "$APP_BUNDLE" \
  --install-location "/Applications" \
  --identifier "org.holodisc.studio.pkg" \
  --version "$VERSION" \
  --scripts "$PKG_SCRIPTS" \
  "$COMPONENT_PKG" >/dev/null

cat > "$WORK_DIR/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>HoloDisc ${VERSION}</title>
  <welcome file="welcome.html" mime-type="text/html" />
  <conclusion file="conclusion.html" mime-type="text/html" />
  <options customize="never" require-scripts="false" hostArchitectures="${HOST_ARCHS}" />
  <domains enable_localSystem="true" enable_currentUserHome="true" />
  <choices-outline>
    <line choice="org.holodisc.studio.choice" />
  </choices-outline>
  <choice id="org.holodisc.studio.choice" visible="false">
    <pkg-ref id="org.holodisc.studio.pkg" />
  </choice>
  <pkg-ref id="org.holodisc.studio.pkg" version="${VERSION}" onConclusion="none">HoloDisc-component.pkg</pkg-ref>
</installer-gui-script>
XML

rm -f "$PKG_PATH"
PRODUCTBUILD_ARGS=(
  --distribution "$WORK_DIR/distribution.xml"
  --package-path "$WORK_DIR"
  --resources "$PKG_RESOURCES"
)
if [ -n "${DEVELOPER_ID_INSTALLER:-}" ]; then
  PRODUCTBUILD_ARGS+=(--sign "$DEVELOPER_ID_INSTALLER")
fi
productbuild "${PRODUCTBUILD_ARGS[@]}" "$PKG_PATH" >/dev/null

# 3. Double-click installer DMG (Parallels-style single-icon Install HoloDisc.app + custom Retina layout)
echo "▸ Building Install HoloDisc.app helper (${RELEASE_ARCHS[*]})"
swift build --package-path "$ROOT_DIR" -c release "${SWIFTPM_ARCH_ARGS[@]}" --product HoloDiscInstaller >/dev/null
INSTALLER_BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release "${SWIFTPM_ARCH_ARGS[@]}" --show-bin-path)"
INSTALLER_BIN="$INSTALLER_BIN_DIR/HoloDiscInstaller"
assert_release_archs "$INSTALLER_BIN"
BUILD_NUM="$(/usr/bin/plutil -extract CFBundleVersion raw "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo "1")"

INSTALLER_BUNDLE="$WORK_DIR/Double-click to install.app"
mkdir -p "$INSTALLER_BUNDLE/Contents/MacOS" "$INSTALLER_BUNDLE/Contents/Resources"
cp "$INSTALLER_BIN" "$INSTALLER_BUNDLE/Contents/MacOS/InstallHoloDisc"
chmod +x "$INSTALLER_BUNDLE/Contents/MacOS/InstallHoloDisc"
assert_release_archs "$INSTALLER_BUNDLE/Contents/MacOS/InstallHoloDisc"

if [ -f "$APP_BUNDLE/Contents/Resources/Assets.car" ]; then
  cp "$APP_BUNDLE/Contents/Resources/Assets.car" "$INSTALLER_BUNDLE/Contents/Resources/Assets.car"
fi
if [ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]; then
  cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$INSTALLER_BUNDLE/Contents/Resources/AppIcon.icns"
elif [ -f "$APP_BUNDLE/Contents/Resources/HoloDisc.icns" ]; then
  cp "$APP_BUNDLE/Contents/Resources/HoloDisc.icns" "$INSTALLER_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$INSTALLER_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Install HoloDisc</string>
  <key>CFBundleExecutable</key>
  <string>InstallHoloDisc</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIconName</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>org.holodisc.installer</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Install HoloDisc</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUM}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

# Embed the already signed & stapled HoloDisc.app inside Install HoloDisc.app/Contents/Resources
# so App Translocation never separates the installer from its payload.
ditto "$APP_BUNDLE" "$INSTALLER_BUNDLE/Contents/Resources/HoloDisc.app"

if [ -n "${DEVELOPER_ID_APP:-}" ]; then
  echo "▸ Signing Install HoloDisc.app with Developer ID ($DEVELOPER_ID_APP)"
  codesign --force --options runtime --timestamp \
    --sign "$DEVELOPER_ID_APP" "$INSTALLER_BUNDLE"
else
  codesign --force --sign - "$INSTALLER_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$INSTALLER_BUNDLE"

echo "▸ Building double-click installer DMG $DMG_NAME"
DMG_STAGING="$WORK_DIR/dmg-staging"
mkdir -p "$DMG_STAGING"
ditto "$INSTALLER_BUNDLE" "$DMG_STAGING/Double-click to install.app"
rm -f "$DMG_PATH" "$DMG_ALIAS_PATH"

BG_SRC="$ROOT_DIR/script/dmg-background@2x.png"
LAYOUT_SCRIPT="$ROOT_DIR/script/apply_dmg_layout.py"
if [ -f "$BG_SRC" ] && [ -f "$LAYOUT_SCRIPT" ] && command -v uvx >/dev/null 2>&1; then
  mkdir -p "$DMG_STAGING/.background"
  cp "$BG_SRC" "$DMG_STAGING/.background/background.png"
  RW_DMG="$WORK_DIR/HoloDisc-rw.dmg"
  hdiutil create \
    -volname "Install HoloDisc" \
    -srcfolder "$DMG_STAGING" \
    -ov -format UDRW \
    "$RW_DMG" >/dev/null
  MOUNT_OUT="$(hdiutil attach -readwrite -noverify -noautoopen -nobrowse "$RW_DMG")"
  VOL_PATH="$(echo "$MOUNT_OUT" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"
  if [ -n "$VOL_PATH" ] && [ -d "$VOL_PATH" ]; then
    chflags hidden "$VOL_PATH/.background" 2>/dev/null || true
    uvx --quiet --with ds-store --with mac-alias python3 "$LAYOUT_SCRIPT" "$VOL_PATH" "$VOL_PATH/.background/background.png"
    sync
    hdiutil detach -quiet "$VOL_PATH"
  fi
  hdiutil convert "$RW_DMG" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "$DMG_PATH" >/dev/null
  rm -f "$RW_DMG"
else
  hdiutil create \
    -volname "Install HoloDisc" \
    -srcfolder "$DMG_STAGING" \
    -ov -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null
fi
if [ -n "${DEVELOPER_ID_APP:-}" ]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID_APP" "$DMG_PATH"
fi

if [ -n "${DEVELOPER_ID_APP:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "▸ Submitting DMG to Apple Notary Service (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
  spctl --assess --type execute -vv "$APP_BUNDLE"

  if [ -n "${DEVELOPER_ID_INSTALLER:-}" ]; then
    echo "▸ Submitting PKG to Apple Notary Service (profile: $NOTARY_PROFILE)"
    xcrun notarytool submit "$PKG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$PKG_PATH"
    xcrun stapler validate "$PKG_PATH"
  fi
fi

cp -f "$DMG_PATH" "$DMG_ALIAS_PATH"

echo "▸ Generating SHA-256 checksums"
(
  cd "$DIST_DIR"
  shasum -a 256 "$PKG_NAME" "$DMG_NAME" "$DMG_ALIAS_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

cat "$DIST_DIR/SHA256SUMS.txt"
echo "✓ Release installers ready:"
echo "  - $PKG_PATH (double-click pkg installer)"
echo "  - $DMG_PATH (double-click Install HoloDisc.app DMG)"
echo "  - $DMG_ALIAS_PATH (stable latest-release download alias)"
echo "  - $ZIP_PATH"

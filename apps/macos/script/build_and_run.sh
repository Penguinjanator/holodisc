#!/usr/bin/env bash
# Build, bundle, sign, and optionally install / verify HoloDisc.app.
#   ./script/build_and_run.sh [--build-only|--install|--verify] [--debug|--release] [--swiftpm] [--nightly]
#                             [--arch universal|arm64|x86_64]
#
# Architectures: --release defaults to a Universal binary (arm64 + x86_64) and --debug to the
# native architecture ($(uname -m)). Override with --arch, or HOLODISC_ARCHS="arm64 x86_64".
set -euo pipefail

MODE="run"
CONFIG="release"
NIGHTLY=0
FORCE_SWIFTPM=0
ARCH_SPEC="${HOLODISC_ARCHS:-}"
usage() {
  echo "Usage: $0 [--build-only|--install|--verify] [--debug|--release] [--swiftpm] [--nightly] [--arch universal|arm64|x86_64]" >&2
  exit 2
}
while [ "$#" -gt 0 ]; do
  case "$1" in
    --build-only|--install|--verify) MODE="${1#--}" ;;
    --debug) CONFIG="debug" ;;
    --release) CONFIG="release" ;;
    --swiftpm) FORCE_SWIFTPM=1 ;;
    --nightly) NIGHTLY=1; FORCE_SWIFTPM=1 ;;
    --arch) [ "$#" -ge 2 ] || usage; ARCH_SPEC="$2"; shift ;;
    --arch=*) ARCH_SPEC="${1#--arch=}" ;;
    *) usage ;;
  esac
  shift
done

if [ "$NIGHTLY" = 1 ] && [ "$MODE" != build-only ]; then
  echo "Use --nightly with --build-only. Nightly is a separate portable app." >&2
  exit 2
fi

# Resolve the requested architectures into a canonical, sorted list ("arm64 x86_64").
if [ -z "$ARCH_SPEC" ]; then
  if [ "$CONFIG" = "release" ]; then ARCH_SPEC="universal"; else ARCH_SPEC="$(uname -m)"; fi
fi
WANT_ARM64=0
WANT_X86_64=0
for a in ${ARCH_SPEC//,/ }; do
  case "$a" in
    universal) WANT_ARM64=1; WANT_X86_64=1 ;;
    arm64) WANT_ARM64=1 ;;
    x86_64) WANT_X86_64=1 ;;
    *) echo "✗ Unsupported architecture '$a' (use universal, arm64 or x86_64)" >&2; exit 2 ;;
  esac
done
TARGET_ARCHS=()
[ "$WANT_ARM64" -eq 1 ] && TARGET_ARCHS+=(arm64)
[ "$WANT_X86_64" -eq 1 ] && TARGET_ARCHS+=(x86_64)
[ "${#TARGET_ARCHS[@]}" -gt 0 ] || usage
SWIFTPM_ARCH_ARGS=()
for a in "${TARGET_ARCHS[@]}"; do SWIFTPM_ARCH_ARGS+=(--arch "$a"); done
echo "▸ architectures: ${TARGET_ARCHS[*]}"

# Fail unless every architecture in TARGET_ARCHS (or the explicit list after the path) is present.
assert_archs() {
  local binary="$1"; shift
  local expected=("$@")
  [ "${#expected[@]}" -gt 0 ] || expected=("${TARGET_ARCHS[@]}")
  local found
  found="$(lipo -archs "$binary" 2>/dev/null || true)"
  for a in "${expected[@]}"; do
    if [[ " $found " != *" $a "* ]]; then
      echo "✗ $binary has architectures '$found'; expected ${expected[*]}" >&2
      exit 1
    fi
  done
  echo "✓ $(basename "$binary"): $found"
}

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/script/live_activity.sh"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/HoloDisc.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/HoloDisc"
BUNDLE_ID="org.holodisc.studio"
if [ "$NIGHTLY" = 1 ]; then
  BUNDLE_ID="org.holodisc.studio.nightly"
  APP_BUNDLE="$DIST_DIR/HoloDisc Nightly.app"
  APP_BINARY="$APP_BUNDLE/Contents/MacOS/HoloDisc Nightly"
  SWIFTPM_ARCH_ARGS+=(--scratch-path "$ROOT_DIR/.build/nightly" -Xswiftc -DHOLODISC_NIGHTLY)
fi
HOLODISC_VERSION="${HOLODISC_VERSION:-2.2.7}"
WORK_DIR="$(mktemp -d /tmp/holodisc-mac-build.XXXXXX)"
cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT

quit_running() {
  if [ "$MODE" = build-only ]; then return 0; fi
  if pgrep -x HoloDisc >/dev/null 2>&1; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do pgrep -x HoloDisc >/dev/null 2>&1 || break; sleep 0.25; done
    if pgrep -x HoloDisc >/dev/null 2>&1; then
      echo "Save your work and quit HoloDisc before continuing." >&2
      return 1
    fi
  fi
}

# Prefer a real Apple signing identity (Developer ID → Apple Development) when available so
# macOS 27.3 ActivityKit Live Activities and UserNotifications get a real Team ID + provisioning
# profile; fall back cleanly to ad-hoc SwiftPM signing for open-source contributors or when
# HOLODISC_SIGN_IDENTITY="-" is explicitly requested.
SIGN_ID="${HOLODISC_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/{print $2; exit}' || true)"
fi
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/{print $2; exit}' || true)"
fi
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="-"
fi

TEAM_ID="${HOLODISC_DEVELOPMENT_TEAM:-}"
if [ -z "$TEAM_ID" ] && [ "$SIGN_ID" != "-" ]; then
  TEAM_ID="$(
    security find-certificate -c "$SIGN_ID" -p 2>/dev/null \
      | openssl x509 -noout -subject -nameopt RFC2253 2>/dev/null \
      | sed -n 's/.*OU=\([A-Z0-9]\{10\}\).*/\1/p' \
      | head -n 1 || true
  )"
fi

ASC_AUTH_ARGS=()
if [ -n "${HOLODISC_ASC_KEY_PATH:-}" ] && [ -n "${HOLODISC_ASC_KEY_ID:-}" ] && [ -n "${HOLODISC_ASC_ISSUER_ID:-}" ]; then
  ASC_AUTH_ARGS=(
    -authenticationKeyPath "$HOLODISC_ASC_KEY_PATH"
    -authenticationKeyID "$HOLODISC_ASC_KEY_ID"
    -authenticationKeyIssuerID "$HOLODISC_ASC_ISSUER_ID"
  )
fi

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo "0.0")"
SDK_OK="$(
  /usr/bin/python3 - "$SDK_VERSION" <<'PY'
import sys
parts = [int(x) for x in sys.argv[1].split(".")[:2] if x.isdigit()]
while len(parts) < 2:
    parts.append(0)
print("1" if tuple(parts) >= (27, 3) else "0")
PY
)"

USE_XCODE=0
if [ "$FORCE_SWIFTPM" -eq 0 ] && [ "$SIGN_ID" != "-" ] && [ -n "$TEAM_ID" ] && [ "$SDK_OK" = "1" ] && [ -f "$ROOT_DIR/Xcode/project.yml" ] && command -v xcodebuild >/dev/null 2>&1; then
  USE_XCODE=1
fi

if [ "${HOLODISC_REQUIRE_LIVE_ACTIVITY:-0}" = 1 ] && [ "$WANT_ARM64" = 1 ] && [ "$USE_XCODE" != 1 ]; then
  echo "Signed Mac releases with Apple silicon require the native Xcode project, a signing team and macOS SDK 27.3 or later (found $SDK_VERSION)." >&2
  exit 1
fi

if [ "$USE_XCODE" -eq 1 ]; then
  XCODE_CONFIG="Release"
  [ "$CONFIG" = "debug" ] && XCODE_CONFIG="Debug"
  XCODE_PROJECT="$ROOT_DIR/Xcode/HoloDisc.xcodeproj"
  DERIVED_DIR="$ROOT_DIR/.build/xcode"

  if command -v xcodegen >/dev/null 2>&1; then
    if [ ! -f "$XCODE_PROJECT/project.pbxproj" ] || [ "$ROOT_DIR/Xcode/project.yml" -nt "$XCODE_PROJECT/project.pbxproj" ]; then
      echo "▸ xcodegen generate ($ROOT_DIR/Xcode)"
      xcodegen generate --spec "$ROOT_DIR/Xcode/project.yml" --project "$ROOT_DIR/Xcode" >/dev/null
      rm -rf "$XCODE_PROJECT/xcuserdata" "$XCODE_PROJECT/project.xcworkspace/xcuserdata"
    fi
  fi

  if [ ! -f "$XCODE_PROJECT/project.pbxproj" ]; then
    echo "✗ Missing $XCODE_PROJECT and xcodegen is not installed" >&2
    exit 1
  fi

  mkdir -p "$DIST_DIR" "$DERIVED_DIR"
  # The Live Activity extension sets EXCLUDED_ARCHS = x86_64 in project.yml: it targets
  # macOS 27.3, which runs only on Apple silicon. The app and holodisc-mcp stay Universal.
  XCODE_ARCH_ARGS=(ARCHS="${TARGET_ARCHS[*]}" ONLY_ACTIVE_ARCH=NO)

  if [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
    echo "▸ xcodebuild archive + export ($SIGN_ID, team $TEAM_ID, sdk $SDK_VERSION)"
    ARCHIVE_PATH="$WORK_DIR/HoloDisc.xcarchive"
    EXPORT_DIR="$WORK_DIR/export"
    EXPORT_PLIST="$WORK_DIR/ExportOptions.plist"

    find_local_devid_profile() {
      local app_id="$1"
      /usr/bin/python3 - "$TEAM_ID" "$app_id" <<'PY'
import datetime, glob, os, plistlib, subprocess, sys

team_id, target_app_id = sys.argv[1], sys.argv[2]
now = datetime.datetime.now(datetime.timezone.utc)
search_dirs = [
    os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles"),
    os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles"),
]

best = None
for d in search_dirs:
    if not os.path.isdir(d):
        continue
    for path in glob.glob(os.path.join(d, "*.provisionprofile")):
        proc = subprocess.run(
            ["security", "cms", "-D", "-i", path],
            capture_output=True,
        )
        if proc.returncode != 0:
            continue
        try:
            plist = plistlib.loads(proc.stdout)
        except Exception:
            continue
        if plist.get("ProvisionedDevices"):
            continue
        if team_id not in (plist.get("TeamIdentifier") or []):
            continue
        ent = plist.get("Entitlements") or {}
        if ent.get("com.apple.application-identifier") != target_app_id:
            continue
        exp = plist.get("ExpirationDate")
        if not isinstance(exp, datetime.datetime):
            continue
        if exp.tzinfo is None:
            exp = exp.replace(tzinfo=datetime.timezone.utc)
        if exp <= now:
            continue
        label = plist.get("Name") or plist.get("UUID") or ""
        if label and (best is None or exp > best[0]):
            best = (exp, label)

if best:
    print(best[1])
PY
    }

    EXPORT_PROFILE_APP="${HOLODISC_EXPORT_PROFILE_APP:-$(find_local_devid_profile "${TEAM_ID}.${BUNDLE_ID}")}"
    EXPORT_PROFILE_EXT="${HOLODISC_EXPORT_PROFILE_EXT:-$(find_local_devid_profile "${TEAM_ID}.${BUNDLE_ID}.LiveActivity")}"

    if [ -n "$EXPORT_PROFILE_APP" ] && [ -n "$EXPORT_PROFILE_EXT" ]; then
      echo "▸ using local Developer ID provisioning profiles: $EXPORT_PROFILE_APP, $EXPORT_PROFILE_EXT"
      cat > "$EXPORT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>teamID</key>
  <string>${TEAM_ID}</string>
  <key>signingCertificate</key>
  <string>Developer ID Application</string>
  <key>provisioningProfiles</key>
  <dict>
    <key>${BUNDLE_ID}</key>
    <string>${EXPORT_PROFILE_APP}</string>
    <key>${BUNDLE_ID}.LiveActivity</key>
    <string>${EXPORT_PROFILE_EXT}</string>
  </dict>
</dict>
</plist>
PLIST
      EXPORT_ARGS=()
    else
      cat > "$EXPORT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>teamID</key>
  <string>${TEAM_ID}</string>
</dict>
</plist>
PLIST
      EXPORT_ARGS=(-allowProvisioningUpdates ${ASC_AUTH_ARGS[@]+"${ASC_AUTH_ARGS[@]}"})
    fi

    xcodebuild \
      archive \
      -project "$XCODE_PROJECT" \
      -scheme HoloDisc \
      -configuration "$XCODE_CONFIG" \
      -derivedDataPath "$DERIVED_DIR" \
      -archivePath "$ARCHIVE_PATH" \
      -allowProvisioningUpdates \
      ${ASC_AUTH_ARGS[@]+"${ASC_AUTH_ARGS[@]}"} \
      DEVELOPMENT_TEAM="$TEAM_ID" \
      MARKETING_VERSION="$HOLODISC_VERSION" \
      "${XCODE_ARCH_ARGS[@]}"

    xcodebuild \
      -exportArchive \
      -archivePath "$ARCHIVE_PATH" \
      -exportOptionsPlist "$EXPORT_PLIST" \
      -exportPath "$EXPORT_DIR" \
      ${EXPORT_ARGS[@]+"${EXPORT_ARGS[@]}"}

    BUILT_APP="$EXPORT_DIR/HoloDisc.app"
  else
    echo "▸ xcodebuild -scheme HoloDisc -configuration $XCODE_CONFIG (team $TEAM_ID, sdk $SDK_VERSION)"
    xcodebuild \
      -project "$XCODE_PROJECT" \
      -scheme HoloDisc \
      -configuration "$XCODE_CONFIG" \
      -derivedDataPath "$DERIVED_DIR" \
      -allowProvisioningUpdates \
      ${ASC_AUTH_ARGS[@]+"${ASC_AUTH_ARGS[@]}"} \
      DEVELOPMENT_TEAM="$TEAM_ID" \
      MARKETING_VERSION="$HOLODISC_VERSION" \
      "${XCODE_ARCH_ARGS[@]}" \
      build

    BUILT_APP="$DERIVED_DIR/Build/Products/$XCODE_CONFIG/HoloDisc.app"
  fi

  if [ ! -d "$BUILT_APP" ]; then
    echo "✗ Expected built app bundle at $BUILT_APP" >&2
    exit 1
  fi

  if [ "$WANT_ARM64" = 1 ]; then verify_live_activity "$BUILT_APP"; fi
  quit_running
  rm -rf "$APP_BUNDLE"
  ditto "$BUILT_APP" "$APP_BUNDLE"
  codesign --verify --deep --strict "$APP_BUNDLE"
  assert_archs "$APP_BINARY"
  assert_archs "$APP_BUNDLE/Contents/MacOS/holodisc-mcp"
  echo "✓ $APP_BUNDLE (Xcode, team $TEAM_ID)"
else
  echo "▸ swift build -c $CONFIG ${SWIFTPM_ARCH_ARGS[*]}"
  swift build --package-path "$ROOT_DIR" -c "$CONFIG" "${SWIFTPM_ARCH_ARGS[@]}" --product HoloDiscMac
  swift build --package-path "$ROOT_DIR" -c "$CONFIG" "${SWIFTPM_ARCH_ARGS[@]}" --product holodisc-mcp
  BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c "$CONFIG" "${SWIFTPM_ARCH_ARGS[@]}" --show-bin-path)"
  assert_archs "$BIN_DIR/HoloDiscMac"
  assert_archs "$BIN_DIR/holodisc-mcp"

  # No extension is better than registering a WidgetBundle with no widgets.
  HAS_LIVE_ACTIVITY=0
  if [ "$WANT_ARM64" = 1 ] && [ "$SDK_OK" = 1 ] && links_activitykit "$BIN_DIR/HoloDiscMac"; then
    swift build --package-path "$ROOT_DIR" -c "$CONFIG" "${SWIFTPM_ARCH_ARGS[@]}" --product HoloDiscLiveActivity
    if links_activitykit "$BIN_DIR/HoloDiscLiveActivity"; then HAS_LIVE_ACTIVITY=1; fi
  fi
  if [ "$NIGHTLY" = 0 ]; then quit_running; fi
  rm -rf "$APP_BUNDLE"
  mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/PlugIns"
  cp "$ROOT_DIR/Sources/HoloDiscCore/Resources/DrivePhoto.js" "$APP_BUNDLE/Contents/Resources/"
  cp "$ROOT_DIR/Sources/HoloDiscCore/Resources/DriveTest.js" "$APP_BUNDLE/Contents/Resources/"
  cp -R "$ROOT_DIR/Sources/HoloDiscCore/Resources/StarterMeshes" "$APP_BUNDLE/Contents/Resources/"
  cp "$BIN_DIR/HoloDiscMac" "$APP_BINARY"
  chmod +x "$APP_BINARY"
  MCP_BINARY="$APP_BUNDLE/Contents/MacOS/holodisc-mcp"
  cp "$BIN_DIR/holodisc-mcp" "$MCP_BINARY"
  chmod +x "$MCP_BINARY"

  HAS_MONOREPO_FEEDBACK="0"
  if [ -f "$ROOT_DIR/../../../packages/feedback-swift/Package.swift" ]; then
    HAS_MONOREPO_FEEDBACK="1"
  fi

  if [ "$HAS_LIVE_ACTIVITY" = 1 ]; then
    EXT_BUNDLE="$APP_BUNDLE/Contents/PlugIns/HoloDiscLiveActivity.appex"
    EXT_BINARY="$EXT_BUNDLE/Contents/MacOS/HoloDiscLiveActivity"
    mkdir -p "$EXT_BUNDLE/Contents/MacOS" "$EXT_BUNDLE/Contents/Resources"
    if [ "$WANT_X86_64" = 1 ]; then
      lipo "$BIN_DIR/HoloDiscLiveActivity" -thin arm64 -output "$EXT_BINARY"
    else
      cp "$BIN_DIR/HoloDiscLiveActivity" "$EXT_BINARY"
    fi
    chmod +x "$EXT_BINARY"

    /usr/bin/python3 - "$EXT_BUNDLE/Contents/Info.plist" "$BUNDLE_ID.LiveActivity" "$HOLODISC_VERSION" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({
        "CFBundleExecutable": "HoloDiscLiveActivity",
        "CFBundleIdentifier": sys.argv[2],
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "HoloDiscLiveActivity",
        "CFBundleDisplayName": "HoloDisc Burn Activity",
        "CFBundlePackageType": "XPC!",
        "CFBundleShortVersionString": sys.argv[3],
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "CFBundleVersion": "10",
        "LSMinimumSystemVersion": "27.3",
        "NSExtension": {
            "NSExtensionPointIdentifier": "com.apple.widgetkit-extension",
        },
    }, f)
PY

    cat > "$WORK_DIR/live-activity.entitlements" <<'PLIST'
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

  echo "▸ icon (Icon Composer actool → Assets.car + HoloDisc.icns)"
  APP_ICONS_SRC="$ROOT_DIR/Sources/HoloDiscMac/Resources/AppIcons"
  ICON_COMPOSER_SRC="$ROOT_DIR/Design/AppIcons/04-Cute-Cat-Scan-BDR.icon"
  if [ -d "$APP_ICONS_SRC" ]; then
    mkdir -p "$APP_BUNDLE/Contents/Resources/AppIcons"
    cp "$APP_ICONS_SRC"/*.png "$APP_BUNDLE/Contents/Resources/AppIcons/"
  fi
  if [ -d "$ICON_COMPOSER_SRC" ] && command -v actool >/dev/null 2>&1; then
    cp -R "$ICON_COMPOSER_SRC" "$WORK_DIR/HoloDisc.icon"
    actool "$WORK_DIR/HoloDisc.icon" \
      --compile "$APP_BUNDLE/Contents/Resources" \
      --output-format human-readable-text \
      --output-partial-info-plist "$WORK_DIR/icon-partial.plist" \
      --app-icon HoloDisc \
      --include-all-app-icons \
      --enable-on-demand-resources NO \
      --development-region en \
      --target-device mac \
      --minimum-deployment-target 14.0 \
      --platform macosx >/dev/null
  fi
  DEFAULT_ICON_PNG="$APP_ICONS_SRC/cat-scan.png"
  if [ -f "$DEFAULT_ICON_PNG" ] || [ ! -d "$ICON_COMPOSER_SRC" ]; then
    if [ ! -f "$DEFAULT_ICON_PNG" ]; then
      swift "$ROOT_DIR/script/make_icon.swift" "$WORK_DIR/icon_1024.png"
      DEFAULT_ICON_PNG="$WORK_DIR/icon_1024.png"
    fi
    ICONSET="$WORK_DIR/HoloDisc.iconset"
    mkdir -p "$ICONSET"
    for s in 16 32 128 256 512; do
      sips -z "$s" "$s" "$DEFAULT_ICON_PNG" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
      sips -z $((s * 2)) $((s * 2)) "$DEFAULT_ICON_PNG" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/HoloDisc.icns"
  fi

  /usr/bin/python3 - "$APP_BUNDLE/Contents/Info.plist" "$BUNDLE_ID" "$HOLODISC_VERSION" "$HAS_MONOREPO_FEEDBACK" "$HAS_LIVE_ACTIVITY" <<'PY'
import plistlib, sys
def doc(name, exts, role="Viewer"):
    return {"CFBundleTypeName": name, "CFBundleTypeExtensions": exts, "CFBundleTypeRole": role,
            "LSHandlerRank": "Alternate"}
info = {
    "CFBundleExecutable": "HoloDisc",
    "CFBundleIdentifier": sys.argv[2],
    "CFBundleName": "HoloDisc",
    "CFBundleDisplayName": "HoloDisc",
    "CFBundleIconFile": "HoloDisc",
    "CFBundleIconName": "HoloDisc",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": sys.argv[3],
    "CFBundleVersion": "10",
    "LSMinimumSystemVersion": "14.0",
    "LSApplicationCategoryType": "public.app-category.graphics-design",
    "NSPrincipalClass": "NSApplication",
    "NSHighResolutionCapable": True,
    "NSSupportsAutomaticGraphicsSwitching": True,
    "CFBundleURLTypes": [
        {
            "CFBundleURLName": "org.holodisc.studio.deeplink",
            "CFBundleURLSchemes": ["holodisc"],
        },
    ],
    "CFBundleDocumentTypes": [
        # HoloDisc owns its project packages; models and artwork are only imported.
        {"CFBundleTypeName": "HoloDisc Project", "CFBundleTypeRole": "Editor", "LSHandlerRank": "Owner",
         "LSTypeIsPackage": True, "CFBundleTypeExtensions": ["holodisc"],
         "LSItemContentTypes": ["org.holodisc.project"]},
        doc("3D Model", ["usdz", "usd", "usda", "usdc", "obj", "stl", "ply", "splat", "dae", "abc"]),
        doc("Artwork", ["png", "jpg", "jpeg", "heic", "tiff", "webp", "pdf", "svg"]),
    ],
    "UTExportedTypeDeclarations": [
        {"UTTypeIdentifier": "org.holodisc.project", "UTTypeDescription": "HoloDisc Project",
         "UTTypeConformsTo": ["com.apple.package", "public.composite-content"],
         "UTTypeTagSpecification": {"public.filename-extension": ["holodisc"]}},
    ],
}
if sys.argv[5] == "1":
    info["NSSupportsLiveActivities"] = True
    info["NSSupportsLiveActivitiesFrequentUpdates"] = True
if sys.argv[2] == "org.holodisc.studio.nightly":
    for key in ("CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"):
        info[key] = "HoloDisc Nightly"
    for key in ("CFBundleURLTypes", "CFBundleDocumentTypes", "UTExportedTypeDeclarations"):
        info.pop(key, None)
if sys.argv[4] == "1":
    info["NSMicrophoneUsageDescription"] = (
        "HoloDisc uses the microphone only when you record an optional voice memo in Send Feedback."
    )
with open(sys.argv[1], "wb") as f:
    plistlib.dump(info, f)
PY

  # Host app stays unsandboxed (IOKit SCSITask authoring access needs an unsandboxed process);
  # the embedded WidgetKit Live Activity extension signs with App Sandbox enabled.
  if [ "$SIGN_ID" = "-" ]; then
    echo "▸ codesign (ad-hoc)"
    codesign --force --sign - "$MCP_BINARY"
    if [ "$HAS_LIVE_ACTIVITY" = 1 ]; then
      codesign --force --sign - --entitlements "$WORK_DIR/live-activity.entitlements" "$EXT_BUNDLE"
    fi
    codesign --force --sign - "$APP_BUNDLE"
  else
    SIGN_FLAGS=(--force --sign "$SIGN_ID")
    APP_EXTRA_FLAGS=()
    if [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
      SIGN_FLAGS+=(--options runtime --timestamp)
      if [ "$HAS_MONOREPO_FEEDBACK" = "1" ] && [ -f "$ROOT_DIR/script/HoloDisc.entitlements" ]; then
        APP_EXTRA_FLAGS+=(--entitlements "$ROOT_DIR/script/HoloDisc.entitlements")
      fi
    fi
    echo "▸ codesign ($SIGN_ID)"
    codesign "${SIGN_FLAGS[@]}" "$MCP_BINARY"
    if [ "$HAS_LIVE_ACTIVITY" = 1 ]; then
      codesign "${SIGN_FLAGS[@]}" --entitlements "$WORK_DIR/live-activity.entitlements" "$EXT_BUNDLE"
    fi
    codesign "${SIGN_FLAGS[@]}" "${APP_EXTRA_FLAGS[@]}" "$APP_BUNDLE"
  fi
  codesign --verify --deep --strict "$APP_BUNDLE"
  echo "✓ $APP_BUNDLE (SwiftPM)"
fi

case "$MODE" in
  build-only) ;;
  install)
    quit_running
    rm -rf /Applications/HoloDisc.app
    ditto "$APP_BUNDLE" /Applications/HoloDisc.app
    LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    if [ -x "$LSREGISTER" ]; then
      "$LSREGISTER" -f /Applications/HoloDisc.app >/dev/null 2>&1 || true
    fi
    echo "✓ installed /Applications/HoloDisc.app"
    ;;
  verify)
    PLIST="$APP_BUNDLE/Contents/Info.plist"
    UTI="$(/usr/bin/plutil -extract UTExportedTypeDeclarations.0.UTTypeIdentifier raw "$PLIST")"
    DOC_EXT="$(/usr/bin/plutil -extract CFBundleDocumentTypes.0.CFBundleTypeExtensions.0 raw "$PLIST")"
    DOC_UTI="$(/usr/bin/plutil -extract CFBundleDocumentTypes.0.LSItemContentTypes.0 raw "$PLIST")"
    if [ "$UTI" != "org.holodisc.project" ] || [ "$DOC_EXT" != "holodisc" ] || [ "$DOC_UTI" != "$UTI" ]; then
      echo "✗ Info.plist does not declare the .holodisc project document type" >&2; exit 1
    fi
    echo "✓ .holodisc project document type ($UTI)"
    quit_running
    # A throw-away data folder: verifying a build must never open, autosave
    # into or archive the user's real projects.
    /usr/bin/open -n --env "HOLODISC_SUPPORT_DIR=$WORK_DIR/support" "$APP_BUNDLE"
    PID=""
    for _ in $(seq 1 40); do PID="$(pgrep -x HoloDisc | head -1 || true)"; [ -n "$PID" ] && break; sleep 0.25; done
    [ -n "$PID" ] || { echo "✗ HoloDisc did not start" >&2; exit 1; }
    cat > "$WORK_DIR/windows.swift" <<'SWIFT'
import CoreGraphics
import Foundation
let pid = Int32(CommandLine.arguments[1])!
for _ in 0..<40 {
    let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
    let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    if let w = mine.first, let b = w[kCGWindowBounds as String] as? [String: Any],
       let width = b["Width"] as? Double, width > 400 {
        print("window \(Int(width))x\(Int(b["Height"] as? Double ?? 0))")
        exit(0)
    }
    Thread.sleep(forTimeInterval: 0.25)
}
print("no window"); exit(1)
SWIFT
    WINDOW="$(swift "$WORK_DIR/windows.swift" "$PID")" || { echo "✗ no HoloDisc window" >&2; quit_running; exit 1; }
    echo "✓ HoloDisc running (pid $PID, $WINDOW)"
    sleep 1
    kill -0 "$PID" 2>/dev/null || { echo "✗ HoloDisc exited early" >&2; exit 1; }
    quit_running
    if pgrep -x HoloDisc >/dev/null 2>&1; then echo "✗ HoloDisc still running" >&2; exit 1; fi
    echo "✓ HoloDisc quit cleanly"
    ;;
  run)
    /usr/bin/open -n "$APP_BUNDLE"
    ;;
esac

#!/usr/bin/env bash
# Regression tests for the package checks. No signing identity or Mac needed.
set -euo pipefail
dir="$(cd "$(dirname "$0")" && pwd)"
source "$dir/live_activity.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/Demo App.app"
plugin="$app/Contents/PlugIns/HoloDiscLiveActivity.appex/Contents/MacOS/HoloDiscLiveActivity"
mkdir -p "$(dirname "$plugin")"

# The old fallback looked like a valid WidgetKit bundle even when neither
# executable contained the activity. Test each side independently.
xcrun() {
  test "$1 $2 $3 $4" = 'otool -arch arm64 -L' || return 1
  echo "/System/Library/Frameworks/WidgetKit.framework/Versions/A/WidgetKit"
  if [[ "$5" != "${missing:-}" ]]; then
    echo "/System/Library/Frameworks/ActivityKit.framework/Versions/A/ActivityKit"
  fi
}
lipo() { echo "${widget_arch:-arm64}"; }
plutil() {
  case "$2" in
    NSSupportsLiveActivities) echo "${enabled:-true}" ;;
    LSMinimumSystemVersion) echo "${os:-27.3}" ;;
    NSExtension.NSExtensionPointIdentifier) echo com.apple.widgetkit-extension ;;
    *) return 1 ;;
  esac
}
reject() {
  if verify_live_activity "$app" 2>"$work/error"; then
    echo "Expected failure for $1." >&2
    exit 1
  fi
  grep -F "$1" "$work/error" >/dev/null
}
reject arm64
touch "$plugin"
chmod +x "$plugin"
verify_live_activity "$app"
widget_arch='x86_64 arm64' reject arm64
missing="$app/Contents/MacOS/HoloDisc" reject ActivityKit
missing="$plugin" reject ActivityKit
os=14.0 reject declarations
enabled=false reject declarations

# A signed universal release must fail before building or touching a live app
# if the selected SDK would switch it to the SwiftPM compatibility path.
mkdir -p "$work/project/script"
cp "$dir/build_and_run.sh" "$dir/live_activity.sh" "$work/project/script/"
printf '#!/bin/sh\necho 27.0\n' > "$work/xcrun"
chmod +x "$work/xcrun"
if PATH="$work:$PATH" HOLODISC_DEVELOPMENT_TEAM=example HOLODISC_SIGN_IDENTITY=test \
   HOLODISC_REQUIRE_LIVE_ACTIVITY=1 bash "$work/project/script/build_and_run.sh" \
   --build-only --release --arch universal >"$work/output" 2>&1; then
  echo 'Unexpectedly allowed a signed release with an older SDK.' >&2
  exit 1
fi
grep -Fq 'macOS SDK 27.3 or later (found 27.0)' "$work/output"
echo 'Live Activity package checks passed.'

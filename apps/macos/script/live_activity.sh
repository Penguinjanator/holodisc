# Sourced by the build and packaging scripts. Swift can compile an empty
# WidgetBundle on an older SDK. A valid signature alone cannot detect that.
links_activitykit() {
  local linked
  linked="$(xcrun otool -arch arm64 -L "$1")" || return 1
  [[ "$linked" == *"/ActivityKit.framework/"* ]]
}

verify_live_activity() {
  local contents="$1/Contents"
  local ext="$contents/PlugIns/HoloDiscLiveActivity.appex/Contents"
  local widget="$ext/MacOS/HoloDiscLiveActivity"
  if [ ! -x "$widget" ] || [ "$(lipo -archs "$widget")" != arm64 ]; then
    echo "Missing or invalid arm64 Live Activity extension in $1" >&2
    return 1
  fi
  if ! links_activitykit "$contents/MacOS/HoloDisc" || ! links_activitykit "$widget"; then
    echo "The arm64 app and its Live Activity extension must both link ActivityKit." >&2
    return 1
  fi
  if [ "$(plutil -extract NSSupportsLiveActivities raw "$contents/Info.plist")" != true ] ||
     [ "$(plutil -extract LSMinimumSystemVersion raw "$ext/Info.plist")" != 27.3 ] ||
     [ "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$ext/Info.plist")" != com.apple.widgetkit-extension ]; then
    echo "Check the Live Activity declarations and the macOS 27.3 extension target." >&2
    return 1
  fi
}

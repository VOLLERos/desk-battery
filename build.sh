#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./build-config.sh
./charge-control/build.sh
bundle='电池管家.app'
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
xcrun swiftc -O -target "$(uname -m)-apple-macosx13.0" -framework AppKit -framework IOKit ./*.swift -o "$staging/BatteryMonitor"
install -m 755 "$staging/BatteryMonitor" "$bundle/Contents/MacOS/BatteryMonitor"
install -m 755 native-limit/charge-limit "$bundle/Contents/Resources/charge-limit"
install -m 644 Info.plist "$bundle/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_BUNDLE_ID" "$bundle/Contents/Info.plist"
if /usr/libexec/PlistBuddy -c "Print :DeskBatteryHelperLabel" "$bundle/Contents/Info.plist" >/dev/null 2>&1; then
    /usr/libexec/PlistBuddy -c "Set :DeskBatteryHelperLabel $HELPER_LABEL" "$bundle/Contents/Info.plist"
else
    /usr/libexec/PlistBuddy -c "Add :DeskBatteryHelperLabel string $HELPER_LABEL" "$bundle/Contents/Info.plist"
fi
install -m 644 "assets/icons/aldente.icns" "$bundle/Contents/Resources/DeskIcon.icns"
install -m 644 LICENSE "$bundle/Contents/Resources/LICENSE"
install -m 644 THIRD_PARTY_NOTICES.md "$bundle/Contents/Resources/THIRD_PARTY_NOTICES.md"
ditto zh-Hans.lproj "$bundle/Contents/Resources/zh-Hans.lproj"
if [[ "$SIGN_ID" == "-" ]]; then
    /usr/bin/codesign --force --sign - "$bundle"
else
    /usr/bin/codesign --force --options runtime --sign "$SIGN_ID" "$bundle"
fi

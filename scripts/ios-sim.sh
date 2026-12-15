#!/bin/bash
# Pronto iOS development helper for Tern/leaf workflows.
# Usage: scripts/ios-sim.sh <command>
#   boot [name]      boot a simulator (default: iPhone 18 Pro Max, iOS 27.2)
#   build [dest]     xcodebuild Debug for iOS Simulator into .build/ios-sim
#   install          build + install Pronto.app on the booted simulator
#   launch [url]     launch Pronto (optionally via pronto:// deep link)
#   reload           build + install + launch (the inner dev loop)
#   shot [file]      screenshot the booted simulator (default .build/last-shot.png)
#   drive [words]    leaf sim snapshot (element refs for tap/type)
#   tap x y          leaf sim tap in screenshot pixel coordinates
#   fixtures         start scripts/serve-qa-fixtures.mjs on 16789
#   clean            remove .build/ios-sim derived data
set -euo pipefail
cd "$(dirname "$0")/.."

# Auto-detect the project: first .xcodeproj, scheme = its name, app = scheme.app
PROJ=$(ls -d */*.xcodeproj 2>/dev/null | head -1 || echo "")
SCHEME=$(basename "${PROJ%.xcodeproj}" 2>/dev/null || echo "")
DD=.build/ios-sim
APP="$DD/Build/Products/Debug-iphonesimulator/$SCHEME.app"
BUNDLE=$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist" 2>/dev/null || echo "")
[[ -n "$BUNDLE" ]] || { echo "warning: no built app yet; run build first" >&2; }

booted() { xcrun simctl list devices booted | grep -m1 -oE '[A-F0-9-]{36}' || true; }
need_boot() { local u; u=$(booted); [[ -n "$u" ]] || { echo "No booted simulator. Run: $0 boot" >&2; exit 1; }; echo "$u"; }

case "${1:-help}" in
  boot)
    name="${2:-iPhone 18 Pro Max (27.2)}"
    case "$name" in
      *27.2*) udid=9528907F-D0BC-4067-B428-EDBCA3BD6776 ;;
      *) udid=$(xcrun simctl list devices available | grep -m1 "$name" | grep -oE '[A-F0-9-]{36}') ;;
    esac
    [[ -n "${udid:-}" ]] || { echo "No device matching '$name'" >&2; exit 1; }
    xcrun simctl boot "$udid" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b
    xcrun simctl status_bar "$udid" override --time "9:41" --batteryLevel 100 --wifiBars 3 --cellularBars 3
    xcrun simctl spawn "$udid" defaults write com.apple.iphonesimulator ConnectHardwareKeyboard 0 2>/dev/null || true
    echo "Booted $name ($udid)"
    ;;
  build)
    xcodebuild -project "$PROJ" -scheme "$SCHEME" \
      -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" \
      -configuration Debug build 2>&1 | tail -3
    ;;
  install)
    udid=$(need_boot)
    xcrun simctl install "$udid" "$DD/Build/Products/Debug-iphonesimulator/Pronto.app"
    echo "Installed on $udid"
    ;;
  launch)
    udid=$(need_boot)
    [[ -n "${2:-}" ]] && xcrun simctl openurl "$udid" "$2" || xcrun simctl launch "$udid" "$BUNDLE"
    ;;
  reload) "$0" build && "$0" install && "$0" launch "${2:-}" ;;
  shot) mkdir -p "$(dirname "${2:-$DD/last-shot.png}")" && xcrun simctl io "$(need_boot)" screenshot "${2:-$DD/last-shot.png}" 2>/dev/null >/dev/null && echo "${2:-$DD/last-shot.png}" ;;
  drive) leaf sim snapshot "${2:--i}" ;;
  tap) leaf sim tap "$2" "$3" ;;
  fixtures) exec node scripts/serve-qa-fixtures.mjs 16789 ;;
  clean) rm -rf "$DD" ;;
  *) grep '^#   ' "$0" | sed 's/^#   //' ;;
esac

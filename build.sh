#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
output="${1:-$source_dir/Pomini.app}"
staging_dir="$(mktemp -d "$(dirname "$output")/.pomodoro-build.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
app="$staging_dir/Pomini.app"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$source_dir/Info.plist" "$app/Contents/Info.plist"
xcrun clang -O2 -fobjc-arc -Wall -Wextra -Werror -framework AppKit -framework ImageIO \
    "$source_dir/assets/render-icon.m" -o "$staging_dir/render-icon"
"$staging_dir/render-icon" "$source_dir/assets/Pomini.svg" "$app/Contents/Resources/AppIcon.icns"

xcrun clang -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 \
    -O2 -fobjc-arc -Wall -Wextra -Werror -Wno-unused-parameter \
    -framework AppKit -framework UserNotifications \
    "$source_dir/main.m" "$source_dir/PomodoroTimer.m" \
    -o "$app/Contents/MacOS/Pomodoro"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

if [[ -e "$output" ]]; then
    app_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")"
    existing_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$output/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$existing_id" != "$app_id" && "$existing_id" != "local.yami.pomodoro" ]]; then
        printf 'Output already exists: %s\n' "$output" >&2
        exit 1
    fi
    mv "$output" "$staging_dir/previous.app"
fi
if ! mv "$app" "$output"; then
    if [[ -e "$staging_dir/previous.app" ]]; then
        mv "$staging_dir/previous.app" "$output"
    fi
    exit 1
fi
printf '%s\n' "$output"

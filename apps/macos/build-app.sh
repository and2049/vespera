#!/bin/zsh
# VESPERA_SIGN_IDENTITY (and optionally VESPERA_SIGN_KEYCHAIN) select the code-signing identity;
# without them the bundle is signed ad hoc. Only a build with VESPERA_VERSION keeps the update feed.
set -eu
root="${0:A:h:h:h}"
configuration="${VESPERA_CONFIGURATION:-debug}"
sign=(codesign --force --timestamp=none --sign "${VESPERA_SIGN_IDENTITY:--}")
if [[ -n "${VESPERA_SIGN_KEYCHAIN:-}" ]]; then
  sign+=(--keychain "$VESPERA_SIGN_KEYCHAIN")
fi
cmake --build "$root/build/$configuration" --target vespera_app_audio
swift build --package-path "$root/apps/macos" -c "$configuration"
bin="$(swift build --package-path "$root/apps/macos" -c "$configuration" --show-bin-path)"
staging="$(mktemp -d "$root/build/vespera-app.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/vespera.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin/vespera" "$app/Contents/MacOS/"
plist="$app/Contents/Info.plist"
cp "$root/apps/macos/Info.plist" "$plist"
if [[ -n "${VESPERA_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $VESPERA_VERSION" \
    -c "Set :CFBundleVersion $VESPERA_VERSION" "$plist"
else
  /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$plist"
fi
cp "$root/build/$configuration/libvespera_app_audio.dylib" "$app/Contents/MacOS/"
sparkle="$app/Contents/Frameworks/Sparkle.framework"
ditto "$bin/Sparkle.framework" "$sparkle"
# The app is not sandboxed, so Sparkle installs through Autoupdate and needs no XPC services.
rm -rf "$sparkle/XPCServices" "$sparkle/Versions/B/XPCServices"
ditto "$bin/VesperaUI_VesperaUI.bundle" "$app/Contents/Resources/VesperaUI_VesperaUI.bundle"
xcrun actool "$root/apps/macos/AppIcon.icon" --compile "$app/Contents/Resources" --platform macosx \
  --minimum-deployment-target 14.0 --app-icon AppIcon \
  --output-partial-info-plist "$staging/icon.plist" --errors --warnings > /dev/null
"${sign[@]}" -o runtime "$sparkle/Versions/B/Autoupdate"
"${sign[@]}" -o runtime "$sparkle/Versions/B/Updater.app"
"${sign[@]}" -o runtime "$sparkle"
"${sign[@]}" "$app/Contents/MacOS/libvespera_app_audio.dylib"
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
rm -rf "$root/build/vespera.app"
mv "$app" "$root/build/vespera.app"
echo "$root/build/vespera.app"

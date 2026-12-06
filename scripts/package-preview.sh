#!/bin/bash
# Build and verify an ad-hoc macOS preview. All artifacts stay local.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
version=$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)
build=$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+-(alpha|beta|rc)\.[0-9]+$ ]] || {
    echo "Expected a prerelease version in project.yml" >&2; exit 1
}
if [[ $# == 0 ]]; then
    mkdir -p dist
    output=$(mktemp -d "$root/dist/preview.XXXXXXXX")
elif [[ $# == 1 ]]; then
    mkdir -p "$1"
    output=$(cd "$1" && pwd)
    [[ -z "$(ls -A "$output")" ]] || { echo "Choose an empty output directory" >&2; exit 1; }
else
    echo "Usage: $0 [empty-output-directory]" >&2; exit 1
fi
packages=${PREVIEW_PACKAGES:-"$output/packages"}
mkdir -p "$packages" "$output/assets" "$output/stage" "$output/mount"
packages=$(cd "$packages" && pwd)
assets="$output/assets"
zip="$assets/Mindscape-$version.zip"
dmg="$assets/Mindscape-$version.dmg"

xcodegen generate
project=(-project Mindscape.xcodeproj -scheme Mindscape -clonedSourcePackagesDirPath "$packages")
xcodebuild -resolvePackageDependencies "${project[@]}" -skipPackageUpdates
sparkle="$packages/artifacts/sparkle/Sparkle"
key=${MINDSCAPE_UPDATE_PUBLIC_KEY:-}
if [[ -z "$key" ]]; then
    : "${SPARKLE_ACCOUNT:?Specify SPARKLE_ACCOUNT or MINDSCAPE_UPDATE_PUBLIC_KEY for the preview feed}"
    key=$("$sparkle/bin/generate_keys" --account "$SPARKLE_ACCOUNT" -p)
fi
[[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || { echo "Invalid Sparkle update public key" >&2; exit 1; }

xcodebuild build "${project[@]}" -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$output/build" -disableAutomaticPackageResolution \
    ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64' CODE_SIGNING_ALLOWED=NO ENABLE_HARDENED_RUNTIME=NO \
    "MINDSCAPE_UPDATE_PUBLIC_KEY=$key"
product="$output/build/Build/Products/Release"
app="$product/Mindscape.app"
cli="$product/mindscape"
framework="$app/Contents/Frameworks/Sparkle.framework"
vendor="$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
codesign --verify --deep --strict --all-architectures "$vendor"
# Xcode's embed phase can strip headers/resources from the framework. Restore the
# complete upstream bundle so its signatures and the updater/XPC helpers survive.
mv "$framework" "$output/xcode-embedded-Sparkle.framework"
ditto "$vendor" "$framework"
codesign --force --sign - --timestamp=none "$cli"
codesign --force --sign - --timestamp=none "$app"
for component in "$app" "$framework" "$cli"; do
    codesign --verify --deep --strict --all-architectures "$component"
done
for executable in "$app/Contents/MacOS/Mindscape" "$cli"; do
    lipo -archs "$executable" | python3 -c 'import sys; sys.exit(set(sys.stdin.read().split()) != {"arm64", "x86_64"})'
done
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist"; }
[[ "$(plist_value CFBundleShortVersionString)" == "$version" && "$(plist_value CFBundleVersion)" == "$build" ]]
[[ "$(plist_value CFBundleIdentifier)" == com.youyanping.mindscape ]]
[[ "$(plist_value SUFeedURL)" == "https://raw.githubusercontent.com/pachi-33/Mindscape/main/updates/appcast.xml" ]]
[[ "$(plist_value SUPublicEDKey)" == "$key" ]]

ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
(cd "$product" && zip -q -X "$assets/mindscape-cli-$version-macos.zip" mindscape)
ditto -x -k "$assets/mindscape-cli-$version-macos.zip" "$output/cli-check"
"$output/cli-check/mindscape" --help > "$output/cli-help.txt"
grep -q 'mindscape line add' "$output/cli-help.txt"
bash "$root/scripts/smoke-test-preview.sh" "$zip"

ditto "$app" "$output/stage/Mindscape.app"
ln -s /Applications "$output/stage/Applications"
hdiutil create -volname "Mindscape $version" -srcfolder "$output/stage" -format UDZO "$dmg"
hdiutil verify "$dmg"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$output/mount" "$dmg" >/dev/null
trap 'hdiutil detach "$output/mount" >/dev/null' EXIT
[[ "$(readlink "$output/mount/Applications")" == /Applications ]]
codesign --verify --deep --strict --all-architectures "$output/mount/Mindscape.app"
bash "$root/scripts/smoke-test-preview.sh" "$output/mount/Mindscape.app"
hdiutil detach "$output/mount" >/dev/null
trap - EXIT
(cd "$assets" && shasum -a 256 "Mindscape-$version.dmg" > "Mindscape-$version.dmg.sha256")
printf 'Verified preview artifacts in %s\n' "$assets"

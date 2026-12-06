#!/bin/bash
# Negative control for CI: a valid bundle signature does not guarantee dyld can load the app.
set -euo pipefail
if [[ $# != 1 || ! -f "$1" || "$1" != *.zip ]]; then
    echo 'Usage: test-preview-launch-regression.sh <packaged-preview.zip>' >&2
    exit 2
fi
scripts=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d /tmp/mindscape-launch-regression.XXXXXX)
trap 'rm -rf "$work"' EXIT
ulimit -c 0
ditto -x -k "$1" "$work"
app="$work/Mindscape.app"
host="$app/Contents/MacOS/Mindscape"
framework="$app/Contents/Frameworks/Sparkle.framework"
log="$work/smoke.log"

check_static() {
    codesign --verify --deep --strict --all-architectures "$app"
    codesign --verify --deep --strict --all-architectures "$framework"
    for binary in "$host" "$framework/Sparkle"; do
        lipo -archs "$binary" | python3 -c 'import sys; sys.exit(set(sys.stdin.read().split()) != {"arm64", "x86_64"})'
    done
}

check_dyld_failure() {
    local library=$1
    if ! grep -Fq "Library not loaded: $library" "$log" ||
       ! grep -Eq 'Packaged startup failed for .* \(exit -[0-9]+\)' "$log"; then
        cat "$log" >&2
        echo "Expected the packaged process to terminate loading $library" >&2
        exit 1
    fi
    echo "Verified static signatures and both slices; the launch gate caught dyld rejecting $library."
}

check_host_rejection() {
    local slices=$1
    check_static
    if bash "$scripts/smoke-test-preview.sh" "$app" >"$log" 2>&1 ||
       ! grep -Fxq "Unsupported ad-hoc hardened-runtime host signature: $slices" "$log"; then
        cat "$log" >&2
        echo "Expected the pre-launch signature check to reject $slices" >&2
        exit 1
    fi
    echo "Verified pre-launch rejection of the ad-hoc hardened-runtime host for $slices."
}

# Verify the actual headless entry point and native environment before changing the disposable copy.
check_static
bash "$scripts/smoke-test-preview.sh" "$app"

# beta.8 signed the host ad hoc with hardened runtime, enabling library validation.
# Give the disposable framework and host those flags without changing installed software.
codesign --force --timestamp=none --sign - --options runtime "$framework"
codesign --force --timestamp=none --sign - --options 0 "$app"
cp "$host" "$work/allowed"
codesign --force --timestamp=none --sign - --options runtime "$app"
cp "$host" "$work/rejected"
check_host_rejection 'arm64, x86_64'

# Check each signature independently, including when only the non-native slice is affected.
for bad in arm64 x86_64; do
    good=arm64
    if [[ "$bad" == arm64 ]]; then good=x86_64; fi
    lipo "$work/rejected" -thin "$bad" -output "$work/bad-slice"
    lipo "$work/allowed" -thin "$good" -output "$work/good-slice"
    lipo -create "$work/bad-slice" "$work/good-slice" -output "$work/mixed"
    mv "$work/mixed" "$host"
    check_host_rejection "$bad"
done

sparkle_load='@rpath/Sparkle.framework/Versions/B/Sparkle'

# Enforce an OS-independent regression control using an unresolved load command.
# The real framework remains in the bundle, so the complete bundle still passes codesign.
missing_load='@rpath/Missing.framework/Versions/B/Missing'
install_name_tool -change "$sparkle_load" "$missing_load" "$host"
codesign --force --timestamp=none --sign - --options 0 "$app"
check_static
if bash "$scripts/smoke-test-preview.sh" "$app" >"$log" 2>&1; then
    echo "Launch gate accepted an executable requiring $missing_load" >&2
    exit 1
fi
check_dyld_failure "$missing_load"

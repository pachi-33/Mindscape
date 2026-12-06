#!/bin/bash
# Exercise the shipped executable without opening a window or the user's document store.
set -euo pipefail
if [[ $# != 1 ]]; then
    echo 'Usage: smoke-test-preview.sh <release.zip | extracted.app>' >&2
    exit 2
fi
work=$(mktemp -d /tmp/mindscape-launch.XXXXXX)
trap 'rm -rf "$work"' EXIT
app="$work/package/Mindscape.app"
mkdir -p "$work/package" "$work/profile" "$work/tmp"
case "$1" in
    *.zip) /usr/bin/ditto -x -k "$1" "$work/package" ;;
    *.app) /usr/bin/ditto "$1" "$app" ;;
    *) echo 'Expected a release ZIP or app bundle' >&2; exit 2 ;;
esac

python3 - "$app" "$work" <<'PY'
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

app, work = map(Path, sys.argv[1:])
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
binary = app / 'Contents/MacOS' / info['CFBundleExecutable']
subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', '--all-architectures', str(app)], check=True)

# kSecCodeSignatureAdhoc and kSecCodeSignatureRuntime from Security/CSCommon.h.
# Some macOS hosts allow this combination while others reject Sparkle at startup.
ad_hoc = 0x0002
hardened_runtime = 0x10000
rejected = []
for arch in ('arm64', 'x86_64'):
    details = subprocess.run(
        ['/usr/bin/codesign', '--display', '--verbose=2', '--arch', arch, str(binary)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=dict(os.environ, LC_ALL='C'))
    match = re.search(r'^CodeDirectory\b[^\n]*\bflags=0x([0-9a-fA-F]+)\b', details.stdout, re.MULTILINE)
    if details.returncode != 0 or not match:
        sys.exit(f'Cannot read host CodeDirectory flags for {arch}.')
    flags = int(match[1], 16)
    if flags & ad_hoc and flags & hardened_runtime:
        rejected.append(arch)
if rejected:
    sys.exit('Unsupported ad-hoc hardened-runtime host signature: ' + ', '.join(rejected))

if info.get('MindscapePackagedStartupCheckVersion') != 1:
    sys.exit('Unsupported packaged startup check; app was not launched.')
env = {key: value for key, value in os.environ.items() if not key.startswith('DYLD_')}
env.update(CFFIXED_USER_HOME=str(work / 'profile'), TMPDIR=str(work / 'tmp'))
result = subprocess.run([str(binary), '--verify-packaged-startup'], cwd=work, env=env,
                        stdout=subprocess.PIPE, timeout=30, text=True)
if result.returncode != 0 or result.stdout.strip() != 'Mindscape packaged startup verified':
    sys.exit(f'Packaged startup failed for {info["CFBundleShortVersionString"]} (exit {result.returncode}).')
print(f'Packaged startup passed for {info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]}): '
      'native launch, isolated SQLite reopen, three-node navigation-line layout and offscreen PDF.')
PY

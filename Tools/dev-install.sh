#!/bin/bash
# Builds a debug copy of GuardDog, puts it in /Applications (the only place macOS lets it install its network filter)
# and opens it there, asking it to install its filter again so the new build's replaces the one macOS is running. Then
# it shows GuardDog's log messages until Control-C.
#
#   Tools/dev-install.sh            build, install, open, and show the logs
#   Tools/dev-install.sh --no-logs  the same, without the logs
#
# Debug builds must be signed by a team (see Config/Debug.xcconfig). The first time, macOS asks you to allow the
# filter in System Settings ▸ General ▸ Login Items & Extensions ▸ Network Extensions, and then whether GuardDog may
# filter network content: allow both.
set -euo pipefail

cd "$(dirname "$0")/.."
fail() { echo "dev-install: $*" >&2; exit 1; }
LOGS=true
for arg in "$@"; do
    case "$arg" in
        --no-logs) LOGS=false ;;
        *) fail "unknown argument \"$arg\". Use --no-logs, or nothing." ;;
    esac
done
grep -qs "^ *DEVELOPMENT_TEAM *= *[A-Z0-9]" Config/Signing.xcconfig \
    || fail "debug builds must be signed by a team: put DEVELOPMENT_TEAM in Config/Signing.xcconfig (see Config/Debug.xcconfig)"

mkdir -p build
DERIVED="$PWD/build/DerivedData"
echo "Building GuardDog…"
if ! xcodebuild -project GuardDog.xcodeproj -scheme GuardDog -configuration Debug -derivedDataPath "$DERIVED" \
        -allowProvisioningUpdates GUARDDOG_INSTALL_DEBUG=NO build > build/dev-install.log 2>&1; then
    grep -E "error:" build/dev-install.log | sort -u || tail -40 build/dev-install.log
    fail "the build failed. The full log is in build/dev-install.log"
fi
APP="$DERIVED/Build/Products/Debug/GuardDog.app"

# The copy that's open, and its helper, make way for the new one.
if pgrep -xq GuardDog || pgrep -xq "GuardDog Helper"; then
    echo "Quitting GuardDog…"
    pkill -x GuardDog 2>/dev/null || true
    pkill -x "GuardDog Helper" 2>/dev/null || true
    for _ in $(seq 20); do pgrep -xq GuardDog || break; sleep 0.25; done
fi

echo "Copying it into /Applications…"
STAGING=$(mktemp -d "${TMPDIR:-/tmp}/GuardDog.XXXXXX")
ditto "$APP" "$STAGING/GuardDog.app"
rm -rf /Applications/GuardDog.app
mv "$STAGING/GuardDog.app" /Applications/GuardDog.app
rmdir "$STAGING"

echo "Opening /Applications/GuardDog.app, which installs its network filter again."
open -a /Applications/GuardDog.app --args -GDReinstallFilter YES
if $LOGS; then
    echo "GuardDog's log messages follow (Control-C stops them; GuardDog keeps running)."
    exec Tools/logs.sh
fi

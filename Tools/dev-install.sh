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
# filter network content: allow both. The first time too, and whenever the build changes GuardDog Helper's launch
# agent, sudo asks for your password to install the agent in /Library/LaunchAgents and the guarddog command in
# /usr/local/bin, as GuardDog's installer does. GuardDog Helper is stopped while the app is replaced, and opened again
# from the new build, so macOS checks the new build's signature rather than the old one's.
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

# GuardDog Helper's launch agent leaves this session until the new build is in place. launchd keeps the helper open while
# it's at its place in /Applications, so it would open the new build's helper as soon as it's there, under the launch
# constraint macOS set for the old build, and macOS would stop it as a code signing violation. Opening the agent again
# below gives the new build a constraint of its own. Taking it out also stops the helper.
AGENT_LABEL=com.pugglesoft.GuardDog.HelperAgent
AGENT=/Library/LaunchAgents/$AGENT_LABEL.plist
DOMAIN="gui/$(id -u)"
if launchctl print "$DOMAIN/$AGENT_LABEL" > /dev/null 2>&1; then
    echo "Stopping GuardDog Helper until the new build is in place…"
    launchctl bootout "$DOMAIN/$AGENT_LABEL" > /dev/null 2>&1 || true
fi

# The copy that's open, and any helper GuardDog opened itself, make way for the new one.
if pgrep -xq GuardDog || pgrep -xq "GuardDog Helper"; then
    echo "Quitting GuardDog…"
    pkill -x GuardDog 2>/dev/null || true
    pkill -x "GuardDog Helper" 2>/dev/null || true
    for _ in $(seq 20); do pgrep -xq GuardDog || break; sleep 0.25; done
fi

echo "Copying it into /Applications…"
STAGING=$(mktemp -d "${TMPDIR:-/tmp}/GuardDog.XXXXXX")
ditto "$APP" "$STAGING/GuardDog.app"
# A copy GuardDog's installer put there belongs to root, and only root can take it away.
if [ -e /Applications/GuardDog.app ] && [ ! -O /Applications/GuardDog.app ]; then
    echo "The copy in /Applications came from GuardDog's installer and belongs to root: sudo asks for your password to replace it."
    sudo rm -rf /Applications/GuardDog.app || { rm -rf "$STAGING"; fail "the installed copy couldn't be replaced"; }
fi
rm -rf /Applications/GuardDog.app
mv "$STAGING/GuardDog.app" /Applications/GuardDog.app
rmdir "$STAGING"

# GuardDog Helper runs from the launch agent GuardDog's installer puts in /Library/LaunchAgents, taken out of this
# session above. The installer also links /usr/local/bin/guarddog to the app's command-line tool. When the agent there is
# missing or isn't this build's, or the link is missing or leads elsewhere, the installer's own postinstall script
# installs both and opens the new helper: only root can change those folders, which is why sudo asks for your password.
# (A file that isn't a link stays where it is, and isn't asked about again.) Otherwise the agent goes back into this
# session, which opens the new build's helper; should launchd not take it, the postinstall script does it, with sudo.
COMMAND_LINK=/usr/local/bin/guarddog
TOOL=/Applications/GuardDog.app/Contents/Helpers/guarddog
missing=()
cmp -s "/Applications/GuardDog.app/Contents/Resources/$AGENT_LABEL.plist" "$AGENT" \
    || missing+=("GuardDog Helper's launch agent in /Library/LaunchAgents")
if { [ -L "$COMMAND_LINK" ] && [ "$(readlink "$COMMAND_LINK")" != "$TOOL" ]; } || { [ ! -L "$COMMAND_LINK" ] && [ ! -e "$COMMAND_LINK" ]; }; then
    missing+=("the guarddog command in /usr/local/bin")
fi
run_postinstall() {
    sudo /bin/sh Installer/scripts/postinstall "" /Applications / \
        || echo "dev-install: the postinstall script didn't run, so GuardDog Helper and the guarddog command may be the old build's or missing" >&2
}
if [ ${#missing[@]} -gt 0 ]; then
    echo "Installing $(printf '%s and ' "${missing[@]}" | sed 's/ and $//'), which only root can change: sudo asks for your password."
    run_postinstall
else
    echo "Opening GuardDog Helper again from the new build…"
    # launchd can still be letting the old helper go for a moment, so it's asked again.
    opened=false
    for _ in 1 2 3; do
        if launchctl bootstrap "$DOMAIN" "$AGENT" > /dev/null 2>&1; then
            opened=true
            break
        fi
        sleep 1
    done
    if ! $opened; then
        echo "launchd didn't take GuardDog Helper's launch agent back from you: sudo asks for your password to open it with GuardDog's postinstall script."
        run_postinstall
    fi
fi

echo "Opening /Applications/GuardDog.app, which installs its network filter again."
open -a /Applications/GuardDog.app --args -GDReinstallFilter YES
if $LOGS; then
    echo "GuardDog's log messages follow (Control-C stops them; GuardDog keeps running)."
    exec Tools/logs.sh
fi

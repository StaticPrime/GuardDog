#!/bin/bash
# Builds build/GuardDog.pkg, an installer that puts GuardDog.app in /Applications for all users and installs the launch
# agent that keeps GuardDog Helper open for everyone who logs in, and build/GuardDog.dSYM.zip, the debug symbols of the
# app and its network filter, for reading crash reports from that build.
#
#   Tools/make-installer.sh
#
# By default the app is ad-hoc signed and the installer is unsigned. That builds, but macOS runs GuardDog's network
# filter only when it's signed with a Developer ID and a provisioning profile that allows it, so such a copy shows its
# windows and can't watch anything. To sign for distribution, set these first (the release workflow does this on
# GitHub):
#
#   DEVELOPER_ID_APPLICATION      the identity that signs the app, "Developer ID Application: Name (TEAMID)"
#   DEVELOPER_ID_INSTALLER        the identity that signs the installer, "Developer ID Installer: Name (TEAMID)"
#   DEVELOPER_ID_PROFILE_APP      a Developer ID provisioning profile for com.pugglesoft.GuardDog that allows Network
#                                 Extensions (content filter) and System Extension
#   DEVELOPER_ID_PROFILE_FILTER   a Developer ID provisioning profile for com.pugglesoft.GuardDog.Filter that allows
#                                 Network Extensions (content filter)
#
# To also notarize the signed installer with Apple and staple the ticket to it, set either
#
#   NOTARY_PROFILE                a profile saved with `xcrun notarytool store-credentials`, or
#   NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER_ID
#                                 an App Store Connect API key: the .p8 file, its key ID and its issuer ID
set -euo pipefail

cd "$(dirname "$0")/.."
WORK="$PWD/build/Installer"
OUTPUT="$PWD/build/GuardDog.pkg"
SYMBOLS="$PWD/build/GuardDog.dSYM.zip"
fail() { echo "make-installer: $*" >&2; exit 1; }

NOTARIZE=false
if [ -n "${NOTARY_PROFILE:-}" ] || [ -n "${NOTARY_KEY_PATH:-}" ]; then
    NOTARIZE=true
    [ -n "${DEVELOPER_ID_APPLICATION:-}" ] && [ -n "${DEVELOPER_ID_INSTALLER:-}" ] \
        || fail "notarizing needs both DEVELOPER_ID_APPLICATION and DEVELOPER_ID_INSTALLER"
    if [ -z "${NOTARY_PROFILE:-}" ]; then
        [ -f "$NOTARY_KEY_PATH" ] && [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ] \
            || fail "an API key needs NOTARY_KEY_PATH (an existing .p8 file), NOTARY_KEY_ID and NOTARY_ISSUER_ID"
    fi
fi
if [ -n "${DEVELOPER_ID_APPLICATION:-}" ]; then
    [ -n "${DEVELOPER_ID_PROFILE_APP:-}" ] && [ -n "${DEVELOPER_ID_PROFILE_FILTER:-}" ] \
        || fail "signing with a Developer ID needs DEVELOPER_ID_PROFILE_APP and DEVELOPER_ID_PROFILE_FILTER: without them macOS won't run the network filter"
fi

rm -rf "$WORK" "$OUTPUT" "$SYMBOLS"
mkdir -p "$WORK/root" "$WORK/packages"

# 1. A Release archive of the app, for Macs with Apple silicon. The build log is only shown if it fails.
echo "Building GuardDog.app…"
if ! xcodebuild -project GuardDog.xcodeproj -scheme GuardDog -configuration Release \
        -derivedDataPath "$WORK/DerivedData" -archivePath "$WORK/GuardDog.xcarchive" \
        ARCHS=arm64 ONLY_ACTIVE_ARCH=NO archive > "$WORK/build.log" 2>&1; then
    grep -E "error:|\*\* ARCHIVE FAILED" "$WORK/build.log" || tail -40 "$WORK/build.log"
    echo "The build failed. The full log is in $WORK/build.log" >&2
    exit 1
fi
APP="$WORK/GuardDog.xcarchive/Products/Applications/GuardDog.app"
codesign --verify --strict --deep "$APP"

# What must be inside: the network filter, the helper and the launch agents that start it, the update installer, the
# command-line tool, and the widgets.
FILTER="$APP/Contents/Library/SystemExtensions/com.pugglesoft.GuardDog.Filter.systemextension"
HELPER="$APP/Contents/Library/LoginItems/GuardDog Helper.app"
AGENT="$APP/Contents/Library/LaunchAgents/com.pugglesoft.GuardDog.Helper.plist"
HELPER_AGENT_LABEL=com.pugglesoft.GuardDog.HelperAgent
HELPER_AGENT="$APP/Contents/Resources/$HELPER_AGENT_LABEL.plist"
SCRIPTS="$PWD/Installer/scripts"
INSTALLER_SERVICE="$APP/Contents/XPCServices/UpdateInstaller.xpc"
TOOL="$APP/Contents/Helpers/guarddog"
TOOL_IDENTIFIER=com.pugglesoft.GuardDog.cli
WIDGETS="$APP/Contents/PlugIns/GuardDogWidgets.appex"
WIDGETS_IDENTIFIER=com.pugglesoft.GuardDog.Widgets
[ -d "$FILTER" ] || fail "the app has no network filter ($FILTER)"
[ -d "$HELPER" ] || fail "the app has no helper ($HELPER)"
# The launch agent versions before 1.0.2 registered from inside the app: the app needs it to take that registration
# back.
[ -f "$AGENT" ] || fail "the app has no launch agent for its helper ($AGENT)"
PROGRAM=$(/usr/libexec/PlistBuddy -c "Print :BundleProgram" "$AGENT" 2>/dev/null) || fail "the helper's launch agent names no program"
[ -x "$APP/$PROGRAM" ] || fail "the helper's launch agent starts $PROGRAM, which isn't in the app"
# The launch agent the installer's postinstall script puts in /Library/LaunchAgents, which keeps the helper open for
# everyone, from GuardDog in /Applications. The archive keeps the app in Products/Applications, so the program it names
# is found from there.
[ -f "$HELPER_AGENT" ] || fail "the app has no launch agent for the installer to install ($HELPER_AGENT)"
plutil -lint -s "$HELPER_AGENT" > /dev/null || fail "the installer's launch agent isn't a property list ($HELPER_AGENT)"
[ "$(/usr/libexec/PlistBuddy -c "Print :Label" "$HELPER_AGENT" 2>/dev/null)" = "$HELPER_AGENT_LABEL" ] \
    || fail "the installer's launch agent isn't labelled $HELPER_AGENT_LABEL"
HELPER_PROGRAM=$(/usr/libexec/PlistBuddy -c "Print :Program" "$HELPER_AGENT" 2>/dev/null) || fail "the installer's launch agent names no program"
case "$HELPER_PROGRAM" in
    /Applications/GuardDog.app/*) ;;
    *) fail "the installer's launch agent starts $HELPER_PROGRAM, which isn't in /Applications/GuardDog.app" ;;
esac
[ -x "$(dirname "$APP")/${HELPER_PROGRAM#/Applications/}" ] || fail "the installer's launch agent starts $HELPER_PROGRAM, which isn't in the app"
plutil -extract KeepAlive.PathState xml1 -o - "$HELPER_AGENT" 2>/dev/null | grep -qF "<key>$HELPER_PROGRAM</key>" \
    || fail "the installer's launch agent doesn't keep the helper open while $HELPER_PROGRAM is there"
/usr/libexec/PlistBuddy -c "Print :MachServices:com.pugglesoft.GuardDog.Link" "$HELPER_AGENT" > /dev/null 2>&1 \
    || fail "the installer's launch agent doesn't offer HealthyPaws GuardDog's service"
[ -x "$SCRIPTS/postinstall" ] || fail "the installer has no postinstall script to install the launch agent ($SCRIPTS/postinstall)"
sh -n "$SCRIPTS/postinstall" || fail "the installer's postinstall script doesn't parse"
[ -x "$SCRIPTS/preinstall" ] || fail "the installer has no preinstall script to stop GuardDog Helper before the new app goes in ($SCRIPTS/preinstall)"
sh -n "$SCRIPTS/preinstall" || fail "the installer's preinstall script doesn't parse"
# The update installer service installs updates, which the app's sandbox can't: it must be there, and not sandboxed
# itself.
[ -d "$INSTALLER_SERVICE" ] || fail "the app has no update installer service ($INSTALLER_SERVICE)"
if codesign -d --entitlements - --xml "$INSTALLER_SERVICE" 2>/dev/null | grep -q "com.apple.security.app-sandbox"; then
    fail "the update installer service is sandboxed, so it couldn't install updates"
fi
# It must also run in the app's security session: in one of its own, macOS can't show the password dialog.
[ "$(/usr/libexec/PlistBuddy -c "Print :XPCService:JoinExistingSession" "$INSTALLER_SERVICE/Contents/Info.plist" 2>/dev/null)" = "true" ] \
    || fail "the update installer service doesn't join the app's session, so macOS couldn't ask for the password"
# The filter lets the command-line tool in by the identifier in its signature, which comes from the Info.plist built
# into it. The postinstall script links /usr/local/bin/guarddog to it, as the guarddog command.
signed_identifier() { codesign -dv "$1" 2>&1 | sed -n 's/^Identifier=//p'; }
[ -x "$TOOL" ] || fail "the app has no command-line tool ($TOOL)"
[ "$(signed_identifier "$TOOL")" = "$TOOL_IDENTIFIER" ] \
    || fail "the command-line tool isn't signed as $TOOL_IDENTIFIER, so the filter wouldn't let it in"
# The widgets: macOS loads an app extension only when it's sandboxed, and the filter lets them in by their identifier.
[ -d "$WIDGETS" ] || fail "the app has no widgets ($WIDGETS)"
codesign -d --entitlements - --xml "$WIDGETS" 2>/dev/null | grep -q "com.apple.security.app-sandbox" \
    || fail "the widgets aren't sandboxed, so macOS wouldn't load them"
[ "$(signed_identifier "$WIDGETS")" = "$WIDGETS_IDENTIFIER" ] \
    || fail "the widgets aren't signed as $WIDGETS_IDENTIFIER, so the filter wouldn't let them in"

# The debug symbols of the app and the filter, zipped beside the installer. Release builds are stripped, so a crash
# report from an installed copy shows only addresses; these name them. They fit this build alone, matched by the UUIDs
# of its binaries (which signing again below leaves as they are).
uuids() { dwarfdump --uuid "$1" 2>/dev/null | awk '{ print $2, $3 }' | sort; }
DSYMS="$WORK/GuardDog.xcarchive/dSYMs"
for pair in "GuardDog.app.dSYM:$APP/Contents/MacOS/GuardDog" \
            "com.pugglesoft.GuardDog.Filter.systemextension.dSYM:$FILTER/Contents/MacOS/com.pugglesoft.GuardDog.Filter"; do
    dsym="$DSYMS/${pair%%:*}" binary="${pair#*:}"
    found=$(uuids "$dsym" || true)
    [ -n "$found" ] && [ "$found" = "$(uuids "$binary" || true)" ] || fail "the archive has no debug symbols that match $(basename "$binary")"
done
mkdir -p "$WORK/symbols/GuardDog.dSYMs"
ditto "$DSYMS/GuardDog.app.dSYM" "$WORK/symbols/GuardDog.dSYMs/GuardDog.app.dSYM"
ditto "$DSYMS/com.pugglesoft.GuardDog.Filter.systemextension.dSYM" "$WORK/symbols/GuardDog.dSYMs/com.pugglesoft.GuardDog.Filter.systemextension.dSYM"
ditto -c -k --norsrc --noqtn --keepParent "$WORK/symbols/GuardDog.dSYMs" "$SYMBOLS"

info() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" 2>/dev/null; }
IDENTIFIER=$(info CFBundleIdentifier)
VERSION=$(info CFBundleShortVersionString)
MIN_OS=$(info LSMinimumSystemVersion)
HOST_ARCHS=$(lipo -archs "$APP/Contents/MacOS/GuardDog" | tr ' ' ',')

# Reads a provisioning profile, checks that it's for `bundle` and allows filtering network content and answering DNS
# lookups as a system extension (and, with `install`, installing one), and embeds it in the bundle. Sets PROFILE_TEAM.
embed_profile() {
    local file=$1 bundle=$2 identifier=$3 install=${4:-}
    local plist="$WORK/$identifier.profile.plist"
    [ -f "$file" ] || fail "the provisioning profile $file isn't a file"
    security cms -D -i "$file" > "$plist" 2>/dev/null || fail "$file can't be read as a provisioning profile"
    profile() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist" 2>/dev/null; }
    PROFILE_TEAM=$(profile TeamIdentifier:0) || fail "the provisioning profile for $identifier names no team"
    [ "$(profile Entitlements:com.apple.application-identifier)" = "$PROFILE_TEAM.$identifier" ] \
        || fail "the provisioning profile $file is for $(profile Entitlements:com.apple.application-identifier || echo "no app"), not $PROFILE_TEAM.$identifier"
    profile Entitlements:com.apple.developer.networking.networkextension | grep -q "content-filter-provider-systemextension" \
        || fail "the provisioning profile for $identifier doesn't allow a content filter (Network Extensions)"
    profile Entitlements:com.apple.developer.networking.networkextension | grep -q "dns-proxy-systemextension" \
        || fail "the provisioning profile for $identifier doesn't allow a DNS proxy (Network Extensions)"
    if [ -n "$install" ]; then
        [ "$(profile Entitlements:com.apple.developer.system-extension.install)" = "true" ] \
            || fail "the provisioning profile for $identifier doesn't allow installing system extensions"
    fi
    cp "$file" "$bundle/Contents/embedded.provisionprofile"
}

# A bundle's entitlements as the build gave them, for distribution: without the one that lets a debugger attach, and,
# for a part with a provisioning profile, with its identifier and team and what the profile grants it (the build is
# signed to run on this Mac only, which can't carry those): filtering network content and answering DNS lookups as a
# system extension, and for the app, installing one.
entitlements_for() {
    local bundle=$1 out=$2 identifier=${3:-} part=${4:-}
    codesign -d --entitlements - --xml "$bundle" > "$out" 2>/dev/null || true
    if [ ! -s "$out" ]; then
        printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
            '<plist version="1.0"><dict/></plist>' > "$out"
    fi
    entitle() { /usr/libexec/PlistBuddy -c "$1" "$out" > /dev/null; }
    entitle "Delete :com.apple.security.get-task-allow" 2> /dev/null || true
    [ -n "$identifier" ] || return 0
    for key in com.apple.application-identifier com.apple.developer.team-identifier \
               com.apple.developer.networking.networkextension com.apple.developer.system-extension.install; do
        entitle "Delete :$key" 2> /dev/null || true
    done
    entitle "Add :com.apple.application-identifier string $PROFILE_TEAM.$identifier"
    entitle "Add :com.apple.developer.team-identifier string $PROFILE_TEAM"
    entitle "Add :com.apple.developer.networking.networkextension array"
    entitle "Add :com.apple.developer.networking.networkextension:0 string content-filter-provider-systemextension"
    entitle "Add :com.apple.developer.networking.networkextension:1 string dns-proxy-systemextension"
    if [ "$part" = app ]; then entitle "Add :com.apple.developer.system-extension.install bool true"; fi
}

# Signs a bundle (or a lone executable) with the Developer ID, and, given one, the identifier its signature carries.
sign() {
    local bundle=$1 entitlements=$2 identifier=${3:-}
    local options=(--force --options runtime --timestamp)
    if [ -n "$identifier" ]; then options+=(--identifier "$identifier"); fi
    if [ "$(plutil -convert json -o - "$entitlements" 2>/dev/null || echo "{}")" != "{}" ]; then
        codesign "${options[@]}" --entitlements "$entitlements" --sign "$DEVELOPER_ID_APPLICATION" "$bundle"
    else
        codesign "${options[@]}" --sign "$DEVELOPER_ID_APPLICATION" "$bundle"
    fi
}

# 2. With a Developer ID, sign everything again for distribution: the hardened runtime, a secure timestamp, and the
#    entitlements the build gave each part, with the provisioning profiles the filter and the app need. Nested code is
#    signed first, so each signature seals the ones inside it: the filter, the helper, the update installer service,
#    the command-line tool, the widgets, and then the app. Every part's entitlements are read before anything is
#    signed again.
if [ -n "${DEVELOPER_ID_APPLICATION:-}" ]; then
    embed_profile "$DEVELOPER_ID_PROFILE_FILTER" "$FILTER" com.pugglesoft.GuardDog.Filter
    FILTER_TEAM=$PROFILE_TEAM
    embed_profile "$DEVELOPER_ID_PROFILE_APP" "$APP" "$IDENTIFIER" install
    [ "$PROFILE_TEAM" = "$FILTER_TEAM" ] || fail "the two provisioning profiles are for different teams ($PROFILE_TEAM and $FILTER_TEAM)"
    # The build put its team in the app group and the filter's XPC service name (GUARDDOG_TEAM_ID): it must be this one.
    grep -q "<string>$PROFILE_TEAM.com.pugglesoft.GuardDog</string>" <(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert xml1 -o - -) \
        || fail "the app was built for another team's app group: set GUARDDOG_TEAM_ID to $PROFILE_TEAM (Config/Release.xcconfig)"

    entitlements_for "$FILTER" "$WORK/filter.entitlements" com.pugglesoft.GuardDog.Filter filter
    entitlements_for "$HELPER" "$WORK/helper.entitlements"
    entitlements_for "$INSTALLER_SERVICE" "$WORK/service.entitlements"
    entitlements_for "$WIDGETS" "$WORK/widgets.entitlements"
    entitlements_for "$APP" "$WORK/app.entitlements" "$IDENTIFIER" app
    # The command-line tool asks only for the app group, to read and change the preferences the app and the helper
    # share: it isn't sandboxed, and a lone executable can't carry a provisioning profile to back the identifier
    # entitlement the build gives it. It's signed under its own identifier.
    plutil -create xml1 "$WORK/tool.entitlements"
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" \
        -c "Add :com.apple.security.application-groups:0 string $PROFILE_TEAM.com.pugglesoft.GuardDog" "$WORK/tool.entitlements" > /dev/null
    echo "Signing the network filter, the helper, the update installer service, the command-line tool and the widgets with the Developer ID…"
    sign "$FILTER" "$WORK/filter.entitlements"
    sign "$HELPER" "$WORK/helper.entitlements"
    sign "$INSTALLER_SERVICE" "$WORK/service.entitlements"
    sign "$TOOL" "$WORK/tool.entitlements" "$TOOL_IDENTIFIER"
    [ "$(signed_identifier "$TOOL")" = "$TOOL_IDENTIFIER" ] || fail "the command-line tool wasn't signed as $TOOL_IDENTIFIER"
    sign "$WIDGETS" "$WORK/widgets.entitlements"
    [ "$(signed_identifier "$WIDGETS")" = "$WIDGETS_IDENTIFIER" ] || fail "the widgets weren't signed as $WIDGETS_IDENTIFIER"
    echo "Signing GuardDog.app with the Developer ID…"
    sign "$APP" "$WORK/app.entitlements"
    codesign --verify --strict --deep "$APP"
fi

# 3. The app package. Installers normally update any other copy of an app they find on the disk
#    (in a build folder, say) instead of installing it where they should, so relocation is turned off. Its preinstall
#    script stops GuardDog Helper before the new app goes in, and its postinstall script installs the launch agent that
#    keeps GuardDog Helper open (Installer/scripts).
echo "Packaging…"
ditto "$APP" "$WORK/root/GuardDog.app"
pkgbuild --quiet --analyze --root "$WORK/root" "$WORK/components.plist"
index=0
while plutil -extract "$index" xml1 -o /dev/null "$WORK/components.plist" 2>/dev/null; do
    plutil -replace "$index.BundleIsRelocatable" -bool NO "$WORK/components.plist"
    index=$((index + 1))
done
pkgbuild --quiet --root "$WORK/root" --component-plist "$WORK/components.plist" --install-location /Applications \
    --scripts "$SCRIPTS" --identifier "$IDENTIFIER" --version "$VERSION" "$WORK/packages/GuardDogApp.pkg"

# 4. The installer: the startup disk only, macOS $MIN_OS or later, and Macs with Apple silicon only (Installer refuses
#    any other Mac). Signed when there's a Developer ID.
cat > "$WORK/Distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>GuardDog</title>
    <options customize="never" require-scripts="false" hostArchitectures="$HOST_ARCHS"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check>
        <allowed-os-versions>
            <os-version min="$MIN_OS"/>
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default">
            <line choice="$IDENTIFIER"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="$IDENTIFIER" visible="false">
        <pkg-ref id="$IDENTIFIER"/>
    </choice>
    <pkg-ref id="$IDENTIFIER" version="$VERSION" onConclusion="none">#GuardDogApp.pkg</pkg-ref>
</installer-gui-script>
EOF
if [ -n "${DEVELOPER_ID_INSTALLER:-}" ]; then
    echo "Signing the installer with the Developer ID…"
    productbuild --quiet --distribution "$WORK/Distribution.xml" --package-path "$WORK/packages" \
        --sign "$DEVELOPER_ID_INSTALLER" --timestamp "$OUTPUT"
    pkgutil --check-signature "$OUTPUT" > /dev/null
else
    productbuild --quiet --distribution "$WORK/Distribution.xml" --package-path "$WORK/packages" "$OUTPUT"
fi
# The installer must carry the scripts as they are in Installer/scripts: without the postinstall script GuardDog Helper
# wouldn't open, and without the preinstall script the old helper could start against the new app before it.
pkgutil --expand "$OUTPUT" "$WORK/expanded"
cmp -s "$SCRIPTS/postinstall" "$WORK/expanded/GuardDogApp.pkg/Scripts/postinstall" \
    && [ -x "$WORK/expanded/GuardDogApp.pkg/Scripts/postinstall" ] \
    || fail "the installer doesn't carry the postinstall script that installs GuardDog Helper's launch agent"
cmp -s "$SCRIPTS/preinstall" "$WORK/expanded/GuardDogApp.pkg/Scripts/preinstall" \
    && [ -x "$WORK/expanded/GuardDogApp.pkg/Scripts/preinstall" ] \
    || fail "the installer doesn't carry the preinstall script that stops GuardDog Helper before the new app goes in"

# 5. Notarization: Apple checks the installer and the app inside it, then the ticket is stapled to the
#    installer so Gatekeeper accepts it even offline.
notary() {
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool "$@" --keychain-profile "$NOTARY_PROFILE"
    else
        xcrun notarytool "$@" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID"
    fi
}
if $NOTARIZE; then
    echo "Notarizing with Apple (usually a few minutes)…"
    notary submit "$OUTPUT" --wait --timeout 1h --output-format json > "$WORK/notary.json" || true
    STATUS=$(plutil -extract status raw -o - "$WORK/notary.json" 2>/dev/null || echo "no answer")
    if [ "$STATUS" != Accepted ]; then
        SUBMISSION=$(plutil -extract id raw -o - "$WORK/notary.json" 2>/dev/null || true)
        [ -n "$SUBMISSION" ] && notary log "$SUBMISSION" "$WORK/notary-log.json" > /dev/null 2>&1 && cat "$WORK/notary-log.json"
        fail "notarization failed ($STATUS). Apple's answer is in $WORK/notary.json"
    fi
    xcrun stapler staple -q "$OUTPUT"
    xcrun stapler validate -q "$OUTPUT"
    spctl --assess --type install "$OUTPUT" 2>/dev/null || fail "Gatekeeper doesn't accept the notarized installer"
fi

if $NOTARIZE; then STATE="signed with the Developer ID and notarized"
elif [ -n "${DEVELOPER_ID_APPLICATION:-}" ] && [ -n "${DEVELOPER_ID_INSTALLER:-}" ]; then STATE="signed with the Developer ID, not notarized"
elif [ -n "${DEVELOPER_ID_APPLICATION:-}" ]; then STATE="app signed with the Developer ID, installer unsigned, not notarized"
elif [ -n "${DEVELOPER_ID_INSTALLER:-}" ]; then STATE="app ad-hoc signed, installer signed with the Developer ID, not notarized"
else STATE="ad-hoc signed, not notarized: its network filter won't run"
fi
echo "Built $OUTPUT (GuardDog $VERSION, $IDENTIFIER, $HOST_ARCHS, $STATE)"
echo "Its debug symbols, for reading crash reports from it: $SYMBOLS"

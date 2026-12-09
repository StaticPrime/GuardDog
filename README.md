# GuardDog

**Network security: see every app that talks to the outside world.**

GuardDog is a network monitor for the Mac. It shows you every connection your Mac makes and the app that made it: which apps are online, the hosts each one reaches and the ones that reach in, how much each sends and receives, and when. A browser that loads pages through a helper process is shown as the browser, with the helper named beside it, so you always know whose connection it is. Every app is identified by its code signature, not just its name, so you can see who signed it: Apple, the App Store, an identified developer, or nobody.

- Every app with a connection, live, with what it sent and received
- Every host an app reached, by name where macOS knows it, with its address, port and protocol
- Incoming connections listed apart from outgoing ones
- Who signed each app, and the helper process that connected for it
- Search across apps, hosts and addresses, and order by name, traffic, connections or last activity

GuardDog sees connections through a network filter that macOS runs apart from the app, so it keeps watching while the window is closed. It's free, needs no account and has no tracking. The app runs in the macOS app sandbox, and the only connection it makes itself is to GitHub as it opens, to see whether there's a new version. It runs on Macs with Apple silicon and macOS 14 Sonoma or later. It's written in Swift with AppKit and SwiftUI, and is part of the PuggleSoft family with [PuggleDocs](https://github.com/StaticPrime/PuggleDocs), [PuggleSheets](https://github.com/StaticPrime/PuggleSheets), [PuggleSlides](https://github.com/StaticPrime/PuggleSlides), [PugglePhotos](https://github.com/StaticPrime/PugglePhotos), [PMail](https://github.com/StaticPrime/PMail) and [PuggleDB](https://github.com/StaticPrime/PuggleDB).

## Features

### Setting up

- **One window to set it up.** The first time GuardDog opens, it explains what its network filter is and installs it when you click **Install Network Filter**. macOS then asks you twice: to allow the filter (System Settings ▸ General ▸ Login Items & Extensions ▸ Network Extensions, or Privacy & Security on macOS 14), and whether GuardDog may filter network content. A checklist shows where you are, **Open System Settings** goes straight to the right place, and GuardDog carries on by itself as soon as you allow it.
- **Applications only.** macOS runs a network filter only from an app in the Applications folder. A copy opened from anywhere else says so, with **Show GuardDog in Finder**.
- **Kept current.** When GuardDog opens with a newer filter than the one macOS is running (after an update), it replaces it without asking you again.
- **Turned off elsewhere.** If the filter is turned off in System Settings, GuardDog says so and offers **Turn On Filter**. If the filter stops answering, GuardDog says what went wrong and offers **Reinstall Filter**.
- The toolbar's status shows the filter's state at all times: **Watching** in green when all is well.

### The Monitor

- **Apps.** The sidebar lists every app with a connection, with its icon and a count of its open connections. **All Connections** shows them all; choosing an app shows only its own, opened.
- **Hosts.** Each app's row opens to show the hosts it reached: the name it asked for when macOS passes it on (a web browser's, an app's that connects through URLSession or Network.framework), else the address. Beside each host are its protocol and port, and the helper process that made the connection for the app ("via WebKit Networking"). Incoming connections are listed apart, with the address they came from.
- **Columns.** Connections (open and in all), Sent, Received and Last Active, for each app and each host. Click a column's title to order by it; the order is remembered.
- **Live.** Traffic is counted as it flows, every second while the window is open and every five seconds when it isn't, from what macOS reports for each connection; GuardDog never reads the traffic itself. Totals for everything sent and received sit above the list, and the window's subtitle says how many apps are online.
- **Search.** ⌘F searches apps, hosts, addresses and paths at once.
- **Inspector.** ⌃⌘I shows what's chosen: for an app, its name, who signed it, its identifier, where it is, its traffic and the helpers that connected for it; for a host, its name, address, whether it's on the internet or the local network, direction, port, protocol and the helper, its traffic and its latest connections.
- **Right-click** a row to copy its name, address or path, or show the app in Finder.

### Who's connecting

- An app is identified by its code signature: who signed it (Apple, the App Store, an identified developer, a development certificate, an ad-hoc signature, or no one) and its identifier, read once for each running process. An app inside another (a helper inside an app bundle) is shown as the app around it.
- When a process connects for another, as a browser's networking process does for the browser, the connection is the app's, and the process is named beside it.
- macOS's own programs, which aren't apps, go by their program's name ("mDNSResponder"); its helper processes by the part of their name after Apple's ("WebKit Networking").

### Your privacy

- GuardDog's network filter sees every connection's addresses, ports and the app that made it, and keeps them only in memory, for the Monitor. Nothing about your connections is written to disk or sent anywhere.
- The only thing GuardDog sends anywhere itself is a request to GitHub as it opens, asking whether there's a new version (and then, if one is to be installed, downloading it). It looks nothing up online about the hosts your apps reach.
- The filter talks only to GuardDog: macOS checks both ends are signed by GuardDog's developer before they exchange anything.

### Updates

- **Splash screen.** As it opens, GuardDog shows its logo while it asks GitHub whether there's a new version. If GitHub hasn't answered within 5 seconds, GuardDog opens without waiting for it.
- **Automatic Updates.** GuardDog ▸ Settings… (⌘,), on unless you turn it off. When GuardDog opens and there's a new version, the splash screen says "GuardDog is Updating" with a bar showing the download as it arrives, then an "Updating…" bar showing macOS's installer putting it in place, and the new version opens. macOS asks for an administrator's password to install it, as GuardDog is installed for everyone on the Mac. Cancelling the download or the password dialog opens GuardDog as it is, and that version isn't installed by itself again; the banner offers it instead.
- **Update banner.** With Automatic Updates off, a banner at the top of the window, under the toolbar, says when a new version is available. **Click Here** downloads and installs it the same way, then opens the new version in place of this one. **Dismiss** hides the banner until GuardDog next opens.
- **Checked before it's installed.** An update is installed only if it's the file the release describes (its size and SHA-256), signed by the same developer as the copy that's running, and notarized by Apple.

Help ▸ Keyboard Shortcuts (⌘/) lists every keyboard shortcut.

## Known limits

- GuardDog watches connections; it doesn't block any.
- Host names show when the app that connected gave macOS a name (browsers and most apps that use URLSession or Network.framework do). Connections made to an address, or by programs that look names up themselves, show the address.
- Traffic is counted from what macOS reports for each connection, every second or five, so a connection that opens and closes between two reports shows its traffic when it closes.
- Connections within the Mac itself (to 127.0.0.1 and ::1) aren't shown, and traffic that doesn't go through a socket, such as raw packets, isn't seen.
- The Monitor shows connections since the filter last started (when the Mac starts up, or the filter is installed again). A closed connection stays in the list for an hour; the filter keeps the last 2,000 for when GuardDog opens.
- macOS asks for your approval before the filter first runs, and again if it's reinstalled. Only one copy of GuardDog's filter can run, and it must come from GuardDog in the Applications folder.
- GuardDog's filter is sandboxed. If macOS ever refuses it a look at an app's signature, the app is shown as unknown and Settings says why.
- Removing GuardDog by dragging it to the Trash may leave its filter installed until the Mac restarts; turning it off in System Settings' Network settings (Filters, or VPN & Filters on macOS 14) stops it at once.
- The code that reads connections on macOS 14 and 15 differs from macOS 26 and later's, and has been checked only against the macOS SDK, not on a Mac running them.
- Installing an update takes an administrator's password, so someone who can't give one keeps the version they have (the banner keeps offering the new one).
- Updates go where the installer puts GuardDog, the Applications folder.

## Requirements

- A Mac with Apple silicon
- macOS 14 Sonoma or later
- Xcode 26 or later (developed with Xcode 27.2, Swift 6)
- An Apple developer team, to build it: macOS runs a network filter only when it's signed by a team, with a provisioning profile that allows it

## Building and running

GuardDog's network filter is a system extension, and macOS runs one only from an app in /Applications, signed by a team with a provisioning profile that lets it filter network content. So, unlike the other PuggleSoft apps, a debug build can't be signed to run on the Mac that built it. Put your team's ID in `Config/Signing.xcconfig`, which Git ignores:

```
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

Then build, install and open it with:

```sh
Tools/dev-install.sh
```

That builds the Debug app with automatic signing (which registers GuardDog's identifiers with your team and makes the development profiles the first time), copies it into /Applications, opens it asking it to install its filter again, so the new build's replaces the one macOS is running, and shows GuardDog's log messages until Control-C (`--no-logs` skips them). The first time, allow the filter in System Settings and click **Allow** when macOS asks whether GuardDog may filter network content. `Tools/logs.sh` shows the log messages on their own (`Tools/logs.sh --last 10m` the last ten minutes'), including what macOS's system extension service says about the filter; `systemextensionsctl list` lists the filters installed.

Or open `GuardDog.xcodeproj` in Xcode and run the **GuardDog** scheme: after each build it copies the app into /Applications and runs that copy. To leave /Applications alone, add `GUARDDOG_INSTALL_DEBUG = NO` to `Config/Signing.xcconfig`. Each debug build of the filter gets a build number of its own, so macOS replaces the running filter with it without needing developer mode.

The app and the filter are sandboxed and share an app group, which is how the app reaches the filter's XPC service. The helper (`GuardDog Helper.app`, inside the app) is too. The update installer inside the app (`UpdateInstaller.xpc`) isn't, since it installs updates in /Applications, which the sandbox can't change. Debug builds don't update themselves.

Without the filter, a debug build can show made-up traffic instead: `-GDSampleData YES` (see Tests).

### Installer

```sh
Tools/make-installer.sh
```

This builds `build/GuardDog.pkg`, which installs GuardDog.app in /Applications for all users (macOS asks for an administrator's password). The app runs on Macs with Apple silicon and macOS 14 or later, and Installer won't put it on an Intel Mac. Beside it goes `build/GuardDog.dSYM.zip`, the debug symbols of the app and its filter (see Reading a crash report below).

A local build is ad-hoc signed and the installer is unsigned, and macOS won't run that copy's network filter. To sign with a Developer ID, set the variables described at the top of `Tools/make-installer.sh` before running it: the Developer ID identities, and Developer ID provisioning profiles for the app (`com.pugglesoft.GuardDog`, with Network Extensions and System Extension) and for the filter (`com.pugglesoft.GuardDog.Filter`, with Network Extensions), made in the Apple Developer site's Certificates, Identifiers & Profiles. The script checks each profile, puts it inside the part it's for, gives each part the entitlements its profile allows and signs them from the inside out, then has the installer notarized if asked. Releases built on GitHub are signed and notarized this way when the repository has the Developer ID secrets (see below).

### Releasing a new version

```sh
Tools/release.sh           # a fix:          1.2.3 → 1.2.4
Tools/release.sh minor     # a minor update: 1.2.3 → 1.3.0
Tools/release.sh major     # a major update: 1.2.3 → 2.0.0
```

Run it on `main`, with everything committed and pushed. It raises the version and build number in the Xcode project, commits that as "Release version X.Y.Z", tags it `vX.Y.Z` and pushes both. The tag starts the Release workflow (`.github/workflows/release.yml`), which fetches the offline data the app is built with, builds the installer with `Tools/make-installer.sh` on a Mac, and publishes it as a GitHub release, with `update.json` beside it for the app's update check and `GuardDog.dSYM.zip` for reading crash reports. Add `--dry-run` to see the next version without changing anything. Run the tests first: the script doesn't.

With these repository secrets the installer is signed with the Developer ID and notarized: `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD` (a .p12 holding the Developer ID Application and Developer ID Installer certificates with their keys), `NOTARY_API_KEY`, `NOTARY_KEY_ID` and `NOTARY_ISSUER_ID` (an App Store Connect API key), and `DEVELOPER_ID_PROFILE_APP_BASE64` and `DEVELOPER_ID_PROFILE_FILTER_BASE64` (the two provisioning profiles, base64-encoded). Without them the release is published unsigned, with a warning, and its filter won't run.

### Reading a crash report

Release builds are stripped, so a crash report from an installed copy shows GuardDog's lines of its stack only as addresses. `GuardDog.dSYM.zip` holds the debug symbols for that build, of the app and of its filter. Unzip the one for the version in the report and look the addresses up, giving the load address from the GuardDog (or `com.pugglesoft.GuardDog.Filter`) line under Binary Images:

```sh
atos -o GuardDog.dSYMs/GuardDog.app.dSYM/Contents/Resources/DWARF/GuardDog -arch arm64 -l 0x102048000 0x1020b5e4c
```

Symbols fit only the build they came with: `dwarfdump --uuid` on the dSYM should list the UUID the report gives.

## Tests

What GuardDog knows about connections lives in a Swift package with unit tests: addresses (IPv4, IPv6, zones, IPv4 carried in IPv6, and which are on the local network, multicast or broadcast), protocols, the facts kept about each connection and the names given to hosts, reading code signatures (who signed a program, the requirements each kind of signer meets, the identity rules will key on, the app around a helper, audit tokens), the cache of identities, the messages between the app and the filter and their encoding, the filter's service name and the signing requirement each end sets for the other, the ledger that adds up traffic by app and host (incoming and outgoing apart, searching, ordering, forgetting closed connections), and the made-up sample traffic. So does the update check (versions, `update.json`, the App Store's answer, when to install, the installer's progress and who signed a package), with the command that installs updates run without an administrator, which turns down a package its developer didn't sign:

```sh
cd Packages/GuardDogKit && swift test
```

Debug builds also include an end-to-end check that drives a real window on made-up sample traffic (it never installs the filter or changes the Mac's settings) and prints `SELFTEST PASS/FAIL` lines. It covers the window and its toolbar (order, labels), the menu bar (its menus, no shortcut used twice, ⌘⌫ never bound, every command answered), the colors (resolved off the main thread, as SwiftUI does, and every color for words at 4.5:1 or more on what it sits on, in light and dark), setting up the filter on a stand-in for macOS (installing, waiting for approval, turning it on, an older filter replaced, a filter that never answers, a copy outside Applications), the Monitor (every app listed, traffic arriving, the sidebar's choice, search, a host chosen and kept chosen as the list reloads, the inspector's connections, a browser's helper named, incoming connections from the local network, ordering by a column and remembering it), About, Settings, Keyboard Shortcuts and the inspector:

```sh
build/DerivedData/Build/Products/Debug/GuardDog.app/Contents/MacOS/GuardDog -GDSelfTest YES -ApplePersistenceIgnoreState YES
```

Other debug launch arguments: `-GDSampleData YES` shows the sample traffic in place of the filter: a browser and its networking process, a mail app, Terminal and curl, macOS's software updates and name lookups, an incoming SSH connection, a PuggleSoft app and an ad-hoc signed tool, reaching example domains and documentation addresses only. `-GDSnapshot name.png` saves a screenshot of the window (or the About or Settings window, or an open sheet) to the app's temporary folder and quits, always on the sample traffic (`-GDSnapshotPrint YES` prints it too, in base64, for when that folder can't be read from outside). Combine it with `-GDDark YES` or `-GDLight YES`, `-GDSidebar Safari` (chooses an app in the sidebar), `-GDSelect Safari/www.example.com` (chooses an app, or one of its hosts), `-GDSearch example`, `-GDInspector NO`, `-GDSetup notInstalled` (or `awaitingApproval`, `filterOff`, `failed`: shows that step of setting up), `-GDShowAbout YES`, `-GDSettings general` or `-GDShortcuts YES`. `-GDReinstallFilter YES` installs the filter again as GuardDog opens (`Tools/dev-install.sh` passes it).

For updates: `-UpdateDemo splash|downloading|waiting|installing|restarting|banner|appstore` shows that part of updating with made-up values and no network (combine it with `-GDSnapshot`). `-UpdateFeedURL <address of an update.json>` makes a debug build check there (a server on this Mac can serve one over plain HTTP); with `-UpdateDryRun YES` too, the update installer only checks the downloaded package, then the installation is acted out without the password dialog (nothing is installed) and the app quits where a real update would open the new version. `-AutomaticUpdates NO` starts with the setting off, and `-ShowsSplash NO` opens without the splash screen, as the self-test and screenshots do. The update check writes what it finds to the Mac's log under the Updates category.

## Project layout

```
GuardDog/                    macOS app target (files are picked up automatically by Xcode)
  App/                       Entry point, app delegate, settings, debug-only launch options, sample runs and self-test
  Setup/                     Installing the network filter and turning it on, and the window that walks you through it
  Monitor/                   The window: sidebar, the list of apps and hosts, the inspector, the toolbar and its status
  UI/                        Settings, About, menus, Keyboard Shortcuts, following models from AppKit
  Updates/                   The splash screen, the update check, download and installation, the banner
  Resources/                 Asset catalog (app icon, accent color, About window logo)
Filter/                      The network filter, a system extension: macOS's content filter, reading connections, the
                             filter's service and its XPC listener
Helper/                      GuardDog Helper, inside the app, started by the launch agent in LaunchAgents/
Shared/                      Code in both the app and the helper: colors, components, app icons, the link to the filter
LaunchAgents/                The helper's launch agent, inside the app
UpdateInstaller/             The update installer service (outside the sandbox), inside the app
Packages/GuardDogKit/        What GuardDog knows about connections (no UI)
  GuardDogKit/               Addresses, connections, code identities and their cache, the app and filter's messages,
                             bundle and service names, the traffic ledger, sample traffic
  PuggleUpdate/              Updates: versions, update.json, the App Store's answer, the command that installs updates
Config/                      Build settings for debug and release builds, and this Mac's signing (Signing.xcconfig)
Tools/dev-install.sh         Builds the debug app, puts it in /Applications and opens it (see Building and running)
Tools/logs.sh                Shows GuardDog's log messages
Tools/fetch-data.sh          Downloads the offline data releases are built with into Data/
Tools/make-icons.swift       Regenerates the app icon PNGs
Tools/make-installer.sh      Builds the GuardDog.pkg installer and its debug symbols
Tools/release.sh             Releases the next version (see Releasing a new version)
```

## How it works

GuardDog is three programs that work together:

- **The network filter** (`com.pugglesoft.GuardDog.Filter.systemextension`) is a system extension that macOS runs as its own process, from the moment it's allowed until it's removed, whether GuardDog is open or not. It's a content filter: macOS hands it every new connection on the Mac, TCP and UDP, outgoing and incoming. For each one it reads the two ends, the name the app asked for when macOS passes it on, and the audit tokens of the app the connection belongs to and of the process that made it. It allows every connection, asking macOS to report its traffic every five seconds (every second while the Monitor is open) and when it closes.
- **The app** (`GuardDog.app`) installs the filter with macOS's system extension requests, turns it on as a firewall-grade content filter, and shows what the filter reports.
- **The helper** (`GuardDog Helper.app`), inside the app, is started at login by a launch agent, and is the one part of GuardDog that opens at login. The app itself never does.

**Identity.** The filter turns an audit token into an identity by asking macOS for the running code it names and checking its signature: who signed it, decided by which of Apple's signing requirements it meets (never by a certificate's name), its signing identifier and team, its path and its code directory hash. Signed programs are known by team and identifier, so they stay the same program through updates; programs without a trusted signature are known by path and exact code. Each process is looked up once, cached by its full audit token (so a reused process ID is a new process), and the app around a helper is found from its path.

**XPC.** The filter publishes an XPC service whose name is in its Info.plist, under GuardDog's app group, and carries its build number, so a newly installed filter never shares a name with the one it replaces. The app reads that name from the filter inside its own bundle. Each end requires the other to be signed by its own team, and the filter also requires the client to be GuardDog, its helper or its command-line tool. Messages are Codable values in binary property lists: the app says hello, asks for the connections so far, and subscribes; the filter sends what happened in batches at most twice a second, coalescing each connection's traffic, and its status every five seconds. The filter keeps the last 2,000 closed connections, for an app that connects later; connections within the Mac (loopback) it lets through without reporting.

**Updating the filter.** When the app opens, it asks macOS which version of the filter is installed and, if it isn't the one inside the app, asks macOS to replace it; the new filter starts under its new service name, and the app connects to it. It then checks the filter is turned on, and that it answers within 20 seconds, trying again before saying it isn't working.

## Contributing

Contributions are welcome. Before your first pull request can be merged, you'll be asked to agree to the PuggleSoft Contributor License Agreement; see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

GuardDog is free software, released under the GNU General Public License v3.0. See [LICENSE](LICENSE).

# GuardDog

**Network security: see every app that talks to the outside world, and decide which may.**

GuardDog is a firewall and network monitor for the Mac. It shows you every connection your Mac makes and the app that made it: which apps are online, the hosts each one reaches and the ones that reach in, how much each sends and receives, and when. Rules decide which connections are allowed, and when an app tries something no rule covers, GuardDog can ask you, with an alert that says which app wants to connect where. A browser that loads pages through a helper process is shown as the browser, with the helper named beside it, so you always know whose connection it is. Every app is identified by its code signature, not just its name, so you can see who signed it: Apple, the App Store, an identified developer, or nobody.

- Every app with a connection, live, with what it sent and received
- Every host an app reached, by name (even when the app connected to a bare address), with its address, port, protocol, country and network
- Incoming connections listed apart from outgoing ones
- Up to a year of history, with a traffic chart you can page through and drag across
- A world map of where your Mac connects, and a log of every connection
- Who signed each app, and the helper process that connected for it
- Rules for an app, a process connecting for it, hosts, domains, addresses, ports, protocols and directions, for good or for a while
- Connection alerts that ask before an app connects somewhere new, or modes that allow or deny without asking and list what they did for you to review
- A shield in the menu bar with the filter switch, the mode and what was blocked in the last five minutes
- Encrypted DNS for every app through a server you choose, with a log of every lookup and the app that made it

GuardDog decides about connections through a network filter that macOS runs apart from the app, so it keeps working while the window is closed. Where servers are comes from databases inside GuardDog, so it never looks anything up online about the hosts your apps reach. A small helper shows the alerts and the menu bar icon; it's the one part of GuardDog that opens by itself when you log in, and Settings can turn it off. It's free, needs no account and has no tracking. The app runs in the macOS app sandbox, and the only connection it makes itself is to GitHub as it opens, to see whether there's a new version; its filter reaches only the blocklists and DNS servers you choose. It runs on Macs with Apple silicon and macOS 14 Sonoma or later. It's written in Swift with AppKit and SwiftUI, and is part of the PuggleSoft family with [PuggleDocs](https://github.com/StaticPrime/PuggleDocs), [PuggleSheets](https://github.com/StaticPrime/PuggleSheets), [PuggleSlides](https://github.com/StaticPrime/PuggleSlides), [PugglePhotos](https://github.com/StaticPrime/PugglePhotos), [PMail](https://github.com/StaticPrime/PMail) and [PuggleDB](https://github.com/StaticPrime/PuggleDB).

## Features

### Setting up

- **One window to set it up.** The first time GuardDog opens, it explains what its network filter is and installs it when you click **Install Network Filter**. macOS then asks you twice: to allow the filter (System Settings ▸ General ▸ Login Items & Extensions ▸ Network Extensions, or Privacy & Security on macOS 14), and whether GuardDog may filter network content. A checklist shows where you are, **Open System Settings** goes straight to the right place, and GuardDog carries on by itself as soon as you allow it.
- **Applications only.** macOS runs a network filter only from an app in the Applications folder. A copy opened from anywhere else says so, with **Show GuardDog in Finder**.
- **Kept current.** When GuardDog opens with a newer filter than the one macOS is running (after an update), it replaces it without asking you again.
- **Turned off elsewhere.** If the filter is turned off in System Settings, GuardDog says so and offers **Turn On Filter**. If the filter stops answering, GuardDog says what went wrong and offers **Reinstall Filter**.
- **How to start.** The first time the filter runs, GuardDog asks what to do with connections no rule covers: ask you, allow them silently or deny them silently. Allowing silently for the first days is recommended: the rules fill in from what your Mac really does, and you look them over under To Review before switching to Ask.
- The toolbar's status shows the filter's state at all times: **Asking**, **Allowing Silently** or **Denying Silently** while all is well, **Filter Off** while the rules are off.

### The Monitor

- **Apps.** The sidebar lists every app with a connection, with its icon and a count of its open connections. **All Connections** shows them all; choosing an app shows only its own, opened.
- **App, domain, host.** Each app's row opens to its domains (example.com, worked out with the Public Suffix List, so a name under example.co.uk belongs to example.co.uk), each domain to its hosts, with the protocol and port and the helper process that made the connection for the app ("via WebKit Networking"). A domain with one host is the host's row. Incoming connections and connections to the local network are grouped apart under each app. **View ▸ Group By** (or the filter bar) arranges the list by domain (domain ▸ app ▸ host) or by country (country ▸ app ▸ host) instead.
- **Names.** A host is shown by the name the app asked for: the one the app gave macOS, else the one in the DNS answer GuardDog saw for the address, else the one at the start of the connection itself (the server name a secure connection sends, or a web request's host). Only an address no name was seen for is shown as an address.
- **Rule.** Each row's button says what decided its connections: allowed (green), denied (red), allowed or denied without asking and waiting for your review (blue), waiting for your answer (orange, pulsing), a mix (half filled), or denied because its code changed. Click it to allow or deny exactly what the row shows (the app, a domain, a host, the incoming or local network connections) forever, for 5 minutes or an hour, or until logout, or to write a rule. The toolbar's **Allow** and **Deny** (⌥⌘A, ⌥⌘D) do the same for the chosen row, and **Connection ▸ Show Rules** (⌘R) lists the app's rules. A row flashes red when one of its connections is denied.
- **Columns.** A traffic meter (data sent in orange and received in blue: the rate now, or the total; Settings ▸ Monitor chooses, and bytes or bits a second), Connections (open and in all), Sent, Received, Where (the country, with its flag) and Last Active. Click a column's title, or use **View ▸ Sort By**, to order by it; the order is remembered.
- **Chart.** Above the list, the traffic of what's shown (or chosen), sent above the line and received below, a minute, 5 minutes, an hour, a day, a week, a month or a year at a time, with back, forward and **Now**. Point at a bar for its figures. Drag across the chart to see only that time in the list, the map and the log; click it to see the whole page again. With **Denied** chosen in the filter bar, it counts denied connections instead.
- **History.** The last hour is live. A past page, a longer one or a range dragged across the chart lists what the history kept for that time: every connection for a week, traffic minute by minute for a month, then hour by hour for as long as Settings ▸ Monitor says (a week, a month, 3 months or a year).
- **Filter bar.** Both ways, outgoing or incoming; any verdict, allowed, denied or to review; and **Show** for connections to the local network and other people's (when several are logged in).
- **Search.** ⌘F searches apps, hosts, addresses, ports, countries and networks at once. Words can be narrowed: `app:Safari`, `host:example.com`, `ip:192.0.2.0`, `port:443`, `country:ch` or `org:"Example Hosting"`; quotes keep words together, and a leading `-` leaves out what matches (`-app:Safari`).
- **Map** (⇧⌘M). A drawer under the list shows the world, drawn from a map inside GuardDog: a line from where you are (your region's country, a country chosen in Settings ▸ Monitor, or a place you choose by Control-clicking the map) to each country the listed connections reached, green while they're active, blue-grey when idle, red when everything to it was denied. Point at a country for its traffic; click it to list only its connections, and click it again, or the sea, to list them all.
- **Log** (⌘L). The drawer's other side lists each connection that started in the time shown, newest first: when, the app, which way, where to, the port and protocol, what it sent and received, and how it was decided. It follows the chosen row, the search and the time; **Jump to Now** goes back to the newest.
- **Inspector.** ⌃⌘I shows what's chosen. With nothing chosen, a summary of what's shown: apps, connections, traffic, what was denied, incoming, waiting and to review, and the busiest apps, domains and countries. For an app, who signed it, its identifier, where it is and the helpers that connected for it; for a host, its name, domain, addresses, country, network and AS number, direction, port, protocol and its latest connections; for a domain, a country or a group, its busiest hosts. Each has a small chart of its traffic and the rules that apply to it, in the order they're considered, the one that decides first.
- **Right-click** a row to allow or deny it (forever, for 5 minutes or an hour, or until logout), write a rule for it, show its rules, focus the list on it (**Focus on This**, ⌥⌘F), copy its name, domain, address or path, show the app in Finder, hide its connections from now on (**Hide Connections…**, a hide rule), or remove it and its history from the list (**Remove from List…**).
- **Live.** Traffic is counted as it flows, every second while the window is open and every five seconds when it isn't, from what macOS reports for each connection; GuardDog never reads the traffic itself. Totals sit above the list, and the window's subtitle says how many apps are online.

### Rules

- **What a rule covers.** A program (by its code signature, so an update doesn't change it, or by its path), optionally only when a given process connects for it ("Terminal via curl"); or any process, any validly signed process, or any of macOS's own. Then the direction, where to (any server, hosts, domains with every name under them, addresses and ranges such as 192.0.2.0/24 or 2001:db8::/32, the local network, multicast, broadcast or Bonjour), the ports, and the protocol. It allows, denies, or asks; or hides: the connections it covers are still allowed or denied by the other rules, but the Monitor doesn't list them and their history isn't kept.
- **How long.** Forever, for 5 minutes, an hour or 24 hours, until the app quits, until you log out, or until the Mac restarts.
- **All Rules, To Review, Temporary.** The sidebar's Rules lists show every rule, the ones made without asking you (by a silent mode, or while no one could answer), and the ones that last a while. Each reads as a sentence ("Deny Terminal via curl to connect to example.com"), with its lifetime, when it was last used and how often. **Approve All** takes everything out of To Review once you've looked it over.
- **Editing.** **New Rule** (⌘N) or a double-click opens the editor, which reads the rule back as you change it and won't save one that isn't finished, and files it in a group and a profile. Right-click a rule to approve it, allow or deny instead, raise or lower its priority, move it to a group or a profile, focus the list on its app, export it, turn it off or on, or delete it (Delete key). With several chosen, **Edit N Rules…** sets what they should all have: the action, priority, on or off, approved, the group and the profile.
- **Drag.** Drag rules onto a group or a profile in the sidebar to move them there; hold ⌥ to copy them.
- **Focus.** **Connection ▸ Show Rules** (⌘R), or **Focus** in a rule's menu, narrows the rules to one app's, until **Show All Rules**.
- **Code changed.** Rules for a signed program apply while it's signed as it was when they were made. If its signature changes, its rules stop applying and GuardDog asks again, with a warning, even in the silent modes.
- **Built in.** Two factory rules let macOS's background services connect, and reach in from the local network; a third lets GuardDog check GitHub for updates. They're listed like any other, and can be turned off. General-purpose tools that malware uses (curl, ssh, the scripting languages, shells and the like) are never counted as macOS's services. DNS lookups by macOS's resolver are never held or blocked, whatever the rules say, so name lookups keep working for every app.

### Connection alerts

- **When.** In Ask mode, a connection no rule covers (or one an Ask rule covers) waits while GuardDog asks. The alert floats at the top right of the screen over every app and Space, and takes the keyboard without bringing GuardDog forward, so Return and Esc answer it from wherever you are.
- **What it says.** "Safari wants to connect to example.com", with the process connecting for it, the port and protocol by name ("TCP port 443 (https)"), and how many connections are waiting. Click the app's name to show it in Finder, copy its name or path, or see it in GuardDog. After a few minutes it says how long ago it asked.
- **Your answer.** Choose which connections the answer covers (any server, the domain, the exact host or the address, and optionally only this port) and how long it lasts (once, a while, until the app quits, until logout or restart, or forever), then **Allow** (Return) or **Deny** (Esc). Keys do nothing for the first second, so typing can't answer it by accident; O, Q, L, R, F and A, N, S choose from the keyboard. **Details** shows the addresses, the program's path, signature and process ID; **Notes** are kept with the rule. While a profile is on, **Where** files the rule in it ("In Presenting", the first choice) or in every profile.
- **Warnings.** A program signed ad hoc, by a development certificate or not at all; an app macOS moved to run it from a safe copy; a name written in another alphabet (with the name it really is); a connection without a name; and code that changed since its rules were made, with **Deny Any Connection**, **Accept Change** or **Turn Off Identity Check**.
- **One at a time.** Connections of the same app to the same place and port wait on one alert, which counts them, and alerts wait their turn. ⌘M minimizes them to a small counter.
- **No one to ask.** While no one is logged in, while neither GuardDog Helper nor GuardDog is open, or for another person's session, **When no one can answer** in Settings decides (allow or deny), and the rule it makes is listed under To Review. Settings ▸ Alerts can also answer an alert by itself after 30 seconds to 10 minutes.

### Modes and the filter switch

- **Filter ▸ Ask, Allow Silently, Deny Silently** (⌥⌘1, ⌥⌘2, ⌥⌘3), also in the toolbar's Mode menu and the menu bar panel, choose what happens to connections no rule covers.
- **Filter ▸ Turn Filter Off** stops the rules (every connection is allowed, and still shown); **Turn Filter Off for 5 Minutes** turns them back on by itself.

### Profiles and networks

- **Profiles.** A profile is a set of rules for a situation ("Presenting", "Public Wi-Fi"), and can set the mode too: Presenting might deny silently whatever no rule covers. At most one is on; its rules apply along with the rules for every profile, and while it sets the mode, the mode is the profile's to change. Turn one on from the toolbar's **Profile** menu, **Filter ▸ Profiles**, the menu bar panel or Settings ▸ Profiles & Networks. The Profiles page lists them with their rules and the networks that turn them on; **New Profile** makes one.
- **Networks.** GuardDog's network filter tells the networks the Mac joins apart by their router's hardware address, which every device on a network sees alike and which needs no permission to read. Each network can turn a profile on, or every profile off, as the Mac joins it. **View ▸ Networks** (⌘5) lists them with where the Mac is now and what joining each does; double-click a name to rename it, or forget one.
- **A network not seen before.** Settings ▸ Profiles & Networks chooses: do nothing, ask (a New Network alert asks for a name and what joining it should do), or turn a given profile on.
- **Wi-Fi names.** With **Name networks by their Wi-Fi name** on, a new network is named after the Wi-Fi it's on. GuardDog Helper reads the name, and macOS asks to allow it Location Services the first time, as it does for any app that reads Wi-Fi names.

### Rule groups and blocklists

- **Your groups.** A group gathers rules (Work Tools, say) so they can be turned off together: a group that's off takes its rules with it. **macOS Services** is GuardDog's own group, holding its factory rules; it can be turned off but not deleted.
- **Subscribed groups.** **Subscribe to a Group…** takes the HTTPS address of a JSON rule group (the format many firewalls for the Mac share). GuardDog's network filter downloads it every hour, day or week, and its rules are kept as the file has them: they can't be edited, but each can be turned off, and stays off through updates. **Ignore allow rules** takes only what it denies. The hosts, domains and addresses it lists to deny count as a blocklist.
- **Blocklists.** **View ▸ Blocklists** (⌘4), then **Add Lists…**, offers a catalog of well-known, freely shared blocklists by category, each with its maintainer, size, form and license, or takes any HTTPS address. A list can be a hosts file, one domain per line (a domain covers every name under it), addresses, ranges and networks, ad-blocking filter lines (`||example.net^` only), or a JSON rule group; GuardDog tells which from what it reads. Private and local addresses in a list are left out, so a list can't cut the Mac off its own network.
- **Kept current.** The filter downloads each list itself, every hour, day or week, so lists stay current while no one is logged in; **Update Now** and **Update All** fetch them at once. A list that can't be downloaded or read keeps its last copy, tries again an hour later, and GuardDog Helper can say so.
- **How a list decides.** An entry counts as a deny rule for every app, of normal priority. So it beats a rule that lets an app reach any server, while a rule for the exact host or address, a high-priority rule, or an app's own rule for the same domain (or a name under it) still decides first.
- **Entries.** Each list's page, and the Blocklists page's **Entries**, list the entries of the lists that are on, with the lists that have each, how many connections it denied and when it last did; search them, or show only those turned off or used. Turn an entry off (in every list) when it blocks something you need, or **Allow for One App Only** makes a high-priority allow rule for that entry and that app. A connection a list denied names its entry in the Monitor's inspector, with the same two choices.

### Keeping rules tidy

- **Clean Up** (⌘6) finds rules that change nothing (another rule does the same to every connection they cover and nothing could come between them; **Delete All Redundant…** removes them), rules that haven't decided a connection for three months, temporary rules that ended lately (**Keep** makes one last forever), rules for an app whose code is now signed differently (**Accept Change** moves them to the app as it's signed now), and rules that don't check the app's signature (**Check Signature**). Rules from subscriptions and GuardDog's own aren't listed.

### Importing, exporting and backing up

- **Export Rules…** (⇧⌘E) saves your rules, or the ones chosen, to a `.guarddogrules` file with every field of every rule.
- **Import Rules…** (⇧⌘I) reads one, or a JSON rule-group file (`.lsrules`, the format many firewalls for the Mac share: processes and the processes connecting for them, remote hosts, domains and addresses, ports, protocols, directions, actions, priorities, notes, and lists of what to deny). It shows what the file holds first. The rules go in a new group, in no group or in one of yours, in a profile or in every profile; where a rule already covers the same app and connections, the one there is kept, or takes the imported rule's action, priority and state, or a group's rules are replaced. The listed hosts, domains and addresses can be denied for every app. What can't be read is listed, with why, rather than guessed.
- **Back Up…** saves every rule, group, blocklist, profile, network and setting to a `.guarddogbackup` file. Subscriptions aren't kept in it: they're downloaded again. GuardDog's network filter also backs itself up once a day, keeping the last 7.
- **Restore…** lists those backups, or chooses a file. Restoring replaces everything with the backup's, and needs an administrator's name and password.

### DNS

- **GuardDog's DNS proxy.** Settings ▸ DNS ▸ **Answer DNS lookups with GuardDog** has GuardDog's network filter answer every app's DNS lookups (macOS asks you to allow it the first time). It notes which app looked up which name, so a connection is named by what its own app asked for, even when two apps reached one address under different names.
- **Encrypted.** Choose up to two servers from a catalog of well-known public DNS servers (Quad9, Cloudflare, AdGuard DNS, Control D, DNS4EU and Digitale Gesellschaft, each plain or filtering), with who runs each, the country whose laws it's under, what it filters (nothing, malware, adult sites, or ads and trackers) and its privacy policy; or give your own. Lookups go over DNS over HTTPS, over TLS or over QUIC, encrypted; plain DNS is there for a server on your own network. **Test** looks example.com up through a server and says what it answered, and how fast.
- **Two servers.** GuardDog asks the first. If it hasn't answered after 0.2 seconds, it asks the second too and takes the first answer; a server that fails three times in a row is asked last for a minute. When neither answers, the lookup goes to the network's own servers, or fails, as Settings says.
- **What stays local.** Local names (a single word, `.local`, `home.arpa`, the private address ranges' reverse lookups, captive Wi-Fi checks), the names a VPN has its own servers for, the chosen servers' own names, and the exceptions you list (`fritz.box`, say) go to the network's own servers, as they would without GuardDog.
- **Blocking by name.** With **Answer names on a blocklist “no such domain”** on, a listed name is answered at once as not existing, so apps don't try to connect at all. The rules decide as they do for connections: an exact-host or high-priority allow rule still lets an app through.
- **The DNS page.** **View ▸ DNS** (⌘7) shows the proxy's state (active, idle, degraded, failing or off), the last five minutes' lookups, how many were answered and how fast, how many were blocked or fell back to the network's servers, each server's health, and every lookup, newest first: when, the app, the name and the kind of record asked for, the answer, and who answered (a lock means encrypted). Search them, or show only those blocked, failed or sent unencrypted; right-click one to copy it, see its connections, or make it an exception. GuardDog Helper's panel shows the state and the first server.

### GuardDog Helper

- **The menu bar.** A shield: half filled while GuardDog asks, plain while it decides silently, slashed while the filter is off, with an exclamation mark while a connection waits for your answer, and dimmed while the filter can't be reached.
- **The panel.** Click the shield for the filter switch, **Off for 5 Minutes**, the mode, the profile, how many connections are waiting, the last five minutes' traffic as a chart with the five busiest apps, how many connections were blocked today and how much was sent and received, what was blocked in the last five minutes by app with **Allow for 5 Minutes**, the rules that last a while with their time left and **Cancel**, and **Monitor**, **Rules** and **Settings**, which open GuardDog there.
- **Settings ▸ Menu Bar.** Hide the shield (alerts still show), add how fast data is coming and going beside it, flash it red when a connection is denied, and have notifications for denied connections or the ones a silent mode decided (at most one a minute for each app), when a network switches the profile, and when a blocklist or subscribed group fails to update (or, if you like, each time one does); clicking one opens GuardDog where it's about.
- **At login.** The helper is started at login by a launch agent inside GuardDog (System Settings may ask you to allow it, under General ▸ Login Items & Extensions). Settings ▸ General ▸ **Open GuardDog Helper at login** turns it off; alerts then appear only while GuardDog is open.

### Security

- **Administrator lock.** Settings ▸ Security chooses what needs an administrator's name and password: changing rules (which includes answering an alert with anything but Once, and groups, blocklists and profiles), switching the mode, the filter or the profile, and changing other settings. GuardDog, GuardDog Helper and the `guarddog` command all ask with macOS's own dialog. Once an administrator has, locked changes from that app go through until five minutes after the last one; the Security page says until when, and **Lock Now** locks again. The network filter does the checking, so the lock holds whichever app asks. Changing the Security page itself always needs an administrator, so no one can turn the lock off without one.
- **Verify server names.** A connection named only by its own first bytes (the name a secure connection asks for, or a web request's Host) carries a name the app wrote itself. With this on, when no DNS answer gave the connection's address for that name, rules for the name can deny it but not allow it: a program can't get through by claiming a name you allowed. Its alert says so.
- **Hide other users' connections.** For a Mac several people use: each person sees only their own programs' connections and those macOS makes for itself, in the list, the log and the map, live and in the history. `sudo guarddog` sees everyone's.
- **Uninstalling.** **Help ▸ Uninstall GuardDog…** takes GuardDog's network filter and DNS proxy out of macOS's settings, removes the filter's system extension (macOS asks for an administrator's password), stops GuardDog Helper opening at login and, if you choose, deletes the rules, settings and history. Then the Finder shows GuardDog for you to move it to the Trash.

### The command line

- **`guarddog`** comes inside GuardDog, for Terminal and scripts: `status` (the filter's version, uptime, what it has seen and how it's set), `mode [ask|allow|deny]`, `filter [on|off|off-for <minutes>]`, `profile [list|<name>|none]`, `rules list`, `rules export [<file>]`, `rules import <file>` (a GuardDog rule file or a JSON rule group, into a new group), `log [--follow]` (the last day's connections, or each new one as it starts), `traffic --csv [--from <date>] [--to <date>]`, `backup <file>`, `restore <file>`, and `dns [log]`. `guarddog help` lists them.
- **Turning it on.** It works only with Settings ▸ Security ▸ **Allow the guarddog command** on, or with `sudo`. GuardDog can't put it where Terminal looks by itself, so the Security page has the line that does, to paste into Terminal once:

  ```sh
  sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/GuardDog.app/Contents/Helpers/guarddog /usr/local/bin/guarddog
  ```
- **Locked changes.** A change the administrator lock covers asks for an administrator with macOS's dialog, as the app does; with `sudo` it's made as one. It exits 0 when it worked, 1 when it failed, and 2 when it isn't allowed or was given wrongly.

### Who's connecting

- An app is identified by its code signature: who signed it (Apple, the App Store, an identified developer, a development certificate, an ad-hoc signature, or no one) and its identifier, read once for each running process. An app inside another (a helper inside an app bundle) is shown as the app around it.
- When a process connects for another, as a browser's networking process does for the browser, the connection is the app's, and the process is named beside it.
- macOS's own programs, which aren't apps, go by their program's name ("mDNSResponder"); its helper processes by the part of their name after Apple's ("WebKit Networking").
- **What it is.** For about 170 of macOS's own programs, services and tools (mDNSResponder, softwareupdated, nsurlsessiond, curl and the like), the alert's Details and the inspector say in a line what the program is for. The notes are inside GuardDog: nothing is looked up online. A program at the same path or with the same identifier that Apple didn't sign gets no note.

### Your privacy

- GuardDog's network filter sees every connection's addresses, ports, the name it was made to and the app that made it. It keeps your rules, settings and the history of connections in its own folder, which only macOS's system account can read, for as long as Settings ▸ Monitor says; **Delete History…** there, and **Remove from List…** on a row, delete it. To name a connection it reads only the DNS answers macOS's resolver receives (or, with its DNS proxy on, the lookups it answers) and the first bytes an app sends (the server name a secure connection starts with), never anything after them. Nothing about your connections is sent anywhere, except each lookup to the DNS servers you choose, which is what DNS is for.
- The only thing GuardDog's app sends anywhere itself is a request to GitHub as it opens, asking whether there's a new version (and then, if one is to be installed, downloading it). Its filter downloads the blocklists and rule groups you subscribe to, and sends lookups to the DNS servers you choose; nothing else. Countries, networks and the map come from databases inside GuardDog, updated with each release: it looks nothing up online about the hosts your apps reach.
- The filter talks only to GuardDog: macOS checks both ends are signed by GuardDog's developer before they exchange anything.

### Updates

- **Splash screen.** As it opens, GuardDog shows its logo while it asks GitHub whether there's a new version. If GitHub hasn't answered within 5 seconds, GuardDog opens without waiting for it.
- **Automatic Updates.** GuardDog ▸ Settings… (⌘,), on unless you turn it off. When GuardDog opens and there's a new version, the splash screen says "GuardDog is Updating" with a bar showing the download as it arrives, then an "Updating…" bar showing macOS's installer putting it in place, and the new version opens. macOS asks for an administrator's password to install it, as GuardDog is installed for everyone on the Mac. Cancelling the download or the password dialog opens GuardDog as it is, and that version isn't installed by itself again; the banner offers it instead.
- **Update banner.** With Automatic Updates off, a banner at the top of the window, under the toolbar, says when a new version is available. **Click Here** downloads and installs it the same way, then opens the new version in place of this one. **Dismiss** hides the banner until GuardDog next opens.
- **Checked before it's installed.** An update is installed only if it's the file the release describes (its size and SHA-256), signed by the same developer as the copy that's running, and notarized by Apple.

### VoiceOver and the keyboard

- **Keyboard Shortcuts.** Help ▸ Keyboard Shortcuts (⌘/) lists every keyboard shortcut: the menus', the alert's, and the keys that work in the lists (Return opens or edits what's chosen, Delete deletes rules).
- **Everything from the keyboard.** What a right-click offers is in the menu bar too: **Connection** allows or denies the chosen row for 5 minutes, an hour, until logout or forever, copies its domain, addresses or path, and shows the app in Finder; **View ▸ Sort By** orders the list; the rules' menu copies rules to a group or profile as ⌥-drag does; Settings ▸ Monitor picks **My location** from a list of countries. The alert takes Return, Esc and ⌘. wherever you are.
- **VoiceOver.** Every control has a name, including those that show only an icon; what colors and symbols say (allowed or denied, a rule's direction and priority, a list that's off or failing, a signature that isn't verified, a serious warning) is said in words; a new connection alert is announced as it appears; the traffic chart can be explored as an audio graph; and each country on the map is a button that lists its connections.

## Known limits

- Rules apply to new connections. Changing a rule, or turning the filter back on, doesn't affect a connection that's already open.
- Host names come from the app, from the DNS answers macOS's resolver receives, or from the start of the connection. A program that looks names up itself (with its own encrypted DNS, say) and then connects with encrypted client hello or over QUIC shows the address, and only rules for addresses (or any server) match it: a rule for a host or a domain doesn't. iCloud Private Relay hides where Safari's connections go in the same way.
- Naming a TCP connection from its first bytes holds its decision until the app has sent them; a server that speaks first is decided when it does.
- The chart's 1-minute and 5-minute pages have their finest detail (a bar a second, or five) for the last 15 minutes; earlier pages show whole minutes.
- Countries and networks are as the bundled databases had them when the release was built, and an address's country is where its network is registered or routed, which isn't always where the server stands. A copy built without running `Tools/fetch-data.sh` has no map and shows no countries.
- macOS drops a UDP connection that waits more than 10 seconds for an answer. The alert stays; the app's next tries join it and are decided by your answer.
- A rule that lasts until an app quits ends when that run of the app quits; one that lasts until logout, when that login session ends.
- Traffic is counted from what macOS reports for each connection, every second or five, so a connection that opens and closes between two reports shows its traffic when it closes.
- Connections within the Mac itself (to 127.0.0.1 and ::1) aren't shown, and traffic that doesn't go through a socket, such as raw packets, isn't seen.
- The live list shows connections since the filter last started (when the Mac starts up, or the filter is installed again); a closed connection stays in it for an hour. Older traffic is in the history.
- macOS asks for your approval before the filter first runs, and again if it's reinstalled. Only one copy of GuardDog's filter can run, and it must come from GuardDog in the Applications folder.
- GuardDog's filter is sandboxed. If macOS ever refuses it a look at an app's signature, the app is shown as unknown and Settings says why.
- Removing GuardDog by dragging it to the Trash may leave its filter installed until the Mac restarts; **Help ▸ Uninstall GuardDog…** removes it properly. Even then macOS may keep the filter's process running until the Mac restarts, though it no longer decides about connections. GuardDog can't move itself to the Trash (its sandbox doesn't allow it), so the Finder shows it for you to.
- The code that reads connections on macOS 14 and 15 differs from macOS 26 and later's, and has been checked only against the macOS SDK, not on a Mac running them.
- Networks are told apart by their router's hardware address. A new router makes the network look new; a VPN that carries all of the Mac's traffic can hide the router, and while it does the Mac counts as on no network GuardDog knows, and the profile stays as it was.
- Wi-Fi names need Location Services for GuardDog Helper. With them off, or the helper not running, networks are named by their router.
- A blocklist larger than 64 MB isn't read. Of ad-blocking filter lists only the `||example.net^` lines are read: they block a domain and every name under it; GuardDog doesn't look inside connections to block parts of pages.
- A blocklist entry for a name matches the names GuardDog knows for a connection (see the limit on host names above). A connection known only by its address is matched by the address entries alone.
- Restoring a backup asks for an administrator's name and password; someone who can't give one can't restore.
- The administrator lock keeps people who aren't administrators from changing GuardDog. It doesn't stop an administrator, or a program running as root, from turning the filter off in System Settings or removing it.
- With **Verify server names** on, an app that looks names up itself (with its own encrypted DNS) and connects by those names isn't allowed by rules for the names; it's asked about (or decided by the mode) each time. A rule for its addresses, or for the app and any server, still allows it.
- **Hide other users' connections** keeps people from seeing each other's connections in the list, the log and the map. The traffic chart still counts everyone's traffic, the DNS page lists everyone's lookups, and a host both you and someone else reached shows both people's traffic. History written before GuardDog recorded whose connections were whose shows to everyone.
- GuardDog's DNS settings need macOS 15 or later.
- A Mac runs one DNS proxy at a time. Another app's (some VPNs and DNS tools have one) takes the place of GuardDog's, and Settings ▸ DNS says so; **Turn On Again** takes it back.
- An app that does its own encrypted DNS (a browser with its secure DNS setting on, say) doesn't ask macOS, so GuardDog's DNS proxy doesn't see its lookups or block them by name; its connections are still decided by the rules and lists.
- DNS over QUIC needs UDP port 853 open on the way to the server, which some networks close; DNS over HTTPS goes where the web does.
- Installing an update takes an administrator's password, so someone who can't give one keeps the version they have (the banner keeps offering the new one).
- Updates go where the installer puts GuardDog, the Applications folder.

## Requirements

- A Mac with Apple silicon
- macOS 14 Sonoma or later (macOS 15 Sequoia or later for the DNS settings)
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

The location databases, the world map and the Public Suffix List aren't in the repository: `Tools/fetch-data.sh` downloads them into `Data/` (which Git ignores) and converts them, and the Release workflow runs it before every release. GuardDog builds and runs without them, with no map or countries, and domains worked out by a smaller built-in rule.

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

What GuardDog knows about connections lives in a Swift package with unit tests: addresses (IPv4, IPv6, zones, IPv4 carried in IPv6, and which are on the local network, multicast or broadcast), protocols, the facts kept about each connection and the names given to hosts, reading code signatures (who signed a program, the requirements each kind of signer meets, the identity rules will key on, the app around a helper, audit tokens), the cache of identities, the messages between the app and the filter and their encoding, the filter's service name and the signing requirement each end sets for the other, the ledger that adds up traffic by app and host (incoming and outgoing apart, searching, ordering, forgetting closed connections, what decided each connection), and the made-up sample traffic. Seeing more has its own: reading DNS answers (compressed names, CNAME chains, IPv6, truncated and hostile messages), the server name a secure connection starts with and a web request's host (split across packets, too long, or not there), the names cache, the Public Suffix List and Punycode, the history (writing, minutes rolling up into hours, charts, logs, scopes, forgetting, pruning by the setting, a day of busy history read back in under a second and a half), the location database (IPv4 and IPv6 ranges, networks, private addresses), the world map and its projection, the search's words, the filter bar, the list's groupings, and hide rules. The rules have theirs: matching (hosts, domains, IPv4 and IPv6 ranges, ports, kinds of remote, programs and the processes connecting for them, macOS's services and the tools left out of them), precedence step by step and against a brute-force search over thousands of random rules, domain names (registrable domains, Punycode and look-alike names), the rule store (saving, reading older files, damaged files moved aside), and the filter's decisions with a clock the tests move: modes, the filter switch and its 5-minute timer, alerts coalescing and answered, the UDP deadline, every lifetime, the fallback, answering by itself, code that changed, the DNS resolver's exemption, other users' connections, and a benchmark of a decision among 10,000 rules (under 50 µs at the median). Organizing has its own: profiles (whose rules apply, a profile's mode and what it decides silently staying in it, answers filed in a profile, deleting one), groups (turned off with their rules, GuardDog's own kept), subscribed groups (read-only, rules turned off one by one through updates, allow rules ignored), networks (a known one turning its profile on, an unknown one doing what Settings says, router addresses written one way), blocklists (hosts files, domain lists, address lists with reserved space left out, ad-blocking lines, JSON rule groups, names, the index and a lookup among 300,000 entries, entries turned off, precedence against rules and the exceptions to it, subscriptions falling due and only over HTTPS), the catalog (every list readable, licensed and at an HTTPS address, and a check that no catalog or text names the one company GuardDog leaves out), rule files (the shared JSON format key by key, GuardDog's own, merging three ways), Clean Up (redundant, unused, code changed, no identity check), ended temporary rules, changes made together or not at all, and backups (restoring, one a day, seven kept). DNS has its own: the wire format (lookups made and read back, replies, answers through compressed names and pointer loops, IDs), TCP framing, DNS over HTTPS against a small server the test runs on the Mac (the request's form, the lookup's ID put back, a wrong status or kind of content refused), DNS over QUIC's framing, where each lookup goes (local names, private reverse lookups, exceptions, a VPN's domains with the longest match winning, the servers' own names), the settings and the server catalog (every server reachable encrypted, DNS over HTTPS only at HTTPS addresses, each with its country, and none from the one company GuardDog leaves out), failing over with a clock the tests move, the proxy's state and log, blocking by name against the rules (an app-wide rule doesn't stop it; an exact-host, a port-limited or a high-priority one does), the filter's own connections, names kept for each app, and the sample lookups. Security has its own too: settings saved before it existed, what each request changes and which need an administrator, names from a connection's first bytes denying but not allowing (with a warning on the alert), and what each person sees of the others' connections, live and in the history. So do the `guarddog` command (reading each command and its arguments, refusing bad ones, dates, and what it prints: the status, CSV with its quoting, log lines, DNS, rules and imports) and the notes on macOS's programs (found by path and by identifier only when Apple signed the program, one sentence each, no key twice, and naming no other product). So does the update check (versions, `update.json`, the App Store's answer, when to install, the installer's progress and who signed a package), with the command that installs updates run without an administrator, which turns down a package its developer didn't sign:

```sh
cd Packages/GuardDogKit && swift test
```

Debug builds also include an end-to-end check that drives a real window on made-up sample traffic (it never installs the filter or changes the Mac's settings) and prints `SELFTEST PASS/FAIL` lines. It covers the window and its toolbar (order, labels), the menu bar (its menus, no shortcut used twice, ⌘⌫ never bound, every command answered), the colors (resolved off the main thread, as SwiftUI does, and every color for words at 4.5:1 or more on what it sits on, in light and dark), setting up the filter on a stand-in for macOS (installing, waiting for approval, turning it on, an older filter replaced, a filter that never answers, a copy outside Applications), the Monitor (every app listed, traffic arriving, the sidebar's choice, search, a host chosen and kept chosen as the list reloads, the inspector's connections, a browser's helper named, incoming connections from the local network, ordering by a column and remembering it), seeing more (grouping by domain and by country, the filter bar, the search's words, the map's click, the chart live and from the history, a day and a week ago, a range dragged across the chart, the log following the selection, the map and log drawer, hide rules leaving nothing listed or kept), the rules (loaded from the filter, a deny rule denying, the inspector's rules in precedence order, the rules lists, approving, the editor's round trip: new, changed, turned off, deleted, and drafts that aren't finished, Deny for 5 Minutes on a host), the alert (shown for the program no rule covers, keys held back for a moment, answered, its rule made and its connection allowed), the modes and the filter switch (a silent mode listing a rule for review, the subtitle, off, off for 5 minutes, on), organizing (each new page and its sidebar row, a profile turned on from the menu with its mode, rules, toolbar, subtitle and the mode commands held back, then off; joining the café, home and a network not seen before, renaming and forgetting it; a group turned off and on, a subscribed group's rules; the blocklist catalog, entries listed and turned off, a connection a list denied naming its entry, Allow for One App Only, a list turned off, a catalog list added; Clean Up's findings and ended rules kept or forgotten; rules copied to a profile, moved to a group, raised, denied, edited several at once and focused on; exporting, importing a JSON rule group into a new group and merging it again; a backup made, read back and restored), DNS (its page and sidebar row, ⌘7, the lookups and their filters and search, a listed name blocked even for an app allowed everywhere, the catalog and Test, Settings ▸ DNS's exceptions, servers and blocking, and the proxy turned off and on with macOS, or turned off elsewhere), security (turning the administrator lock on asks an administrator, what isn't locked doesn't, Lock Now, a locked change asking then going through, a closed dialog changing nothing, Settings ▸ Security, the command's install line, Help ▸ Uninstall), uninstalling last (the rules deleted with an administrator's say-so, the filter, DNS proxy and helper removed), `guarddog://` links, the first run's question, About, Settings, Keyboard Shortcuts and the inspector:

```sh
build/DerivedData/Build/Products/Debug/GuardDog.app/Contents/MacOS/GuardDog -GDSelfTest YES -ApplePersistenceIgnoreState YES
```

Other debug launch arguments: `-GDSampleData YES` shows the sample traffic in place of the filter, with a made-up week of history: a browser and its networking process, a mail app, Terminal and curl, macOS's software updates and name lookups, an incoming SSH connection, a PuggleSoft app and an ad-hoc signed tool, reaching example domains and documentation addresses only. `-GDSnapshot name.png` saves a screenshot of the window (or the About or Settings window, or an open sheet) to the app's temporary folder and quits, always on the sample traffic (`-GDSnapshotPrint YES` prints it too, in base64, for when that folder can't be read from outside). Combine it with `-GDDark YES` or `-GDLight YES`, `-GDSidebar Safari` (chooses an app in the sidebar; `rules`, `review`, `temporary`, `cleanup`, `groups`, `blocklists`, `profiles`, `networks` or `dns` a page; `group:Work Tools`, `blocklist:…` or `profile:…` one of them), `-GDSelect Safari/www.example.com` (chooses an app, or one of its hosts), `-GDSearch example`, `-GDInspector NO`, `-GDSetup notInstalled` (or `awaitingApproval`, `filterOff`, `failed`: shows that step of setting up), `-GDShowAbout YES`, `-GDSettings general` (or `alerts`, `monitor`, `"profiles & networks"`, `dns`, `"menu bar"`), `-GDDrawer map` (or `log`), `-GDGroup domain` (or `country`), `-GDPage day` (or `minute`, `fiveMinutes`, `hour`, `week`, `month`, `year`), `-GDShortcuts YES`, `-GDNewRule YES` or `-GDEditRule curl` (the editor, for a new rule or the first whose sentence has those words), `-GDModeChoice YES` (the first run's question), and `-GDOpen catalog` (or `subscribe`, `newGroup`, `newProfile`, `import`, `multiEdit`, `restore`: that sheet; with `-GDSettings dns`, `dnsCatalog`). The sample has two profiles, two networks (it's at home; the café turns Public Wi-Fi on), a group of your own and a subscribed one, two blocklists, a few rules for Clean Up to find, and ten minutes of DNS lookups through two encrypted servers. The sample asks about its ad-hoc tool, so its alert shows in every sample run: `-GDAlerts NO` keeps it away, and `-GDSnapshotAlert YES` takes the alert on its own. GuardDog Helper takes `-GDSampleData YES`, `-GDShowPanel YES` and `-GDSnapshot name.png` (its panel) too. `-GDReinstallFilter YES` installs the filter again as GuardDog opens (`Tools/dev-install.sh` passes it).

For updates: `-UpdateDemo splash|downloading|waiting|installing|restarting|banner|appstore` shows that part of updating with made-up values and no network (combine it with `-GDSnapshot`). `-UpdateFeedURL <address of an update.json>` makes a debug build check there (a server on this Mac can serve one over plain HTTP); with `-UpdateDryRun YES` too, the update installer only checks the downloaded package, then the installation is acted out without the password dialog (nothing is installed) and the app quits where a real update would open the new version. `-AutomaticUpdates NO` starts with the setting off, and `-ShowsSplash NO` opens without the splash screen, as the self-test and screenshots do. The update check writes what it finds to the Mac's log under the Updates category.

## Project layout

```
GuardDog/                    macOS app target (files are picked up automatically by Xcode)
  App/                       Entry point, app delegate, settings, debug-only launch options, sample runs and self-test
  Setup/                     Installing the network filter and turning it on, the window that walks you through it, the
                             first run's question, turning the DNS proxy on and off with macOS, and uninstalling
  Monitor/                   The window: sidebar, the list of apps, domains and hosts, the chart and filter bar, the map
                             and log drawer, the inspector, the toolbar and its status
  Rules/                     The rules table, the editor and its draft, and the commands that change rules
  Organize/                  The pages for groups, blocklists, profiles, networks and Clean Up, their editors and the
                             catalog, importing, exporting, backing up and restoring
  DNS/                       The DNS page, its inspector, Settings ▸ DNS and the server catalog sheet
  Security/                  Settings ▸ Security
  UI/                        Settings, About, menus, Keyboard Shortcuts, following models from AppKit
  Updates/                   The splash screen, the update check, download and installation, the banner
  Resources/                 Asset catalog (app icon, accent color, About window logo), the blocklist and DNS catalogs
Filter/                      The network filter, a system extension: macOS's content filter, reading connections, the
                             filter's service and its XPC listener, downloading subscriptions, telling networks apart,
                             and the DNS proxy with its servers over HTTPS, TLS, QUIC and plain DNS
CommandLine/                 The guarddog command, inside the app: its commands and its link to the filter
Helper/                      GuardDog Helper, inside the app, started by the launch agent in LaunchAgents/: the menu bar
                             icon and its panel, notifications, Wi-Fi names
Shared/                      Code in both the app and the helper: colors, components, app icons, the link to the filter,
                             the rules and settings as the filter has them, the administrator dialog, the connection
                             alert, the traffic chart and the helper's preferences
LaunchAgents/                The helper's launch agent, inside the app
UpdateInstaller/             The update installer service (outside the sandbox), inside the app
Packages/GuardDogKit/        What GuardDog knows about connections (no UI)
  GuardDogKit/               Addresses, connections, code identities and their cache, rules and how they match, their
                             precedence and store, the filter's decisions and alerts, domain names and the Public
                             Suffix List, reading DNS answers and first bytes, the history, the location database and
                             world map, the app and filter's messages, bundle and service names, the traffic ledger,
                             the Monitor's search, filter and tree, profiles, groups, networks, blocklists and their
                             index, rule files, Clean Up, backups, DNS messages and their framing, DNS settings, routing,
                             server health and the lookup log, Settings ▸ Security and its lock, the guarddog command's
                             arguments and output, the notes on macOS's programs, sample traffic
  guarddog-data/             The command that converts the downloaded data for Tools/fetch-data.sh
  PuggleUpdate/              Updates: versions, update.json, the App Store's answer, the command that installs updates
Config/                      Build settings for debug and release builds, and this Mac's signing (Signing.xcconfig)
Data/                        The offline data Tools/fetch-data.sh downloads (not in Git): App/ for the app (locations,
                             world map), Common/ for the app and the filter (Public Suffix List)
Tools/dev-install.sh         Builds the debug app, puts it in /Applications and opens it (see Building and running)
Tools/logs.sh                Shows GuardDog's log messages
Tools/fetch-data.sh          Downloads the offline data releases are built with into Data/
Tools/make-icons.swift       Regenerates the app icon PNGs
Tools/make-installer.sh      Builds the GuardDog.pkg installer and its debug symbols
Tools/release.sh             Releases the next version (see Releasing a new version)
```

## How it works

GuardDog is three programs that work together, and a command:

- **The network filter** (`com.pugglesoft.GuardDog.Filter.systemextension`) is a system extension that macOS runs as its own process, from the moment it's allowed until it's removed, whether GuardDog is open or not. It's a content filter: macOS hands it every new connection on the Mac, TCP and UDP, outgoing and incoming. For each one it reads the two ends, the name the app asked for when macOS passes it on, and the audit tokens of the app the connection belongs to and of the process that made it, then decides: allow it (asking macOS to report its traffic every five seconds, every second while the Monitor is open, and when it closes), drop it, or hold it while someone is asked. It keeps the rules and settings, and is the only part of GuardDog that changes them.
- **The app** (`GuardDog.app`) installs the filter with macOS's system extension requests, turns it on as a firewall-grade content filter, and shows what the filter reports.
- **The helper** (`GuardDog Helper.app`), inside the app, is started at login by a launch agent (or, where macOS won't register the agent, as a login item), and is the one part of GuardDog that opens at login. The app itself never does. It shows the alerts and the menu bar icon, and opens the app with `guarddog://monitor`, `rules`, `review` or `settings`.
- **The command** (`guarddog`, in the app's `Contents/Helpers`) is a plain executable signed as `com.pugglesoft.GuardDog.cli`, which the filter lets in beside the app and helper. It finds the filter's service by reading the filter inside the app around it, says hello as the command line, and sends the same requests the app does. The filter answers every request from it with "turned off" unless Settings ▸ Security allows it or it runs as root.

**Identity.** The filter turns an audit token into an identity by asking macOS for the running code it names and checking its signature: who signed it, decided by which of Apple's signing requirements it meets (never by a certificate's name), its signing identifier and team, its path and its code directory hash. Signed programs are known by team and identifier, so they stay the same program through updates; programs without a trusted signature are known by path and exact code. Each process is looked up once, cached by its full audit token (so a reused process ID is a new process), and the app around a helper is found from its path.

**XPC.** The filter publishes an XPC service whose name is in its Info.plist, under GuardDog's app group, and carries its build number, so a newly installed filter never shares a name with the one it replaces. The app reads that name from the filter inside its own bundle. Each end requires the other to be signed by its own team, and the filter also requires the client to be GuardDog, its helper or its command-line tool. Messages are Codable values in binary property lists: the app says hello, asks for the connections so far, and subscribes; the filter sends what happened in batches at most twice a second, coalescing each connection's traffic, and its status every five seconds. The filter keeps the last 2,000 closed connections, for an app that connects later; connections within the Mac (loopback) it lets through without reporting.

**Deciding.** The rules are compiled into indexes by program, then by exact host, domain (looked up label by label), address and range, so a decision looks at the few rules that could apply rather than all of them. Of the rules that match a connection, the first difference in this order decides which applies:

1. Priority: the rule made when code changed (Deny Any Connection), then high, then normal.
2. Where to: an exact host or a single address, then an address range (the narrower first), then a domain (the longer first), then Bonjour, broadcast, multicast, the local network, and any server last.
3. Fewer ports.
4. A named protocol.
5. Which process: a program and the process connecting for it, then a program, then macOS's own processes (or its services), then any validly signed process, then any process.
6. One direction rather than both.
7. Deny, then Ask, then Allow.
8. The newer rule.

No matching rule (or the filter switched off) leaves the mode to decide. In a silent mode, and when no one can answer, the filter makes a rule for the connection's domain (or host, or address), port and protocol, marked for review. Rules that have ended are left out as they're looked at, and removed within a second. DNS lookups by `/usr/sbin/mDNSResponder` (UDP and TCP to port 53 or 853) are allowed before any of this: holding one would stall name lookups for every app.

**Alerts.** A connection to be asked about is held (macOS lets a TCP connection wait as long as it takes, and a UDP connection 10 seconds). Connections that differ only in their own port wait on the same alert. The filter sends the waiting alerts to the client that shows them for the logged-in person at the Mac: GuardDog Helper when it's connected, else the app. Each answer is sent back with the person's user ID; the filter makes the rule (unless it was for once) and lets every connection waiting on it go, or drops them. The rules are saved at most every 10 seconds, the settings at once, each written whole to a new file that replaces the old.

**Profiles and groups.** A rule applies while it's in no profile or in the one that's on, and in no group or a group that's on. The filter compiles only those rules, again whenever a profile is turned on or a group is turned on or off; a profile's mode, when it has one, takes the place of the one in Settings, and what it decides silently is filed in it. Rules from a subscribed group are made from its file each time it's downloaded, keeping their identifiers while they don't change, so a rule turned off stays off.

**Blocklists.** The filter downloads each list (and each subscribed group) itself, over HTTPS only, with URLSession, at most 64 MB, when it falls due: never downloaded, its interval passed, or an hour after a failure. It reads the list in the form chosen or told from the content, leaving out private and reserved addresses, keeps the raw copy in its folder, and files every entry of the lists that are on in one index: names by their labels from the right, addresses in sorted IPv4 and IPv6 tables. A connection's names and address are looked up there after the rules: an entry decides when no matching rule ranks above it, as a normal-priority deny rule for any process would, and the verdict names the entry, which counts it. Entries turned off are kept by their text, and passed over for the next entry that matches.

**Networks.** The filter watches macOS's network state for the default route changing, then reads the router's hardware address from the Mac's address table (asking for it if it isn't there yet), which needs no permission. A network seen again does what it's set to; a new one is remembered, then what Settings says happens. GuardDog Helper, which can be given Location Services, tells the filter the Wi-Fi name, for a new network's name.

**Backups.** Once a day the filter writes a backup of the rules (but subscribed groups'), groups, blocklists, profiles, networks and settings to its folder, and keeps the last 7. A restore replaces them all, and subscriptions are downloaded again. It needs an administrator: the app asks macOS for the right `com.pugglesoft.GuardDog.restore`, which macOS's default rule grants only to an administrator who gives their name and password, and sends the authorization with the backup; the filter checks the authorization holds the right before it restores anything.

**The administrator lock.** Settings ▸ Security is kept by the filter with the other settings. Before it makes a change, the filter works out what the change is (rules, switching, other settings, the Security settings themselves, or deleting everything) and whether the settings lock it. A locked change from a client that isn't unlocked is answered "locked", with what to tell the administrator. The client then asks macOS for the right `com.pugglesoft.GuardDog.change` (which macOS's default rule grants only to an administrator who gives their name and password) and sends the authorization to the filter, which checks it holds the right and unlocks that one client for five minutes, then sends the change again. Each locked change that goes through extends the five minutes; **Lock Now** ends them. A client running as root (`sudo guarddog`) is always unlocked. With **Verify server names** on, a connection whose name came from its own first bytes is decided twice when the first rule found for it doesn't deny it: again without the name, and the second decision stands. With **Hide other users' connections** on, the filter sends each client only the connections of programs run by the client's own user or by macOS's accounts (user IDs below 500), and leaves out of the history and log the hosts only other people's programs reached; it records which users reached each host for that.

**Names.** A connection's name is, first, the one the app gave macOS. Else the filter looks the address up among the DNS answers it has seen: it watches the replies to macOS's resolver (`mDNSResponder`) as they arrive, without holding or changing them (or, with the DNS proxy on, reads the answers it passes on, with the app each was for), and remembers which names each address answered for, as long as the answer said to, preferring the name the connection's own app looked up. Else, for an outgoing TCP connection, it reads the first bytes the app sends, up to the whole of a secure connection's greeting, for the server name, or a web request's Host, then decides the connection. QUIC and encrypted client hello keep that from being read.

**History.** The filter writes what happened every two seconds, on a queue of its own, to an SQLite database in its folder: each connection as it starts and its totals as it ends (kept a week), and traffic by app, host and minute (kept a month), rolled up by hour (kept as long as the setting says, at most a year). It keeps the last 15 minutes second by second in memory, for the chart's shortest pages, and prunes once a day. The app asks it for the hosts of a time, a chart's bars, or the log, narrowed to what's chosen; hidden connections are decided as usual but never written.

**Offline data.** IP geolocation by [DB-IP](https://db-ip.com) (IP to Country Lite, CC BY 4.0); networks and their organizations from [IPtoASN](https://iptoasn.com) (public domain, PDDL); the world map from [Natural Earth](https://www.naturalearthdata.com) (public domain), its 1:110m countries with the small ones it leaves out taken from the 1:50m map, drawn in the Equal Earth projection; registrable domains from the [Public Suffix List](https://publicsuffix.org) (MPL 2.0). `Tools/fetch-data.sh` converts the address ranges into one sorted table that's read straight from the file, without loading it, so a lookup is a binary search.

**DNS.** The same system extension is also a DNS proxy, which macOS starts while GuardDog's DNS setting is on (the app turns it on and off with macOS's DNS proxy setting, and notices when it's turned off elsewhere). macOS hands it every lookup on the Mac, over UDP or TCP, with the audit token of the app that asked. The proxy reads the question; a name a blocklist has (when Settings says so, and no rule ranks above the entry) gets "no such domain" back at once. Otherwise it picks where the lookup goes: a VPN's domains (from macOS's DNS settings, the longest match winning), local names, the chosen servers' own names and the exceptions go to the network's own servers; everything else to the chosen servers, over DNS over HTTPS (HTTP/2 POST of the DNS message, with ID 0), DNS over TLS (one connection kept open, lookups sent one after another with their IDs rewritten), DNS over QUIC (a stream for each lookup) or plain DNS. The first server is asked first, the second 0.2 seconds later if it hasn't answered, and the first answer wins; three failures in a row move a server to the back for a minute, and a lookup neither answers in 4 seconds goes to the network's servers or fails. Each answer is read for the addresses it gives, remembered as that app's names for them (so the filter names that app's connections by them), and logged with the app, the time it took and who answered. The filter's own connections, to the DNS servers and lists, are never held or denied.

**Updating the filter.** When the app opens, it asks macOS which version of the filter is installed and, if it isn't the one inside the app, asks macOS to replace it; the new filter starts under its new service name, and the app connects to it. It then checks the filter is turned on, and that it answers within 20 seconds, trying again before saying it isn't working.

## Contributing

Contributions are welcome. Before your first pull request can be merged, you'll be asked to agree to the PuggleSoft Contributor License Agreement; see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

GuardDog is free software, released under the GNU General Public License v3.0. See [LICENSE](LICENSE).

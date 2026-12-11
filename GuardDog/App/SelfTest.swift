#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// `-GDSelfTest YES`: drives the app with the sample traffic and prints `SELFTEST PASS` or `SELFTEST FAIL` for each
/// check, then `SELFTEST DONE` and quits. It never installs the network filter or changes the Mac's settings, and doesn't
/// need GuardDog to be in front.
@MainActor
enum SelfTest {
    private(set) static var passed = 0
    private(set) static var failed = 0

    static func runIfRequested(_ delegate: AppDelegate) {
        guard UserDefaults.standard.bool(forKey: "GDSelfTest") else { return }
        // A test started from a script runs behind other windows: keep macOS from napping it.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "GuardDog self-test")
        Task { @MainActor in
            await run(delegate)
            ProcessInfo.processInfo.endActivity(activity)
            print("SELFTEST DONE \(passed) passed, \(failed) failed")
            fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }

    static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
            print("SELFTEST PASS \(name)")
        } else {
            failed += 1
            let extra = detail()
            print("SELFTEST FAIL \(name)" + (extra.isEmpty ? "" : " — \(extra)"))
        }
        fflush(stdout)
    }

    /// Waits until `condition` holds (up to `seconds`), and says whether it did.
    static func waitFor(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private static func run(_ delegate: AppDelegate) async {
        guard let app = delegate.app, let controller = app.mainWindow, let window = controller.window else {
            check("the main window opens", false)
            return
        }
        check("the main window opens, titled GuardDog", window.isVisible && window.title == "GuardDog")
        // SwiftUI resolves colors on its own threads too (its animation thread, as a view animates in): a theme color
        // tied to the main actor stops the app there.
        let resolvedOffMain = await Task.detached { Theme.dynamicNS(light: 0xE97502, dark: 0xFF9F43).usingColorSpace(.sRGB) != nil }.value
        check("the theme's colors resolve off the main thread, as SwiftUI's animation thread resolves them", resolvedOffMain)
        checkThemeContrast()
        checkToolbar(controller)
        checkMenus()
        await checkSetup()
        await checkSidebarStyles(app, controller)
        await checkInspector(app, controller)
        await checkLayouts(app, controller)
        await checkMonitor(app, controller)
        await checkSeeingMore(app, controller)
        await checkMonitorParity(app, controller)
        await checkMap(app, controller)
        checkPlaces(app)
        await checkMyPlace(app, controller)
        await checkStatistics(app, controller)
        await checkChoosingSeveral(app, controller)
        await checkLiveUpdates(app, controller)
        await checkCapture(app, controller)
        await checkRules(app, controller)
        await checkAlert(app, controller)
        await checkCues(app, controller)
        // After the alert: a profile that denies silently decides the alerts waiting.
        await checkOrganizing(app, controller)
        await checkBlocklistFiles(app, controller)
        await checkRuleList(app, controller)
        await checkDNS(delegate, app, controller)
        await checkWidgets(app)
        await checkSecurity(app, controller)
        await checkModes(delegate, app, controller)
        await checkWindows(app, controller)
        await checkPanel(delegate, app, controller)
        await checkPreferences(app)
        await checkHelperRow(app)
        await checkMapPanel(app, controller)
        await checkMapSearch(app, controller)
        await checkMacOSGroup(app, controller)
        await checkLookups(app, controller)
        await checkMapOrder(app, controller)
        await checkUpdateLink(delegate, app, controller)
        await checkCheckForUpdates(controller)
        await checkUninstall(app)
    }

    // MARK: The toolbar and menus

    private static func checkToolbar(_ controller: MainWindowController) {
        let identifiers = controller.window?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []
        typealias Item = MainWindowController.ToolbarItem
        let expected = [NSToolbarItem.Identifier.sidebarTrackingSeparator, Item.sidebar, Item.status, Item.mode, Item.profile, Item.layout,
                        .flexibleSpace, Item.allow, Item.deny, Item.newRule, Item.search, .inspectorTrackingSeparator, Item.inspector].map(\.rawValue)
        check("the toolbar has the sidebar button, the status, the mode, the profile, the view, Allow, Deny, New Rule, search and the inspector button, in that order",
              identifiers == expected, identifiers.joined(separator: ", "))
        let labelled = controller.window?.toolbar?.items.filter { $0.view != nil || $0.action != nil }.allSatisfy { !$0.label.isEmpty } ?? false
        check("every toolbar item has a label", labelled)
        check("the toolbar shows icons with labels", controller.window?.toolbar?.displayMode == .iconAndLabel)
    }

    private static func checkMenus() {
        guard let menu = NSApp.mainMenu else {
            check("the menu bar is built", false)
            return
        }
        let titles = menu.items.compactMap { $0.submenu?.title }
        check("the menu bar has GuardDog, File, Edit, View, Connection, Filter, Window and Help",
              titles == ["GuardDog", "File", "Edit", "View", "Connection", "Filter", "Window", "Help"], titles.joined(separator: ", "))
        let keys = MenuBuilder.keyEquivalents(in: menu)
        let repeated = Dictionary(grouping: keys, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        check("no key equivalent is used twice in the menu bar", repeated.isEmpty, repeated.joined(separator: ", "))
        let deleteBound = keys.contains { $0.hasSuffix("-\u{8}") || $0.hasSuffix("-\u{7F}") }
        check("⌘⌫ is never bound", !deleteBound)
        // ⇧⌘3, ⇧⌘4 and ⇧⌘5 take screenshots.
        let shift = NSEvent.ModifierFlags([.command, .shift]).rawValue
        let screenshots = ["3", "4", "5"].map { "\(shift)-\($0)" }
        check("the screenshot shortcuts are left to macOS", !keys.contains { screenshots.contains($0) })
        // Every command the main window answers is one it has.
        let windowActions = [#selector(MainWindowController.toggleInspector(_:)), #selector(MainWindowController.focusSearch(_:)),
                             #selector(MainWindowController.showKeyboardShortcuts(_:)), #selector(MainWindowController.reinstallFilter(_:)),
                             #selector(MainWindowController.openExtensionSettings(_:)), #selector(MainWindowController.newRule(_:)),
                             #selector(MainWindowController.allowSelection(_:)), #selector(MainWindowController.denySelection(_:)),
                             #selector(MainWindowController.allowSelectionForAWhile(_:)), #selector(MainWindowController.denySelectionForAWhile(_:)),
                             #selector(MainWindowController.showRulesForSelection(_:)), #selector(MainWindowController.showMonitor(_:)),
                             #selector(MainWindowController.showRules(_:)), #selector(MainWindowController.showToReview(_:)),
                             #selector(MainWindowController.setModeAsk(_:)), #selector(MainWindowController.setModeAllowSilently(_:)),
                             #selector(MainWindowController.setModeDenySilently(_:)), #selector(MainWindowController.toggleFilter(_:)),
                             #selector(MainWindowController.filterOffForAWhile(_:)),
                             #selector(MainWindowController.toggleLog(_:)), #selector(MainWindowController.groupByApp(_:)),
                             #selector(MainWindowController.groupByDomain(_:)), #selector(MainWindowController.groupByCountry(_:)),
                             #selector(MainWindowController.focusOnSelection(_:)), #selector(MainWindowController.hideSelection(_:)),
                             #selector(MainWindowController.removeSelectionFromList(_:)), #selector(MainWindowController.searchFor(_:)),
                             #selector(MainWindowController.showDNS(_:)), #selector(MainWindowController.allowSelectionForAnHour(_:)),
                             #selector(MainWindowController.denySelectionForAnHour(_:)), #selector(MainWindowController.allowSelectionUntilLogout(_:)),
                             #selector(MainWindowController.denySelectionUntilLogout(_:)), #selector(MainWindowController.copySelectionDomain(_:)),
                             #selector(MainWindowController.copySelectionAddresses(_:)), #selector(MainWindowController.copySelectionPath(_:)),
                             #selector(MainWindowController.showSelectionInFinder(_:)), #selector(MainWindowController.sortConnections(_:))]
        check("the main window answers its menu commands", windowActions.allSatisfy { MainWindowController.instancesRespond(to: $0) })
    }

    // MARK: Setting up the filter

    /// The setup's steps, with a stand-in for macOS: installing, allowing, turning on, connecting, and a filter that
    /// doesn't answer.
    private static func checkSetup() async {
        let fresh = SampleFilterInstaller()
        fresh.state = .notInstalled
        fresh.filterEnabled = false
        let setup = FilterSetup(installer: fresh, requiresApplicationsFolder: false, bundledBuild: "1") { SampleFilterLink() }
        setup.start()
        check("with no filter installed, the setup waits for the person to ask", await waitFor { setup.state == .notInstalled }, "\(setup.state)")
        setup.install()
        check("installing turns the filter on and connects to it", await waitFor { setup.state.isRunning }, "\(setup.state)")
        check("the link to the filter is kept", setup.link != nil)

        let off = SampleFilterInstaller()
        off.filterEnabled = false
        let offSetup = FilterSetup(installer: off, requiresApplicationsFolder: false, bundledBuild: "1") { SampleFilterLink() }
        offSetup.start()
        check("a filter turned off stays off as GuardDog opens, and says so", await waitFor { offSetup.state == .filterOff }, "\(offSetup.state)")
        offSetup.turnOnFilter()
        check("Turn On turns it on and connects", await waitFor { offSetup.state.isRunning }, "\(offSetup.state)")

        let outdated = SampleFilterInstaller()
        outdated.state = .enabled(build: "0")
        let outdatedSetup = FilterSetup(installer: outdated, requiresApplicationsFolder: false, bundledBuild: "1") { SampleFilterLink() }
        outdatedSetup.start()
        check("an older filter is replaced by this copy's as GuardDog opens",
              await waitFor { outdatedSetup.state.isRunning } && outdated.state == .enabled(build: "1"), "\(outdatedSetup.state)")

        let silent = FilterSetup(installer: SampleFilterInstaller(), requiresApplicationsFolder: false, bundledBuild: "1") { FailingFilterLink() }
        silent.start()
        check("a filter that never answers is reported, after trying for a while",
              await waitFor(FilterXPC.helloTimeout + 6) { if case .failed = silent.state { true } else { false } }, "\(silent.state)")

        let outside = FilterSetup(installer: SampleFilterInstaller(), requiresApplicationsFolder: true, bundledBuild: "1") { SampleFilterLink() }
        outside.start()
        check("a copy outside Applications says it must be moved there", outside.state == .notInApplications)
        check("every setup step has words for the subtitle",
              [FilterSetupState.checking, .notInApplications, .notInstalled, .installing, .awaitingApproval, .needsRestart, .filterOff, .connecting,
               .failed("x")].allSatisfy { !$0.title.isEmpty })
    }

    // MARK: The Monitor

    private static func checkMonitor(_ app: AppModel, _ controller: MainWindowController) async {
        await showLayout(.details, app, controller)
        let monitor = app.monitor
        check("the sample filter runs", await waitFor { app.setup.state.isRunning }, "\(app.setup.state)")
        let expectedApps = SampleTraffic.apps.count
        check("the Monitor lists every app that connected", await waitFor { monitor.allApps.count == expectedApps },
              "\(monitor.allApps.count) of \(expectedApps)")
        let list = controller.content.list
        // (macOS's background programs, under one row of their own.)
        let appRowCount = { monitor.apps.filter { !monitor.isUnderMacOS($0.id) }.count + (monitor.apps.contains { monitor.isUnderMacOS($0.id) } ? 1 : 0) }
        check("the list shows a row for each app, and one for macOS’s programs", await waitFor { list.visibleRowCount == appRowCount() },
              "\(list.visibleRowCount) of \(appRowCount())")
        let sidebarRows = controller.sidebar.outlineView.numberOfRows
        check("the sidebar lists All Connections, DNS, the five rules lists, Clean Up, the groups, blocklists, profiles and networks, under their headings, and no apps (the panel and the list have them)",
              sidebarRows == 14,
              "\(sidebarRows)")

        let before = (monitor.revision, monitor.totals.received)
        check("traffic keeps arriving", await waitFor(6) { monitor.revision > before.0 && monitor.totals.received > before.1 })
        check("the subtitle says what GuardDog does with new connections", controller.window?.subtitle.hasPrefix("Asking about new connections") == true,
              controller.window?.subtitle ?? "")

        // The sidebar's choice.
        guard let safari = monitor.allApps.first(where: { $0.identity == SampleTraffic.safari }) else {
            check("Safari is listed", false)
            return
        }
        monitor.sidebar = .app(safari.id)
        check("focusing on an app shows only its connections, opened",
              await waitFor { monitor.apps.map(\.id) == [safari.id] && list.visibleRowCount == 1 + (monitor.nodes.first?.children.count ?? 0) },
              "\(monitor.apps.count) apps, \(list.visibleRowCount) rows")
        let sidebarOutline = controller.sidebar.outlineView
        let allConnectionsChosen = await waitFor {
            (sidebarOutline.item(atRow: sidebarOutline.selectedRow) as? SidebarController.Node)?.kind == .allConnections
        }
        check("…with All Connections still chosen in the sidebar, as the sidebar reloads", allConnectionsChosen && monitor.sidebar == .app(safari.id),
              "\(monitor.sidebar)")
        monitor.sidebar = .allConnections
        check("All Connections shows every app again", await waitFor { monitor.apps.count == expectedApps })

        // Searching.
        monitor.search = "example.org"
        check("searching keeps only the hosts that match",
              !monitor.apps.isEmpty && monitor.apps.allSatisfy { $0.hosts.allSatisfy { $0.name.contains("example.org") } })
        monitor.search = "Terminal"
        check("searching for an app's name keeps the app", monitor.apps.map(\.identity.displayName) == ["Terminal"])
        monitor.search = ""

        // Choosing a host: the inspector has its connections, and Safari's go through WebKit's networking process.
        guard let host = monitor.app(safari.id)?.hosts.first else {
            check("Safari has hosts", false)
            return
        }
        list.expand(appID: safari.id)
        monitor.selection = .host(app: safari.id, host: host.id)
        monitor.refreshSoon(immediately: true)
        check("choosing a host keeps it chosen as the list reloads",
              await waitFor { (list.outlineView.item(atRow: list.outlineView.selectedRow) as? ConnectionListController.Row)?.node.host?.id == host.id })
        let flows = monitor.flows(for: .host(app: safari.id, host: host.id))
        check("the inspector has the host's connections", !flows.isEmpty && flows.allSatisfy { $0.facts.remoteName == host.name })
        check("a browser's connections show the process that made them", host.viaNames == ["WebKit Networking"], host.viaNames.joined())
        let incoming = monitor.allApps.flatMap(\.hosts).filter { $0.direction == .incoming }
        check("incoming connections are listed apart, from the local network", !incoming.isEmpty && incoming.allSatisfy { $0.scope == .localNetwork })

        // Ordering by a column.
        list.outlineView.sortDescriptors = [NSSortDescriptor(key: ConnectionListController.Column.received.rawValue, ascending: false)]
        check("ordering by a column orders by traffic, and remembers it", monitor.order == .traffic && app.settings.order == .traffic)
        let traffic = monitor.apps.map { $0.sent + $0.received }
        check("the busiest app comes first", traffic == traffic.sorted(by: >))
        list.outlineView.sortDescriptors = [NSSortDescriptor(key: ConnectionListController.Column.name.rawValue, ascending: true)]
        monitor.selection = nil
    }

    // MARK: Other windows

    private static func checkWindows(_ app: AppModel, _ controller: MainWindowController) async {
        AboutWindowController.show()
        let about = NSApp.windows.first { $0.windowController is AboutWindowController }
        check("About GuardDog opens with the logo and the version",
              about?.isVisible == true && NSImage(named: "AboutLogo") != nil && AboutView.version.hasPrefix("Version "))
        about?.close()

        SettingsWindowController.show(app)
        let settings = NSApp.windows.first { $0.identifier?.rawValue == "GuardDogSettings" }
        check("Settings opens", settings?.isVisible == true)
        let tabs = (settings?.contentViewController as? NSTabViewController)?.tabViewItems.map(\.label) ?? []
        check("Settings has General, Alerts, Notifications, Monitor, Profiles & Networks, DNS, Menu Bar, Security, Integrations and Advanced",
              tabs == ["General", "Alerts", "Notifications", "Monitor", "Profiles & Networks", "DNS", "Menu Bar", "Security", "Integrations",
                       "Advanced"],
              tabs.joined(separator: ", "))
        settings?.close()

        controller.showKeyboardShortcuts(nil)
        check("Keyboard Shortcuts opens over the window", await waitFor { controller.window?.attachedSheet != nil })
        if let sheet = controller.window?.attachedSheet {
            // Esc closes it, as Done does.
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
                                          context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)
            if let escape { _ = sheet.performKeyEquivalent(with: escape) }
            check("Esc closes Keyboard Shortcuts", await waitFor { controller.window?.attachedSheet == nil })
            if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
        }

        let wasCollapsed = controller.inspectorItem.isCollapsed
        controller.toggleInspector(nil)
        check("the inspector shows and hides", await waitFor { controller.inspectorItem.isCollapsed != wasCollapsed })
        controller.toggleInspector(nil)
    }
}
#endif

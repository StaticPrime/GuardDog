#if DEBUG
import AppKit
import GuardDogKit

/// Launch arguments for checking the app without clicking through it, all starting with `GD`:
/// `-GDSampleData YES` shows the made-up sample traffic instead of installing and reaching the network filter;
/// `-GDSnapshot <file name>` writes a PNG of the window to the app's temporary folder (with `-GDSnapshotPrint YES` it
/// prints it as base64) and quits. The rest set up what the snapshot shows (see `setUp`). `-GDReinstallFilter YES`
/// installs the filter again as GuardDog opens, even at the same version (Tools/dev-install.sh passes it).
enum DebugLaunchOptions {
    static var defaults: UserDefaults { .standard }

    /// Snapshots and the self-test always use the sample traffic, so automated runs never install the filter or change
    /// the Mac's settings.
    static var usesSampleData: Bool {
        defaults.bool(forKey: "GDSampleData") || isAutomated
    }

    /// A self-test or a snapshot: no splash.
    static var isAutomated: Bool {
        defaults.bool(forKey: "GDSelfTest") || defaults.string(forKey: "GDSnapshot") != nil
    }

    static var reinstallsFilter: Bool { defaults.bool(forKey: "GDReinstallFilter") }

    /// `-GDPublicAddress <address>`: GuardDog takes it for this Mac's public address, which places the Mac on the map
    /// (where the map's lines start), instead of looking for one. Sample runs never look for one without it.
    static var publicAddress: String? { defaults.string(forKey: "GDPublicAddress") }

    /// A fresh folder for what sample runs keep (downloaded updates), so the real ones are never touched.
    static let sampleStorage = FileManager.default.temporaryDirectory
        .appendingPathComponent("GuardDog Sample \(UUID().uuidString)", isDirectory: true)

    /// Settings for sample runs, emptied at launch so every run starts the same way.
    static let sampleDefaults: UserDefaults = {
        let name = "com.pugglesoft.GuardDog.sample"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }()

    /// The app with the sample traffic in place of the filter. `-GDSetup notInstalled|awaitingApproval|filterOff|failed`
    /// starts the setup at that step instead, for its screenshots.
    static func makeSampleAppModel() -> AppModel {
        let installer = SampleFilterInstaller()
        switch defaults.string(forKey: "GDSetup") {
        case "notInstalled": installer.state = .notInstalled
        case "awaitingApproval": installer.state = .awaitingApproval
        case "filterOff": installer.filterEnabled = false
        default: break
        }
        let failing = defaults.string(forKey: "GDSetup") == "failed"
        let modeChoice = defaults.bool(forKey: "GDModeChoice")
        let setup = FilterSetup(installer: installer, requiresApplicationsFolder: false, bundledBuild: "1") {
            failing ? FailingFilterLink() as any FilterLink : SampleFilterLink(hasChosenMode: !modeChoice)
        }
        HelperPreferences.sampleDefaults = sampleDefaults
        let app = AppModel(settings: AppSettings(defaults: sampleDefaults, sharedDefaults: sampleDefaults), setup: setup, isSample: true)
        // The sample's alert shows in every sample run, except snapshots that are about something else.
        if defaults.object(forKey: "GDAlerts") != nil, !defaults.bool(forKey: "GDAlerts") { app.alerts.isEnabled = false }
        if let layout = monitorLayout { app.settings.monitorLayout = layout }
        setUpPanes(app.settings)
        return app
    }

    /// `-GDSidebarStyle minimized|full|hidden`: the sidebar a sample run starts with (hidden: as View ▸ Hide Sidebar
    /// leaves it); `-GDInspector YES|NO`: whether the inspector is open. Without them, the sample's emptied settings start
    /// with the rail of icons and the inspector closed.
    private static func setUpPanes(_ settings: AppSettings) {
        if defaults.object(forKey: "GDInspector") != nil { settings.inspectorShown = defaults.bool(forKey: "GDInspector") }
        guard let name = defaults.string(forKey: "GDSidebarStyle") else { return }
        if name == "hidden" {
            settings.sidebarHidden = true
        } else if let style = SidebarStyle(rawValue: name) {
            settings.sidebarStyle = style
        }
    }

    /// `-GDMonitorLayout map|details|statistics`: the Monitor's layout a sample run (a snapshot or the self-test too)
    /// starts in, before the window opens. Without it, the sample's emptied settings start in the Map layout.
    static var monitorLayout: MonitorLayout? {
        defaults.string(forKey: "GDMonitorLayout").flatMap(MonitorLayout.init)
    }

    /// `-GDSidebar rules|review|temporary|recent|denied|cleanup|groups|blocklists|profiles|networks`, or `group:<name>`,
    /// `blocklist:<name>`, `profile:<name>`, chooses a page of the rules part.
    private static func rulesPage(_ name: String, library: RuleLibrary) -> SidebarItem? {
        let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            switch parts[0].lowercased() {
            case "group": return library.groups.first { $0.name == parts[1] }.map { .group($0.id) }
            case "blocklist": return library.blocklists.first { $0.name == parts[1] }.map { .blocklist($0.id) }
            case "profile": return library.profiles.first { $0.name == parts[1] }.map { .profile($0.id) }
            default: return nil
            }
        }
        switch name.lowercased() {
        case "rules": return .rules(.all)
        case "review": return .rules(.toReview)
        case "temporary": return .rules(.temporary)
        case "recent": return .rules(.recentChanges)
        case "denied": return .rules(.denied)
        case "cleanup": return .cleanUp
        case "groups": return .groups
        case "blocklists": return .blocklists
        case "profiles": return .profiles
        case "networks": return .networks
        case "dns": return .dns
        default: return nil
        }
    }

    /// Sets up what a sample run or a snapshot shows.
    static func runIfRequested(_ delegate: AppDelegate) {
        guard usesSampleData, !defaults.bool(forKey: "GDSelfTest") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { setUp(delegate) }
        guard let name = defaults.string(forKey: "GDSnapshot") else { return }
        let delay = defaults.double(forKey: "GDSnapshotDelay") > 0 ? defaults.double(forKey: "GDSnapshotDelay") : 2.6
        // A timer in the common modes fires while a menu is open, too.
        let timer = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { snapshot(name, delegate: delegate) } }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// `-GDSidebar <app name>|rules|review|temporary` chooses an app or a rules list in the sidebar; `-GDSelect <app
    /// name>[/<host>][,…]` chooses a row (opening its app), or several; `-GDSearch <text>` searches;
    /// `-GDShowAbout YES`, `-GDSettings general|alerts` and `-GDShortcuts YES` open those windows; `-GDNewRule YES` and
    /// `-GDEditRule <words>` open the rule editor; `-GDModeChoice YES` asks how to start; `-GDAlerts NO` keeps the
    /// sample's alert from showing.
    private static func setUp(_ delegate: AppDelegate) {
        guard let app = delegate.app, let window = app.mainWindow else { return }
        let monitor = app.monitor
        // `-GDDrawer log|closed` opens or closes the drawer; `-GDGroup app|domain|country` arranges the list; `-GDPage minute|fiveMinutes|
        // hour|day|week|month|year` sets the chart's page.
        if let drawer = defaults.string(forKey: "GDDrawer") { app.settings.drawer = DrawerTab(rawValue: drawer) }
        if let grouping = defaults.string(forKey: "GDGroup").flatMap(TrafficGrouping.init) { monitor.grouping = grouping }
        if let name = defaults.string(forKey: "GDSidebar") {
            if let page = rulesPage(name, library: app.state.library) {
                monitor.sidebar = page
            } else if let summary = monitor.allApps.first(where: { $0.identity.displayName == name }) {
                monitor.sidebar = .app(summary.id)
            }
        }
        if let text = defaults.string(forKey: "GDSearch") { monitor.search = text }
        if let targets = defaults.string(forKey: "GDSelect") {
            // Several rows, separated by commas: chosen together, as ⌘-click chooses them.
            let chosen = targets.split(separator: ",").compactMap { target -> MonitorSelection? in
                let parts = target.trimmingCharacters(in: .whitespaces).split(separator: "/", maxSplits: 1).map(String.init)
                guard let summary = monitor.apps.first(where: { $0.identity.displayName == parts.first }) else { return nil }
                if parts.count == 2, let host = summary.hosts.first(where: { $0.name == parts[1] }) {
                    window.content.list.expand(appID: summary.id)
                    return .host(app: summary.id, host: host.id)
                }
                return .app(summary.id)
            }
            if !chosen.isEmpty {
                monitor.selections = chosen
                monitor.refreshSoon(immediately: true)
            }
        }
        // `-GDOlderHost YES` adds a Safari connection to older.example.org that ended 3 minutes ago: the Map view lists it
        // for the last 5 minutes, not the last 2.
        if defaults.bool(forKey: "GDOlderHost") {
            let id = UUID(), ended = Date().addingTimeInterval(-180)
            let facts = FlowFacts(id: id, started: ended.addingTimeInterval(-60), direction: .outgoing, transport: .tcp,
                                  remote: NetworkEndpoint(address: "198.51.100.23", port: 443), local: nil, remoteHostname: "older.example.org",
                                  app: SampleTraffic.safari, via: nil, pid: 0)
            monitor.load([FlowRecord(facts: facts, traffic: FlowTraffic(id: id, received: 20_000, sent: 4_000, at: ended), closed: ended,
                                     verdict: FlowVerdict(.allowed, .rule, rule: nil))])
        }
        // The page last: a history page lists nothing until the history comes, and the row is chosen by then.
        if let page = defaults.string(forKey: "GDPage").flatMap(ChartPage.init) { monitor.page = page }
        // `-GDFromNow YES` lists only what happens from now on; `-GDLogLine YES` chooses the log's newest line once it's in,
        // so the inspector shows it.
        if defaults.bool(forKey: "GDFromNow") { monitor.startFromNow() }
        // `-GDDirection incoming|outgoing` and `-GDVerdict allowed|denied|toReview|told` set the filters; `-GDMapMenu
        // direction|verdict|time` opens that menu of the Map view's search field, for its snapshot.
        if let direction = defaults.string(forKey: "GDDirection").flatMap(FlowDirection.init) { monitor.direction = direction }
        if let verdict = defaults.string(forKey: "GDVerdict").flatMap(VerdictFilter.init) { monitor.verdict = verdict }
        if let name = defaults.string(forKey: "GDMapMenu"), let kind = MapSearchBar.Kind.allCases.first(where: { $0.name.lowercased() == name }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { window.mapSearchBar?.buttons[kind]?.openMenu() }
        }
        if defaults.bool(forKey: "GDLogLine") {
            Task {
                for _ in 0..<60 where monitor.log.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                monitor.logChoice = monitor.log.first { $0.verdict.ruleID != nil } ?? monitor.log.first
            }
        }
        if defaults.bool(forKey: "GDShowAbout") { AboutWindowController.show() }
        if let pane = defaults.string(forKey: "GDSettings") {
            SettingsWindowController.show(app, pane: SettingsWindowController.Pane.allCases.first { $0.title.lowercased() == pane.lowercased() })
        }
        if defaults.bool(forKey: "GDShortcuts") { KeyboardShortcutsSheet.show(over: window.window) }
        if defaults.bool(forKey: "GDNewRule") { app.actions.newRule() }
        if let text = defaults.string(forKey: "GDEditRule"), let rule = app.state.rules.first(where: { $0.sentence.localizedCaseInsensitiveContains(text) }) {
            app.actions.edit(rule)
        }
        // `-GDSelectRule <words>` chooses the first rule whose sentence has them, for the inspector.
        if let text = defaults.string(forKey: "GDSelectRule"), let rule = app.state.rules.first(where: { $0.sentence.localizedCaseInsensitiveContains(text) }) {
            app.monitor.ruleSelection = [rule.id]
        }
        // `-GDOpen catalog|subscribe|newGroup|newProfile|restore|import|migrate|multiEdit|importBlocklists|ownBlocklist` opens
        // that sheet.
        switch defaults.string(forKey: "GDOpen") {
        case "catalog": app.actions.addBlocklists()
        case "subscribe": app.actions.subscribeToGroup()
        case "newGroup": app.actions.newGroup()
        case "newProfile": app.actions.newProfile()
        case "restore": app.actions.restore()
        case "multiEdit": app.actions.editSeveral(app.state.rules.filter { $0.origin != .factory }.prefix(3).map(\.id))
        case "migrate":
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Backup.\(Migration.fileExtension)")
            try? SampleTraffic.otherFirewallBackup.write(to: file)
            app.actions.importFromAnotherFirewall(file)
        case "importBlocklists":
            // A blocklists file with the sample's own lists (added already), a list to download and one from a file.
            let own = Data("# My own list\n0.0.0.0 ads.example.org\n0.0.0.0 tracker.example.org\n".utf8)
            var items = app.state.library.blocklists.compactMap { list in
                list.subscription.map { BlocklistExport.Item(name: list.name, format: list.format, address: $0.url, interval: $0.interval) }
            }
            items.append(BlocklistExport.Item(name: "Team Blocklist", format: .domains, address: URL(string: "https://lists.example.com/team.txt"),
                                              interval: .weekly))
            items.append(BlocklistExport.Item(name: "My Own List", format: .automatic, file: own))
            items.append(BlocklistExport.Item(name: "Old List", format: .hosts, address: URL(string: "http://lists.example.com/old.txt")))
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Lists.\(BlocklistExport.fileExtension)")
            try? BlocklistExport(lists: items, turnedOff: ["tracker.example.net"]).encoded().write(to: file)
            app.actions.importBlocklists(from: file)
        case "ownBlocklist":
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("My Own List.txt")
            try? Data("# My own list\n0.0.0.0 ads.example.org\n0.0.0.0 tracker.example.org\nnot a name!\n".utf8).write(to: file)
            app.actions.importBlocklists(from: file)
        case "import":
            if let url = URL(string: "https://rules.example.com/team.lsrules"), let data = SampleTraffic.download(url) {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("Team Rules.lsrules")
                try? data.write(to: file)
                app.actions.importRules(from: file)
            }
        default: break
        }
        // `-GDCapture <app name>` captures the app's traffic into a temporary file (its window shows over the Monitor).
        if let name = defaults.string(forKey: "GDCapture"),
           let summary = monitor.allApps.first(where: { $0.identity.displayName == name }) {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name) Traffic.pcap")
            CaptureController.shared.start(summary.identity, url: file, app: app)
        }
    }

    private static func snapshot(_ name: String, delegate: AppDelegate) {
        if WidgetGallery.isRequested { return WidgetGallery.snapshot(name, app: delegate.app) }
        let windows = NSApp.windows.filter { $0.isVisible && $0.frame.width > 1 }
        let main = delegate.app?.mainWindow?.window
        let about = windows.first { $0.windowController is AboutWindowController }
        let settings = windows.first { $0.identifier?.rawValue == "GuardDogSettings" }
        // `-GDSnapshotAlert YES`: the connection alert by itself.
        let alert = defaults.bool(forKey: "GDSnapshotAlert") ? windows.first { $0.identifier?.rawValue == "GuardDogAlert" } : nil
        // `-GDSnapshotCapture YES`: a capture's window by itself.
        let capture = defaults.bool(forKey: "GDSnapshotCapture") ? windows.first { $0.identifier?.rawValue == "GuardDogCapture" } : nil
        // A sheet over Settings (the DNS server catalog) by itself.
        guard let base = alert ?? capture ?? about ?? settings?.attachedSheet ?? settings ?? main else {
            print("GDSnapshot: no window")
            exit(1)
        }
        // The window, then every window of GuardDog's over it (sheets, popovers, menus), each drawn where it is.
        let others = base === main ? windows.filter { $0 !== base && $0.frame.intersects(base.frame) && $0 !== about && $0 !== settings
            && $0.identifier?.rawValue != "GuardDogAlert" } : []
        let scale = base.backingScaleFactor
        let size = NSSize(width: base.frame.width * scale, height: base.frame.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0) else { exit(1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for window in [base] + others.sorted(by: { $0.level.rawValue < $1.level.rawValue }) {
            guard let image = windowImage(window) else { continue }
            let origin = NSPoint(x: (window.frame.minX - base.frame.minX) * scale, y: (window.frame.minY - base.frame.minY) * scale)
            image.draw(in: NSRect(x: origin.x, y: origin.y, width: window.frame.width * scale, height: window.frame.height * scale))
        }
        NSGraphicsContext.restoreGraphicsState()
        let png = rep.representation(using: .png, properties: [:])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? png?.write(to: url)
        print("GDSnapshot: \(url.path)")
        if defaults.bool(forKey: "GDSnapshotPrint"), let png { print("GDSnapshotData: " + png.base64EncodedString()) }
        fflush(stdout)
        exit(0)
    }

    /// One window as the window server draws it, whatever is in front of it (through `CGWindowListCreateImage`,
    /// looked up at run time: it's deprecated, but a debug build may still use it), else drawn by its views.
    /// `-GDSnapshotViews YES` always draws the views: the window server's images are blank while the screen is locked.
    static func windowImage(_ window: NSWindow) -> NSImage? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if !defaults.bool(forKey: "GDSnapshotViews"), let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
            let create = unsafeBitCast(symbol, to: Create.self)
            if let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue() {
                return NSImage(cgImage: image, size: window.frame.size)
            }
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }
}

/// A filter that never answers: for the setup's failure screen.
@MainActor
final class FailingFilterLink: FilterLink {
    var onEvents: (([FilterEvent]) -> Void)?
    var onLost: ((String) -> Void)?
    func connect(role: ClientRole) async throws -> FilterStatus { throw FilterLinkError("GuardDog’s network filter didn’t answer.") }
    func send(_ request: FilterRequest) async throws -> FilterResponse { .failure("Not connected.") }
    func disconnect() {}
}
#endif

#if DEBUG
import AppKit
import GuardDogKit

/// The Monitor's finer points: Float on Top, From Now, the 10-minute chart and its zooming, Sort By ▸ Denied, the rows'
/// badges, the network extensions' switch, Sound or Notification, Delete Rule and Reset, Show Recently Used Rules, Show in
/// Blocklist, the log's lines, the map's zoom, and what the inspector reads (Code ID, continent, the developer's note).
/// Everything changed is put back.
extension SelfTest {
    static func checkMonitorParity(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let sidebar = monitor.sidebar
        let order = monitor.order
        monitor.sidebar = .allConnections
        monitor.selection = nil
        monitor.search = ""
        checkParityMenus()
        checkFloatOnTop(app, controller)
        await checkFromNow(app, controller)
        await checkChartPages(app, controller)
        await checkRowBadges(app, controller.content.list)
        await checkParityFilters(app, controller)
        await checkRuleCommands(app, controller)
        await checkLogLines(app, controller)
        checkMapZoom(app)
        await checkInspectorFacts(app)
        monitor.order = order
        monitor.selection = nil
        monitor.sidebar = sidebar
    }

    // MARK: Menus

    private static func checkParityMenus() {
        let menus = NSApp.mainMenu?.items.compactMap(\.submenu) ?? []
        func menu(_ title: String) -> NSMenu? { menus.first { $0.title == title } }
        func item(_ menu: NSMenu?, _ action: Selector) -> NSMenuItem? { menu?.items.first { $0.action == action && !$0.isHidden } }
        typealias W = MainWindowController
        let view = menu("View"), connection = menu("Connection"), window = menu("Window")
        let fromNow = item(view, #selector(W.toggleFromNow(_:)))
        check("View ▸ From Now is ⌘K", fromNow?.title == "From Now" && fromNow?.keyEquivalent == "k" && fromNow?.keyEquivalentModifierMask == .command)
        let zoomIn = item(view, #selector(W.zoomIn(_:))), zoomOut = item(view, #selector(W.zoomOut(_:)))
        let twin = view?.items.first { $0.isHidden && $0.action == #selector(W.zoomIn(_:)) }
        check("View ▸ Zoom In is ⌘+ (⌘= too, unshifted) and Zoom Out is ⌘−",
              zoomIn?.keyEquivalent == "+" && zoomOut?.keyEquivalent == "-" && twin?.keyEquivalent == "=" && twin?.allowsKeyEquivalentWhenHidden == true)
        check("Window ▸ Float on Top is there", item(window, #selector(W.toggleFloatOnTop(_:)))?.title == "Float on Top")
        let items = connection?.items ?? []
        if let index = items.firstIndex(where: { $0.action == #selector(W.showRecentlyUsedRulesForSelection(_:)) }), index > 0 {
            let recent = items[index], show = items[index - 1]
            check("Connection ▸ Show Recently Used Rules is Show Rules’ ⌥ twin, ⌥⌘R",
                  recent.isAlternate && show.action == #selector(W.showRulesForSelection(_:)) && recent.keyEquivalent == show.keyEquivalent
                    && recent.keyEquivalentModifierMask == [.command, .option] && show.keyEquivalentModifierMask == .command)
        } else {
            check("Connection ▸ Show Recently Used Rules is in the menu bar", false)
        }
        check("Connection ▸ Delete Rule…, Reset… and Show in Blocklist are in the menu bar",
              [#selector(W.deleteRuleForSelection(_:)), #selector(W.resetSelection(_:)), #selector(W.showSelectionInBlocklist(_:))]
                .allSatisfy { item(connection, $0) != nil })
        let sortBy = view?.items.first { $0.submenu?.items.contains { $0.action == #selector(W.sortConnections(_:)) } == true }?.submenu
        check("View ▸ Sort By ▸ Denied is there", sortBy?.items.contains { ($0.representedObject as? String) == TrafficOrder.denials.rawValue } == true)
    }

    private static func checkFloatOnTop(_ app: AppModel, _ controller: MainWindowController) {
        guard let window = controller.window else { return }
        let was = app.settings.floatsOnTop
        if was { controller.toggleFloatOnTop(nil) }
        controller.toggleFloatOnTop(nil)
        check("Window ▸ Float on Top keeps the window above other apps’ windows", window.level == .floating && app.settings.floatsOnTop)
        controller.toggleFloatOnTop(nil)
        check("…and chosen again, it's an ordinary window", window.level == .normal && !app.settings.floatsOnTop)
        if was { controller.toggleFloatOnTop(nil) }
        let name = "GuardDog Float on Top \(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: name) {
            AppSettings(defaults: defaults).floatsOnTop = true
            check("…and it's remembered for next time", AppSettings(defaults: defaults).floatsOnTop)
            defaults.removePersistentDomain(forName: name)
        }
    }

    // MARK: From Now and the chart

    private static func checkFromNow(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        monitor.page = .fiveMinutes
        _ = await waitFor { !monitor.showsHistory && monitor.connectionCount > 0 }
        let before = monitor.connectionCount
        controller.toggleFromNow(nil)
        guard let mark = monitor.fromNow else {
            check("View ▸ From Now starts listing from this moment", false)
            return
        }
        check("View ▸ From Now leaves out every connection before it", monitor.connectionCount < before, "\(monitor.connectionCount) of \(before)")
        check("…then lists what happens after it, and only that",
              await waitFor(10) { !monitor.hosts.isEmpty && monitor.hosts.allSatisfy { $0.lastActivity >= mark } },
              "\(monitor.hosts.count) hosts, oldest activity \(monitor.hosts.map(\.lastActivity).min().map { $0.timeIntervalSince(mark) } ?? 0) s from the mark")
        let during = monitor.connectionCount
        controller.toggleFromNow(nil)
        check("choosing From Now again (Show All) lists everything again", monitor.fromNow == nil && monitor.connectionCount > during,
              "\(monitor.connectionCount), \(during) during From Now")
        monitor.startFromNow()
        monitor.page = .day
        check("paging into the history ends From Now", await waitFor { monitor.fromNow == nil && monitor.showsHistory })
        monitor.page = .fiveMinutes
        _ = await waitFor { !monitor.showsHistory }
    }

    private static func checkChartPages(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        monitor.page = .tenMinutes
        check("the 10-minute chart has a bar every 10 seconds", await waitFor(6) { monitor.chart.count == 60 && monitor.chartStep == 10 },
              "\(monitor.chart.count) bars of \(Int(monitor.chartStep)) s")
        monitor.pageBack()
        check("ten minutes before that, past the seconds the filter keeps, the chart has a bar a minute",
              await waitFor(6) { monitor.chartStep == 60 && monitor.chart.count == 10 }, "\(monitor.chart.count) bars of \(Int(monitor.chartStep)) s")
        controller.zoomOut(nil)
        check("View ▸ Zoom Out from there shows the hour up to now", monitor.page == .hour && monitor.pageEnd == nil)
        controller.zoomIn(nil)
        check("View ▸ Zoom In shows ten minutes again", monitor.page == .tenMinutes && !monitor.showsHistory)
        monitor.page = .day
        monitor.pageBack()
        monitor.pageBack()
        let day = monitor.timeRange
        controller.zoomIn(nil)
        let hour = monitor.timeRange
        let middle = { (range: DateInterval) in range.start.addingTimeInterval(range.duration / 2) }
        check("zooming in on a past page shows the next shorter page, around the middle of the one shown",
              monitor.page == .hour && abs(middle(hour).timeIntervalSince(middle(day))) < 1, "\(monitor.page.rawValue), \(hour)")
        controller.zoomOut(nil)
        check("…and zooming out, the next longer one", monitor.page == .day && abs(middle(monitor.timeRange).timeIntervalSince(middle(day))) < 1)
        monitor.jumpToFirstPage()
        check("⌘-clicking Back goes to the first page the history keeps", !monitor.canGoBack && monitor.pageEnd != nil)
        monitor.jumpToNow()
        monitor.page = .fiveMinutes
        check("…and Now to the live chart again", await waitFor { !monitor.showsHistory && monitor.pageEnd == nil })
    }

    // MARK: The list

    private static func checkRowBadges(_ app: AppModel, _ list: ConnectionListController) async {
        let monitor = app.monitor
        guard let tunnel = monitor.allApps.first(where: { $0.identity == SampleTraffic.vpnTunnel }) else {
            check("the sample has a VPN's tunnel, an app extension", false)
            return
        }
        check("GuardDog reads the tunnel's Info.plist from macOS and finds a network extension", monitor.extensions.isNetworkExtension(tunnel.identity))
        check("an app extension's row says so", await waitFor { list.badges(for: .app(tunnel.id)) == ["App Extension"] },
              list.badges(for: .app(tunnel.id)).joined(separator: ", "))
        if let safari = monitor.allApps.first(where: { $0.identity == SampleTraffic.safari }) {
            check("an ordinary app's row has no badge", list.badges(for: .app(safari.id)).isEmpty)
        }
        guard let listed = monitor.hosts.first(where: { !$0.verdicts.entries.isEmpty }) else {
            check("the sample has a host a blocklist denied", false)
            return
        }
        list.expand(appID: listed.app)
        let scope = MonitorSelection.host(app: listed.app, host: listed.id)
        check("a host a blocklist denied says so", await waitFor { list.badges(for: scope).contains("Denied by a blocklist") },
              "\(listed.name): " + list.badges(for: scope).joined(separator: ", "))
    }

    private static func checkParityFilters(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        monitor.order = .denials
        check("Sort By ▸ Denied puts the apps with the most denied first", await waitFor {
            let denied = monitor.nodes.map(\.verdicts.denied)
            return (denied.first ?? 0) > 0 && zip(denied, denied.dropFirst()).allSatisfy { $0 >= $1 }
        }, monitor.nodes.prefix(5).map { "\($0.id) \($0.verdicts.denied)" }.joined(separator: ", "))
        monitor.order = .name

        let all = monitor.apps.count
        check("network extensions' connections are listed at first", monitor.showsNetworkExtensions && monitor.apps.contains { $0.identity == SampleTraffic.vpnTunnel })
        monitor.showsNetworkExtensions = false
        check("the filter bar's switch leaves out network extensions' connections, and only theirs",
              await waitFor { monitor.apps.count == all - 1 && !monitor.apps.contains { $0.identity == SampleTraffic.vpnTunnel } },
              "\(monitor.apps.count) of \(all) apps")
        check("…and the list says it's narrowed", monitor.isFiltered)
        monitor.showsNetworkExtensions = true
        _ = await waitFor { monitor.apps.count == all }

        // Sound or Notification is worked out from the rules that apply now and what was decided (a connection still
        // waiting for an answer hasn't played anything): a sound for Safari's connections, for this check alone (the
        // filter never hears of it).
        let rules = monitor.currentRules
        let safari = SampleTraffic.safari.key
        let sound = Rule(process: .program(ProgramMatch(identity: SampleTraffic.safari)), direction: .both, action: .playSound, origin: .user)
        monitor.currentRules = { CompiledRules(app.state.rules.filter(\.isEnabled) + [sound]) }
        let decided = monitor.hosts.filter { $0.app == safari && $0.verdicts.allowed + $0.verdicts.denied > 0 }.count
        monitor.verdict = .told
        check("Sound or Notification lists only what a rule played a sound or showed a notification for",
              await waitFor { !monitor.hosts.isEmpty && monitor.hosts.allSatisfy { $0.app == safari } && monitor.hosts.count >= decided },
              "\(monitor.hosts.count) hosts of \(Set(monitor.hosts.map(\.app)).count) apps; \(decided) of Safari's decided")
        monitor.currentRules = rules
        monitor.verdict = .all
        _ = await waitFor { monitor.apps.count == all }
    }

    // MARK: Rules from the list

    private static func checkRuleCommands(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let actions = app.actions
        typealias W = MainWindowController

        // Delete Rule: the rule that denied curl's connections to example.com; never GuardDog's own.
        let curlRule = UUID(uuidString: "5A3B1E00-0003-4000-8000-000000000003")!
        if let denied = monitor.hosts.first(where: { $0.verdicts.ruleIDs.contains(curlRule) }) {
            check("Delete Rule offers the rule that decided a row's connections", actions.decidingRules(denied.verdicts).contains { $0.id == curlRule })
            monitor.selection = .host(app: denied.app, host: denied.id)
            check("Connection ▸ Delete Rule… is there for the row", await waitFor { controller.canPerform(#selector(W.deleteRuleForSelection(_:))) })
            monitor.selection = nil
            check("…and not with nothing chosen", !controller.canPerform(#selector(W.deleteRuleForSelection(_:))))
        } else {
            check("curl's connections to example.com are denied by their rule", false)
        }
        if let tunnel = monitor.hosts.first(where: { $0.app == SampleTraffic.vpnTunnel.key }) {
            let factory = tunnel.verdicts.ruleIDs.compactMap { app.state.rule($0) }.filter { $0.origin == .factory }
            check("GuardDog's own rules are never offered to delete", !factory.isEmpty && actions.decidingRules(tunnel.verdicts).isEmpty,
                  "\(factory.count) of GuardDog's own decided")
        }

        // Reset: a rule about nothing but a host goes, the app's wider rule stays.
        let safariRule = UUID(uuidString: "5A3B1E00-0001-4000-8000-000000000001")!
        guard let safari = monitor.allApps.first(where: { $0.identity == SampleTraffic.safari }),
              let host = monitor.hosts.first(where: { $0.app == safari.id && $0.direction == .outgoing && IPAddress($0.name) == nil && $0.verdicts.entries.isEmpty }),
              let narrow = actions.rule(for: .host(app: host.app, host: host.id), action: .allow, duration: nil) else {
            check("Safari reaches a host by name, for Reset", false)
            return
        }
        let scope = MonitorSelection.host(app: host.app, host: host.id)
        try? await app.state.add([narrow])
        _ = await waitFor { app.state.rule(narrow.id) != nil }
        let resets = actions.resetRules(for: scope)
        check("Reset finds the rule about nothing but the row's connections", resets.contains { $0.id == narrow.id }, resets.map(\.sentence).joined(separator: " | "))
        check("…and leaves the app's wider rule alone", !resets.contains { $0.id == safariRule })
        check("Reset on the app's row covers its rule about all of its connections", actions.resetRules(for: .app(safari.id)).contains { $0.id == safariRule })
        monitor.selection = scope
        check("Connection ▸ Reset… is there for the row", await waitFor { controller.canPerform(#selector(W.resetSelection(_:))) })
        monitor.selection = nil
        try? await app.state.delete(resets.map(\.id))
        check("Reset's rules deleted, GuardDog asks about the connections again", await waitFor { app.state.rule(narrow.id) == nil })

        // Show Recently Used Rules: the rules list, with the rules that decided chosen.
        if let node = monitor.node(for: .app(safari.id)) {
            let ids = Set(node.verdicts.ruleIDs)
            actions.showRecentlyUsedRules(node.verdicts, app: safari.identity)
            check("Show Recently Used Rules shows the rules that decided, chosen in the rules list",
                  monitor.sidebar == .rules(.all) && !ids.isEmpty && monitor.ruleSelection == ids, "\(monitor.sidebar), \(monitor.ruleSelection.count) chosen")
            monitor.ruleSelection = []
            monitor.ruleFocus = nil
            monitor.sidebar = .allConnections
        }

        // Show in Blocklist: the list that has the entry, searched for it.
        actions.showInBlocklist("ads.example.net")
        let shown = await waitFor { if case .blocklist = monitor.sidebar { true } else { false } }
        check("Show in Blocklist opens the list that has the entry, searched for it", shown && monitor.search == "ads.example.net",
              "\(monitor.sidebar), “\(monitor.search)”")
        monitor.search = ""
        monitor.sidebar = .allConnections
    }

    // MARK: The log

    private static func checkLogLines(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let drawer = app.settings.drawer
        if drawer != .log { controller.toggleLog(nil) }
        check("the log lists connections to choose from", await waitFor(6) { monitor.logVisible && !monitor.log.isEmpty })
        guard let entry = monitor.log.first(where: { !$0.app.isUnknown && IPAddress($0.key.name) == nil }) else {
            check("the log has a line about a host with a name", false)
            app.settings.drawer = drawer
            return
        }
        monitor.logChoice = entry
        let rule = app.actions.rule(for: entry, action: .deny, duration: 300)
        check("a log line's Deny makes a rule for its app, its host and its way", rule?.process == .program(ProgramMatch(identity: entry.app))
              && rule?.direction == DirectionMatch(entry.key.direction) && rule?.remote == .hosts([entry.key.name]) && rule?.action == .deny,
              rule?.sentence ?? "none")
        check("a log line copies as `guarddog log` prints it", CommandLineTool.logLine(entry).contains(entry.key.name))
        monitor.selection = .app(entry.app.key)
        check("choosing a row in the list shows the row in the inspector again", monitor.logChoice == nil)
        monitor.selection = nil
        monitor.logChoice = entry
        controller.toggleLog(nil)
        check("closing the log forgets the line chosen", await waitFor { !monitor.logVisible && monitor.logChoice == nil })
        app.settings.drawer = drawer
    }

    // MARK: The map

    private static func checkMapZoom(_ app: AppModel) {
        let camera = MapCamera()
        let size = CGSize(width: 800, height: 300)
        camera.resize(size)
        let whole = camera.frame(in: size)
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.width - b.width) < 0.001 && abs(a.height - b.height) < 0.001
        }
        check("the map starts with the whole world, fitted", near(whole, WorldMapView.fitted(size)) && !camera.isZoomed)
        // Over Germany, if the map is in this copy; else a point in the middle.
        let germany = app.monitor.geo.map?.country("DE").map { WorldMapView.point($0.unitLabel, in: whole) }
        let point = germany ?? CGPoint(x: 470, y: 110)
        func unit(_ frame: CGRect) -> CGPoint { CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height) }
        let before = unit(whole)
        camera.zoom(by: 3, at: point)
        let after = unit(camera.frame(in: size))
        check("pinching or ⌘-scrolling keeps the place under the pointer under it", camera.isZoomed && abs(after.x - before.x) < 1e-6 && abs(after.y - before.y) < 1e-6,
              "\(before) → \(after)")
        if let map = app.monitor.geo.map, germany != nil {
            check("…so clicking there, zoomed in, still finds the country", map.country(atUnitX: after.x, y: after.y)?.code == "DE")
        }
        camera.pan(by: CGSize(width: 10_000, height: 10_000))
        let panned = camera.frame(in: size)
        check("the zoomed map can't be moved out of the view", panned.minX <= 0.001 && panned.minY <= 0.001
              && panned.maxX >= size.width - 0.001 && panned.maxY >= size.height - 0.001, "\(panned)")
        camera.zoom(by: 100)
        check("zooming in stops at 12×", camera.zoom == MapCamera.range.upperBound)
        camera.zoom(by: 0.000_1)
        check("zooming out stops at the whole world", !camera.isZoomed && near(camera.frame(in: size), whole))
        camera.zoom(by: 2)
        camera.reset()
        check("Show the Whole World does", !camera.isZoomed && near(camera.frame(in: size), whole))
    }

    // MARK: The inspector

    private static func checkInspectorFacts(_ app: AppModel) async {
        let monitor = app.monitor
        check("an Apple program's Code ID is APPLE/ and its identifier", SampleTraffic.safari.codeID == "APPLE/" + (SampleTraffic.safari.signingID ?? ""),
              SampleTraffic.safari.codeID)
        check("…and an unsigned program's is its path", SampleTraffic.syncTool.codeID == SampleTraffic.syncTool.path, SampleTraffic.syncTool.codeID)
        let countries = Set(monitor.hosts.compactMap(\.geo?.country))
        check("every country the sample reaches is on a continent", !countries.isEmpty && countries.allSatisfy { Continent.of($0) != nil },
              countries.filter { Continent.of($0) == nil }.sorted().joined(separator: ", "))

        // The developer's note: read off the main thread the first time, then kept.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GuardDog Policy \(UUID().uuidString)", isDirectory: true)
        let bundle = folder.appendingPathComponent("Puggle Notes.app", isDirectory: true)
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let policyFile: [String: Any] = [
            "ApplicationDescription": "Notes that follow you from Mac to Mac.", "DeveloperName": "Puggle Software",
            "Connections": [["Host": "sync.example.com", "NetworkProtocol": "TCP", "Port": "443", "Purpose": "Keeps your notes the same everywhere.",
                             "DenyConsequences": "Notes stop syncing."]],
        ]
        let data = try? PropertyListSerialization.data(fromPropertyList: policyFile, format: .xml, options: 0)
        try? data?.write(to: resources.appendingPathComponent("InternetAccessPolicy.plist"))
        let identity = ProcessIdentity(signingID: "com.example.puggle-notes", teamID: "PNQZ3UU9R9", signer: .developerID,
                                       path: bundle.appendingPathComponent("Contents/MacOS/Puggle Notes").path, cdhash: "9e0a11")
        let policies = AccessPolicies()
        check("an app's developer's note isn't read on the main thread", policies.policy(for: identity) == nil)
        let read = await waitFor { policies.policy(for: identity) != nil }
        let policy = policies.policy(for: identity)
        check("…it comes in a moment later, with what the developer says",
              read && policy?.developerName == "Puggle Software" && policy?.applicationDescription == "Notes that follow you from Mac to Mac.")
        let facts = FlowFacts(id: UUID(), started: Date(), direction: .outgoing, transport: .tcp, remote: NetworkEndpoint(address: "203.0.113.20", port: 443),
                              local: nil, remoteHostname: "sync.example.com", app: identity, via: nil, pid: 400)
        let entry = policy?.connection(for: facts)
        check("…and what it says about a connection, and denying it", entry?.purpose == "Keeps your notes the same everywhere." && entry?.denyConsequences == "Notes stop syncing.")
        try? FileManager.default.removeItem(at: folder)
        check("…kept by the app's path, not read again", policies.policy(for: identity)?.developerName == "Puggle Software")
    }
}
#endif

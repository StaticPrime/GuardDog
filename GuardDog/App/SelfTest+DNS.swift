#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of GuardDog's DNS proxy: the DNS page, Settings ▸ DNS, the server catalog, and keeping
/// macOS's DNS proxy setting in step, against the sample filter's made-up lookups.
extension SelfTest {
    static func checkDNS(_ delegate: AppDelegate, _ app: AppModel, _ controller: MainWindowController) async {
        await checkDNSPage(app, controller)
        await checkDNSLog(app)
        await checkDNSCatalog(app)
        await checkDNSSettings(app)
        await checkDNSProxySetting(app)
        delegate.application(NSApp, open: [URL(string: "guarddog://dns")!])
        check("guarddog://dns opens the DNS page", app.monitor.sidebar == .dns)
        app.monitor.sidebar = .allConnections
    }

    private static func checkDNSPage(_ app: AppModel, _ controller: MainWindowController) async {
        let outline = controller.sidebar.outlineView
        let chosen = { outline.item(atRow: outline.selectedRow) as? SidebarController.Node }
        controller.showDNS(nil)
        check("View ▸ DNS shows the DNS page, chosen in the sidebar",
              await waitFor { controller.content.rulesHost != nil && chosen()?.kind == .dns }, "\(String(describing: chosen()?.kind))")
        let parent = chosen().flatMap { outline.parent(forItem: $0) as? SidebarController.Node }
        check("DNS is listed under Monitor", parent?.kind == .group("Monitor"))
        check("the DNS page doesn't list rules", !SidebarItem.dns.listsRules && SidebarItem.dns.isRules)
        let item = NSApp.mainMenu?.items.first { $0.submenu?.title == "View" }?.submenu?.items.first { $0.action == #selector(MainWindowController.showDNS(_:)) }
        check("View ▸ DNS is ⌘7", item?.keyEquivalent == "7" && item?.keyEquivalentModifierMask == .command)
        check("View ▸ DNS is checked while the DNS page shows", await waitFor {
            guard let item else { return false }
            _ = controller.validateMenuItem(item)
            return item.state == .on
        })
    }

    private static func checkDNSLog(_ app: AppModel) async {
        let dns = app.dns
        dns.watch()
        defer { dns.unwatch() }
        check("the DNS proxy reports itself active, with the two sample servers",
              await waitFor { dns.report.state == .active && dns.report.servers.count == 2 }, "\(dns.report.state) \(dns.report.servers.count)")
        let listed = await waitFor { dns.entries.count > 20 }
        check("lookups are listed, newest first", listed && zip(dns.entries, dns.entries.dropFirst()).allSatisfy { $0.date >= $1.date })
        check("each lookup names the app that asked", dns.entries.allSatisfy { $0.app != nil })
        let blocked = dns.entries.filter(\.outcome.isBlocked)
        check("a name on a blocklist is answered “no such domain”, even for an app with a rule allowing it everywhere",
              !blocked.isEmpty && blocked.allSatisfy { $0.name == "ads.example.net" && $0.app?.signingID == "com.apple.Safari" })
        check("an exception goes to the network’s servers, unencrypted",
              dns.entries.filter { $0.name == "fritz.box" }.allSatisfy { !$0.encrypted && $0.answeredBy == DNSRouteReason.exception.title })
        dns.query.show = .blocked
        check("Show Blocked lists only blocked lookups", await waitFor { !dns.entries.isEmpty && dns.entries.allSatisfy(\.outcome.isBlocked) })
        dns.query.show = .unencrypted
        check("Show Unencrypted lists only lookups sent unencrypted", await waitFor { !dns.entries.isEmpty && dns.entries.allSatisfy { !$0.encrypted } })
        dns.query = DNSLogQuery(search: "printer")
        check("searching narrows the lookups", await waitFor { !dns.entries.isEmpty && dns.entries.allSatisfy { $0.name.contains("printer") } })
        dns.query = DNSLogQuery()
        _ = await waitFor { dns.entries.count > 20 }
        dns.selection = dns.entries.first?.id
        check("a lookup can be chosen for the inspector", dns.selected != nil)
        dns.selection = nil
    }

    private static func checkDNSCatalog(_ app: AppModel) async {
        let catalog = app.dns.catalog
        check("the DNS catalog ships inside GuardDog", catalog.count >= 10, "\(catalog.count)")
        let search = ["Goo", "gle"].joined()
        check("no catalog server is the search company’s",
              !catalog.contains { "\($0.id) \($0.name) \($0.operator) \($0.description) \($0.doh?.absoluteString ?? "")".localizedCaseInsensitiveContains(search) })
        check("every catalog server says whose laws it’s under", catalog.allSatisfy { $0.jurisdiction.code.count == 2 && !$0.jurisdiction.name.isEmpty })
        let servers = catalog.flatMap { entry in entry.transports.compactMap(entry.server) }
        check("every way to reach a catalog server is usable", !servers.isEmpty && servers.allSatisfy { $0.problem == nil },
              servers.filter { $0.problem != nil }.map(\.title).joined(separator: ", "))
        check("every catalog server can be reached encrypted", catalog.allSatisfy { $0.transports.contains(where: \.isEncrypted) })
        if let quad9 = catalog.first(where: { $0.id == "quad9" })?.server(.https) {
            let result = await app.dns.test(quad9)
            check("Test asks a server and says what it answered", result.succeeded && !result.addresses.isEmpty && result.milliseconds != nil)
        } else {
            check("the catalog has Quad9 over HTTPS", false)
        }
        let unknown = DNSServer(name: "Mine", transport: .tls, host: "dns.invalid")
        let failed = await app.dns.test(unknown)
        check("Test says when a server can’t be reached", !failed.succeeded && !failed.message.isEmpty)
    }

    private static func checkDNSSettings(_ app: AppModel) async {
        let state = app.state
        let before = state.settings.dns
        SettingsWindowController.show(app, pane: .dns)
        let window = NSApp.windows.first { $0.identifier?.rawValue == "GuardDogSettings" }
        check("Settings ▸ DNS opens", window?.isVisible == true && window?.title == "DNS", window?.title ?? "")
        window?.close()

        app.addDNSException("corp.example")
        check("an exception can be added", await waitFor { state.settings.dns.exceptions.contains("corp.example") })
        app.changeDNS { $0.exceptions.removeAll { $0 == "corp.example" } }
        check("and removed", await waitFor { !state.settings.dns.exceptions.contains("corp.example") })
        check("a domain is tidied before it's added", DNSSettingsPane.domain("  Corp.Example. ") == "corp.example")

        app.changeDNS { $0.servers.removeLast() }
        let removed = await waitFor { state.settings.dns.servers.count == 1 }
        let followed = await waitForReport(app) { $0.servers.count == 1 }
        check("a server can be removed, and the proxy's health follows", removed && followed)
        app.changeDNS { $0.blocksListedNames = false }
        check("blocking listed names can be turned off", await waitFor { !state.settings.dns.blocksListedNames })
        app.changeDNS { $0 = before }
        check("the DNS settings go back as they were", await waitFor { state.settings.dns == before })
    }

    private static func checkDNSProxySetting(_ app: AppModel) async {
        let state = app.state
        check("macOS's DNS proxy setting is on, as GuardDog's is", app.dnsProxy.standing == .on, "\(app.dnsProxy.standing)")
        app.setDNS(false)
        check("turning DNS off turns the proxy off with macOS too",
              await waitFor { !state.settings.dns.isOn && app.dnsProxy.standing == .off }, "\(app.dnsProxy.standing)")
        check("the proxy reports itself off", await waitForReport(app) { $0.state == .off })
        app.setDNS(true)
        check("and back on", await waitFor { state.settings.dns.isOn && app.dnsProxy.standing == .on })
        check("the proxy runs again", await waitForReport(app) { $0.isRunning })

        // On its own, with a setting macOS has: one turned off elsewhere is said so, not quietly turned back on.
        let macOS = SampleDNSProxy()
        let setup = DNSProxySetup(configuration: macOS)
        macOS.enabled = false
        await setup.check(wanted: true)
        check("a DNS proxy turned off in System Settings (or replaced by another app’s) is said so",
              setup.standing == .turnedOffElsewhere && setup.standing.problem != nil && macOS.enabled == false)
        macOS.enabled = true
        await setup.check(wanted: false)
        check("one GuardDog’s settings have off is turned off with macOS", setup.standing == .off && macOS.enabled == false)
        macOS.enabled = nil
        await setup.check(wanted: false)
        check("one never set up is simply off", setup.standing == .off && macOS.enabled == nil)
        check("without macOS 15, DNS says it needs it", DNSProxySetup(configuration: nil).standing.problem?.contains("macOS 15") == true)
    }

    private static func waitForReport(_ app: AppModel, _ condition: (DNSStatusReport) -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            await app.dns.refresh()
            if condition(app.dns.report) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
#endif

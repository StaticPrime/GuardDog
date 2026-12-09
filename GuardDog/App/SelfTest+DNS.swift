#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// The self-test's checks of GuardDog's DNS proxy: the DNS page and its figures, Settings ▸ DNS, the server catalog,
/// testing servers, and keeping macOS's DNS proxy setting in step, against the sample filter's made-up lookups.
extension SelfTest {
    static func checkDNS(_ delegate: AppDelegate, _ app: AppModel, _ controller: MainWindowController) async {
        await checkDNSPage(app, controller)
        await checkDNSFigures(app)
        await checkDNSLog(app)
        await checkDNSCatalog(app)
        await checkDNSTests(app)
        await checkDNSSettings(app)
        await checkDNSExceptions(app)
        await checkDNSServerOptions(app)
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
        check("an exception with a server of its own sends its lookups there, unencrypted",
              dns.entries.filter { $0.name == "wiki.intranet.example.com" }.allSatisfy {
                  !$0.encrypted && $0.server == SampleTraffic.intranetDNS && $0.answeredBy == DNSRouteReason.exceptionServer.title
              })
        check("each lookup says how it went, and how long its answer took",
              dns.entries.allSatisfy { !$0.message.isEmpty && $0.milliseconds != nil })
        let refused = dns.entries.first { $0.name == "status.example.org" }
        check("a server's error answer is logged as one, with what it means",
              refused?.status == .serverError && refused?.message.isEmpty == false && refused?.status.isError == true,
              "\(String(describing: refused?.status)) \(refused?.message ?? "")")
        check("a name that doesn't exist isn't an error", dns.entries.filter { $0.name == "old-mirror.example" }.allSatisfy { $0.status == .noSuchName && !$0.status.isError })
        dns.query.show = .errors
        check("Show Errors lists only lookups that failed or that a server refused",
              await waitFor { !dns.entries.isEmpty && dns.entries.allSatisfy(\.status.isError) && dns.entries.contains { $0.name == "status.example.org" } })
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

        // Pause holds the list while the figures go on; Clear empties it, and only later lookups are listed.
        let listedBefore = dns.entries
        dns.isPaused = true
        await dns.refresh(live: true)
        check("Pause holds the list still", dns.isPaused && dns.entries == listedBefore)
        dns.isPaused = false
        check("Resume lists the lookups again", await waitFor { !dns.entries.isEmpty })
        let counted = dns.report.lookups
        dns.clear()
        check("Clear empties the list", dns.entries.isEmpty && dns.clearedAt != nil)
        await dns.refresh()
        check("lookups from before Clear stay off the list, though the filter still counts them",
              dns.entries.isEmpty && dns.report.lookups >= counted && counted > 0, "\(dns.entries.count) \(dns.report.lookups)")
    }

    private static func checkDNSFigures(_ app: AppModel) async {
        let dns = app.dns
        dns.watch()
        defer { dns.unwatch() }
        let ready = await waitFor { dns.report.servers.count == 2 && dns.report.lookups > 20 }
        guard ready else {
            check("the DNS figures are read", false, "\(dns.report.servers.count) \(dns.report.lookups)")
            return
        }
        let report = dns.report
        check("the figures say how many lookups were answered", report.successRate.map { (0.9...1).contains($0) } == true,
              "\(String(describing: report.successRate))")
        check("and what share the second server answered", report.secondaryShare.map { $0 > 0 && $0 < 0.5 } == true,
              "\(String(describing: report.secondaryShare))")
        check("and how long answers took on average", (report.answeredMilliseconds ?? 0) > 1, "\(String(describing: report.answeredMilliseconds))")
        check("and when the last lookup was", report.lastLookupAt != nil)
        let first = report.servers[0], second = report.servers[1]
        check("each server's own figures: lookups, success rate, response time and last lookup",
              report.servers.allSatisfy { $0.health.lookups > 0 && $0.health.successRate != nil && $0.health.averageMilliseconds != nil && $0.health.lastLookupAt != nil })
        check("how often a lookup went on a connection already open",
              report.servers.allSatisfy { ($0.health.reuseRate ?? 0) > 0 && $0.health.newConnections > 0 },
              report.servers.map { "\($0.health.reusedConnections)/\($0.health.newConnections)" }.joined(separator: " "))
        check("a server's last failure, with when and why", report.servers.contains { $0.health.lastFailure != nil && $0.health.lastFailureAt != nil })
        check("the connection to each: its ends, when it was made, and its TLS version",
              report.servers.allSatisfy { $0.health.connection?.local != nil && $0.health.connection?.remote != nil && $0.health.connection?.tlsVersion == "TLS 1.3" })
        check("and, for DNS over HTTPS, the HTTP version", first.server.transport == .https && first.health.connection?.httpVersion == "HTTP/2"
              && second.health.connection?.httpVersion == nil)
        let plain = report.plainServers
        check("the network's server and an exception's own are listed as asked unencrypted",
              plain.contains { $0.role == .network && $0.address == SampleTraffic.networkDNS }
                  && plain.contains { $0.role == .exception && $0.address == SampleTraffic.intranetDNS },
              plain.map(\.id).joined(separator: ", "))
        check("with their figures and connections too",
              plain.allSatisfy { $0.health.lookups > 0 && $0.health.connection?.remote?.hasSuffix(":53") == true && $0.health.connection?.tlsVersion == nil })
        if let connection = first.health.connection {
            let text = DNSServerCard.describe(connection, long: true)
            check("a connection is described in words", text.contains("→") && text.contains("HTTP/2") && text.contains("TLS 1.3"), text)
        }
        let figures = NSHostingView(rootView: DNSMetricsView(report: report, catalog: dns.catalogEntry).frame(width: 760))
        check("the DNS page's figures show", figures.fittingSize.height > 200, "\(figures.fittingSize)")
        let popover = NSHostingView(rootView: DNSMetricsView(report: report, catalog: dns.catalogEntry, compact: true).frame(width: 400))
        check("and the status light's popover's, a card to a row", popover.fittingSize.height > figures.fittingSize.height, "\(popover.fittingSize)")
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
        let digitalcourage = catalog.first { $0.id == "digitalcourage" }, appliedPrivacy = catalog.first { $0.id == "applied-privacy" }
        check("the catalog has Digitalcourage (Germany) over TLS and Applied Privacy (Austria) over HTTPS and TLS",
              digitalcourage?.jurisdiction.code == "DE" && digitalcourage?.transports == [.tls]
                  && appliedPrivacy?.jurisdiction.code == "AT" && appliedPrivacy?.transports == [.https, .tls])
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
        app.changeDNS { $0.exceptions.removeAll { $0.normalizedDomain == "corp.example" } }
        check("and removed", await waitFor { !state.settings.dns.exceptions.contains("corp.example") })
        check("a domain is tidied before it's added", DNSSettingsPane.domain("  Corp.Example. ") == "corp.example")

        app.changeDNS { $0.servers.removeLast() }
        let removed = await waitFor { state.settings.dns.servers.count == 1 }
        let followed = await waitForReport(app) { $0.servers.count == 1 }
        check("a server can be removed, and the proxy's health follows", removed && followed)
        app.changeDNS { $0.blocksListedNames = false }
        check("blocking listed names can be turned off", await waitFor { !state.settings.dns.blocksListedNames })

        // Encryption off in one profile.
        let profile = state.library.profiles.first?.id ?? SampleTraffic.publicWiFiID
        app.changeDNS { $0.unencryptedProfiles = [profile] }
        check("lookups can go unencrypted in one profile, and encrypted in the others",
              await waitFor { !state.settings.dns.encrypts(in: profile) && state.settings.dns.encrypts(in: nil) && state.settings.dns.encrypts(in: UUID()) })
        app.changeDNS { $0 = before }
        check("the DNS settings go back as they were", await waitFor { state.settings.dns == before })
    }

    private static func checkDNSTests(_ app: AppModel) async {
        guard let quad9 = app.dns.catalog.first(where: { $0.id == "quad9" })?.server(.https) else { return }
        let madeUp = await app.dns.test(quad9, name: .random)
        check("Test with a made-up name: the server says it doesn't exist, as it should",
              madeUp.succeeded && madeUp.noSuchName && madeUp.name.hasSuffix(".\(DNSTestName.randomDomain)") && madeUp.name != DNSTestName.wellKnown,
              madeUp.message)
        check("and Settings ▸ DNS says that's as expected", DNSSettingsPane.describe(madeUp, madeUp: true).contains("as expected"))
        let again = await app.dns.test(quad9, name: .random)
        check("each made-up name is new, so no cache can answer it", again.name != madeUp.name)
        let typed = await app.dns.test(quad9, name: .typed(" WWW.Pugglesoft.com. "))
        check("Test with a typed name looks that name up", typed.succeeded && typed.name == "www.pugglesoft.com" && typed.addresses == ["198.51.100.40"],
              "\(typed.name) \(typed.addresses)")
        check("and says what it is", DNSSettingsPane.describe(typed, madeUp: false).contains("198.51.100.40"))
        let international = await app.dns.test(quad9, name: .typed("bücher.example"))
        check("a typed international name is looked up in its ASCII form", international.name == "xn--bcher-kva.example", international.name)
        let nonsense = await app.dns.test(quad9, name: .typed("not a name!"))
        check("a typed name that can't be looked up is said so", !nonsense.succeeded && !nonsense.message.isEmpty)
    }

    private static func checkDNSExceptions(_ app: AppModel) async {
        let state = app.state
        let before = state.settings.dns
        let profiles = state.library.profiles
        let profile = profiles.first
        var lab = DNSException(domain: "lab.example", server: "10.0.0.53", profileID: profile?.id)
        app.changeDNS { $0.exceptions.append(lab) }
        check("an exception can send its lookups to a server of its own, in one profile",
              await waitFor { state.settings.dns.exceptions.contains { $0 == lab } })
        check("Settings ▸ DNS says where it sends them, and when",
              DNSExceptionText.server(lab) == "10.0.0.53" && DNSExceptionText.profile(lab, profiles: profiles) == (profile?.name ?? "Every profile"),
              DNSExceptionText.summary(lab, profiles: profiles))
        lab.server = nil
        lab.profileID = nil
        app.changeDNS { dns in dns.exceptions = dns.exceptions.map { $0.id == lab.id ? lab : $0 } }
        check("an exception can be edited: to the network's servers, in every profile",
              await waitFor { state.settings.dns.exceptions.contains { $0.id == lab.id && $0.server == nil && $0.profileID == nil } })
        check("and is then described so", DNSExceptionText.server(lab) == "Network’s DNS" && DNSExceptionText.profile(lab, profiles: profiles) == "Every profile")
        app.changeDNS { $0.exceptions.removeAll { $0.id == lab.id } }
        check("an exception can be deleted", await waitFor { !state.settings.dns.exceptions.contains { $0.id == lab.id } })
        check("a server that isn't an IP address is turned down", DNSException(domain: "lab.example", server: "dns.lab.example").problem != nil)
        check("a profile that's gone is said so", DNSExceptionText.profileName(UUID(), profiles: profiles) == "A deleted profile")
        check("the exceptions go back as they were", await waitFor { state.settings.dns == before })
    }

    /// A server of one's own with key pins and a sign-in: the password stays with the filter.
    private static func checkDNSServerOptions(_ app: AppModel) async {
        let state = app.state
        let before = state.settings.dns
        let pin = "uApfxU+om+philGZaqh3nHpI7L8X09hsAUpE8gxmsZc="
        let mine = DNSServer(name: "Home", transport: .https, url: URL(string: "https://dns.home.example/dns-query"), pins: [pin],
                             username: "me", password: "correct horse")
        check("a server of one's own can carry key pins and a sign-in", mine.problem == nil && mine.basicAuthorization != nil)
        check("Settings ▸ DNS says so", DNSSettingsPane.advanced(mine) == "1 key pinned · signs in as me", DNSSettingsPane.advanced(mine) ?? "")
        app.changeDNS { $0.servers = [before.servers[0], mine] }
        let saved = await waitFor { state.settings.dns.servers.last.map { $0.pins == [pin] && $0.username == "me" && $0.passwordWithheld } == true }
        check("its pins and user name are saved, and its password kept by the filter alone",
              saved && state.settings.dns.servers.allSatisfy { $0.password == nil })
        app.changeDNS { $0.whenUnreachable = .fail }
        check("the password stays through other changes",
              await waitFor { state.settings.dns.whenUnreachable == .fail && state.settings.dns.servers.last?.passwordWithheld == true })
        app.changeDNS { dns in dns.servers[dns.servers.count - 1].username = "someone" }
        check("but not when the user name changes",
              await waitFor { state.settings.dns.servers.last.map { $0.username == "someone" && !$0.hasPassword } == true })
        let bad = DNSServer(name: "Bad", transport: .tls, host: "dns.home.example", pins: ["not a pin"])
        check("a pin that isn't one is turned down", bad.problem?.contains("pin") == true)
        app.changeDNS { $0 = before }
        check("the servers go back as they were", await waitFor { state.settings.dns == before })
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

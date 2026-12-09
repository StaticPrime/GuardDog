import AppKit
import GuardDogKit
import SwiftUI

/// The DNS page: how GuardDog's DNS proxy is doing (its state, the last five minutes' figures and each server's health)
/// and the lookups it answered, newest first.
struct DNSPage: View {
    let app: AppModel
    @State private var search = ""

    private var dns: DNSModel { app.dns }
    private var settings: DNSSettings { app.state.settings.dns }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: "DNS", symbol: SidebarSymbols.dns) {
                DNSStatusLabel(state: settings.isOn ? dns.report.state : .off)
                BarDivider()
                BarButton(title: "DNS Settings…", symbol: "gearshape", help: "Choose the DNS servers, exceptions and blocking") {
                    SettingsWindowController.show(app, pane: .dns)
                }
            }
            if let problem = app.dnsProxy.standing.problem, settings.isOn || app.dnsProxy.standing == .unsupported {
                NoticeLine(text: problem, tint: Theme.warning)
            }
            if !settings.isOn {
                EmptyStateView(symbol: SidebarSymbols.dns, title: "GuardDog’s DNS proxy is off",
                               message: "Turned on, it answers every app’s DNS lookups: encrypted, through the servers you choose, with names on a blocklist answered “no such domain”. It also tells GuardDog which app looked up which name.",
                               buttonTitle: "Open DNS Settings") { SettingsWindowController.show(app, pane: .dns) }
            } else {
                dashboard
                filterBar
                log
            }
        }
        .background(Theme.surface)
        .onAppear { dns.watch() }
        .onDisappear { dns.unwatch() }
    }

    // MARK: Figures

    private var dashboard: some View {
        let report = dns.report
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatTile(title: "Lookups, 5 min", value: report.recentLookups.formatted(), tint: Theme.textPrimary)
                StatTile(title: "Answered", value: DNSText.percent(report.recentSuccessRate),
                         tint: (report.recentSuccessRate ?? 1) < 0.9 ? Theme.warning : Theme.allowed)
                StatTile(title: "Average answer", value: DNSText.milliseconds(report.averageMilliseconds), tint: Theme.textPrimary)
                StatTile(title: "Blocked", value: report.blocked.formatted(), tint: report.blocked > 0 ? Theme.denied : Theme.textPrimary)
                StatTile(title: "Fell back", value: report.fellBack.formatted(), tint: report.fellBack > 0 ? Theme.warning : Theme.textPrimary)
            }
            if report.servers.isEmpty {
                Text(report.networkServers.isEmpty ? "No servers are chosen: lookups go to the network’s own DNS servers, unencrypted."
                                                   : "No servers are chosen: lookups go to the network’s own DNS servers (\(report.networkServers.joined(separator: ", "))), unencrypted.")
                    .font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
            } else {
                HStack(spacing: 8) {
                    ForEach(Array(report.servers.enumerated()), id: \.offset) { index, server in
                        ServerHealthCard(server: server, isPrimary: index == 0, entry: dns.catalogEntry(server.server))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            TextField("Search lookups", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
                .onSubmit { dns.query.search = search }
                .onChange(of: search) { _, text in dns.query.search = text }
                .accessibilityLabel("Search lookups")
            Picker("Show", selection: Binding(get: { dns.query.show }, set: { dns.query.show = $0 })) {
                ForEach(DNSLogQuery.Show.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            Text(dns.entries.count == 1 ? "1 lookup" : "\(dns.entries.count.formatted()) lookups")
                .font(.gd(11.5)).foregroundStyle(Theme.textSecondary).monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    static func title(_ show: DNSLogQuery.Show) -> String {
        switch show {
        case .all: "All"
        case .blocked: "Blocked"
        case .failed: "Failed"
        case .unencrypted: "Unencrypted"
        }
    }

    // MARK: The lookups

    @ViewBuilder private var log: some View {
        if dns.entries.isEmpty {
            EmptyStateView(symbol: "magnifyingglass", title: dns.query == DNSLogQuery() ? "No lookups yet" : "No lookups match",
                           message: dns.query == DNSLogQuery() ? "Lookups show here as apps make them." : nil)
        } else {
            Table(dns.entries, selection: Binding(get: { dns.selection }, set: { dns.selection = $0 })) {
                TableColumn("Time") { entry in
                    Text(entry.date.formatted(date: .omitted, time: .standard)).foregroundStyle(Theme.textSecondary).monospacedDigit().lineLimit(1)
                }
                .width(min: 84, ideal: 92, max: 110)
                TableColumn("App") { entry in
                    HStack(spacing: 5) {
                        if let app = entry.app {
                            Image(nsImage: AppIcons.icon(for: app)).resizable().frame(width: 16, height: 16)
                            Text(app.displayName).lineLimit(1)
                        } else {
                            Text("Unknown").foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                .width(min: 80, ideal: 104, max: 200)
                TableColumn("Name") { entry in
                    HStack(spacing: 6) {
                        Text(DomainName.unicode(entry.name)).lineLimit(1).truncationMode(.middle).help(entry.name)
                        if entry.type != "A" {
                            Text(entry.type).font(.code(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1).help("Asked for its \(entry.type) records")
                        }
                    }
                }
                .width(min: 110, ideal: 170)
                TableColumn("Answer") { entry in
                    Text(DNSText.outcome(entry.outcome)).foregroundStyle(DNSText.outcomeColor(entry.outcome)).lineLimit(1).truncationMode(.tail)
                        .help(DNSText.outcome(entry.outcome))
                }
                .width(min: 90, ideal: 140)
                TableColumn("Answered By") { entry in
                    HStack(spacing: 4) {
                        Image(systemName: entry.encrypted ? "lock.fill" : "lock.open")
                            .font(.system(size: 10))
                            .foregroundStyle(entry.encrypted ? Theme.allowed : Theme.warning)
                            .help(entry.encrypted ? "Encrypted, or answered by GuardDog itself" : "Sent unencrypted")
                            .accessibilityLabel(entry.encrypted ? "Encrypted" : "Unencrypted")
                        Text(entry.answeredBy).lineLimit(1)
                    }
                    .help("\(entry.answeredBy), in \(DNSText.milliseconds(entry.milliseconds))")
                }
                .width(min: 90, ideal: 130)
            }
            .contextMenu(forSelectionType: DNSLogEntry.ID.self) { ids in
                if let entry = dns.entries.first(where: { ids.contains($0.id) }) {
                    Button("Copy Name") { copy(entry.name) }
                    if case let .answered(addresses) = entry.outcome, !addresses.isEmpty {
                        Button("Copy Answer") { copy(addresses.joined(separator: "\n")) }
                    }
                    Divider()
                    Button("Show Connections to \(entry.name)") {
                        app.monitor.search = entry.name
                        app.monitor.sidebar = .allConnections
                    }
                    if !app.state.settings.dns.exceptions.contains(where: { DNSRouting.covers($0, entry.name) }) {
                        Button("Send \(entry.name) to the Network’s DNS") { app.addDNSException(entry.name) }
                    }
                }
            }
            .accessibilityLabel("DNS lookups")
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The proxy's state: a light and a word or two.
struct DNSStatusLabel: View {
    let state: DNSState?

    var body: some View {
        HStack(spacing: 6) {
            ColorDot(color: DNSText.color(state))
            Text(state?.title ?? DNSState.off.title).font(.gd(12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("DNS: \(state?.title ?? DNSState.off.title)")
    }
}

/// A line across the page that says something needs attention.
struct NoticeLine: View {
    let text: String
    var tint: Color = Theme.warning

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint)
            Text(text).font(.gd(12)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(tint.opacity(0.10))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }
}

/// One chosen server: how it's reached, and how it has done lately.
private struct ServerHealthCard: View {
    let server: DNSStatusReport.Server
    let isPrimary: Bool
    let entry: DNSCatalogEntry?

    var body: some View {
        let health = server.health
        let demoted = health.isDemoted(at: Date())
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: server.server.transport.isEncrypted ? "lock.fill" : "lock.open")
                    .font(.system(size: 11))
                    .foregroundStyle(server.server.transport.isEncrypted ? Theme.allowed : Theme.warning)
                    .accessibilityLabel(server.server.transport.isEncrypted ? "Encrypted" : "Unencrypted")
                Text(server.server.title).font(.gd(12.5, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer(minLength: 4)
                Text(isPrimary ? "First choice" : "Second choice").font(.gd(10.5)).foregroundStyle(Theme.textTertiary)
            }
            if let entry {
                Text("\(entry.operator) · \(entry.jurisdiction.name)").font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            HStack(spacing: 10) {
                Label(DNSText.milliseconds(health.averageMilliseconds), systemImage: "stopwatch")
                Label("\(health.successes.formatted()) answered", systemImage: "checkmark")
                if health.failures > 0 {
                    Label("\(health.failures.formatted()) failed", systemImage: "xmark").foregroundStyle(Theme.warning)
                }
            }
            .font(.gd(11)).foregroundStyle(Theme.textSecondary).labelStyle(.titleAndIcon).lineLimit(1)
            if demoted {
                Text("Not answering: asked last for a minute").font(.gd(11)).foregroundStyle(Theme.warning).lineLimit(1)
            } else if let failure = health.lastFailure, let at = health.lastFailureAt {
                Text("Last failed \(at.formatted(.relative(presentation: .named))): \(failure)")
                    .font(.gd(11)).foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.tail).help(failure)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(demoted ? Theme.warning : Theme.divider))
        .accessibilityElement(children: .combine)
    }
}

/// The inspector beside the DNS page: the lookup that's chosen, and where lookups go.
struct DNSInspector: View {
    let app: AppModel

    var body: some View {
        let dns = app.dns
        let settings = app.state.settings.dns
        if let entry = dns.selected {
            InspectorCard(title: "Lookup") {
                PropertyRow(label: "Name", value: DomainName.unicode(entry.name))
                PropertyRow(label: "Type", value: entry.type)
                PropertyRow(label: "App", value: entry.app?.displayName ?? "Unknown")
                if let path = entry.app?.path { PropertyRow(label: "Path", value: path) }
                PropertyRow(label: "When", value: entry.date.formatted(date: .abbreviated, time: .standard))
                PropertyRow(label: "Answer", value: DNSText.outcome(entry.outcome), tint: DNSText.outcomeColor(entry.outcome))
                PropertyRow(label: "Answered by", value: entry.answeredBy)
                PropertyRow(label: "Sent", value: entry.encrypted ? "Encrypted" : "Unencrypted", tint: entry.encrypted ? Theme.allowed : Theme.warning)
                PropertyRow(label: "Took", value: DNSText.milliseconds(entry.milliseconds))
            }
        }
        InspectorCard(title: "Where lookups go") {
            PropertyRow(label: "Proxy", value: settings.isOn ? dns.report.state.title : "Off")
            if settings.servers.isEmpty {
                PropertyRow(label: "Servers", value: "The network’s own")
            } else {
                ForEach(Array(settings.servers.enumerated()), id: \.offset) { index, server in
                    PropertyRow(label: index == 0 ? "First" : "Second", value: server.title)
                }
                PropertyRow(label: "If they fail", value: settings.whenUnreachable.title)
            }
            if !dns.report.networkServers.isEmpty {
                PropertyRow(label: "Network’s", value: dns.report.networkServers.joined(separator: ", "))
            }
            PropertyRow(label: "Blocklists", value: settings.blocksListedNames ? "Answered “no such domain”" : "Not used for lookups")
            PropertyRow(label: "Exceptions", value: settings.exceptions.isEmpty ? "None" : settings.exceptions.joined(separator: ", "))
        }
        InspectorCard(title: "Since it started") {
            PropertyRow(label: "Lookups", value: dns.report.lookups.formatted())
            PropertyRow(label: "Blocked", value: dns.report.blocked.formatted())
            PropertyRow(label: "Failed", value: dns.report.failed.formatted())
            if let started = dns.report.startedAt {
                PropertyRow(label: "Started", value: started.formatted(.relative(presentation: .named)))
            }
        }
    }
}

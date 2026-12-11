import AppKit
import GuardDogKit
import SwiftUI

/// The DNS page: how GuardDog's DNS proxy is doing (its state, its figures and each server's, the chosen ones and those
/// asked unencrypted) and the lookups it answered, newest first, with each one's status, answer and time.
struct DNSPage: View {
    let app: AppModel
    @State private var search = ""
    /// How tall the figures are, so they take no more room than they need (and scroll past a point).
    @State private var figuresHeight: CGFloat = 0

    private var dns: DNSModel { app.dns }
    private var settings: DNSSettings { app.state.settings.dns }

    /// The figures never take more than this, so the lookups keep room.
    static let figuresLimit: CGFloat = 300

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
                figures
                filterBar
                log
            }
        }
        .background(Theme.surfaceWash)
        .onAppear { dns.watch() }
        .onDisappear { dns.unwatch() }
    }

    // MARK: Figures

    private var figures: some View {
        ScrollView {
            DNSMetricsView(report: dns.report, catalog: dns.catalogEntry)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { figuresHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(figuresHeight, 60), Self.figuresLimit))
        .background(Theme.canvasWash)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
        .accessibilityLabel("DNS figures")
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            TextField("Search lookups", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 110, maxWidth: 200)
                .onSubmit { dns.query.search = search }
                .onChange(of: search) { _, text in dns.query.search = text }
                .accessibilityLabel("Search lookups")
            Picker("Show", selection: Binding(get: { dns.query.show }, set: { dns.query.show = $0 })) {
                ForEach(DNSLogQuery.Show.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Spacer(minLength: 6)
            // In a narrow window the buttons lose their titles, then the count goes.
            ViewThatFits(in: .horizontal) {
                listButtons(titled: true, counted: true)
                listButtons(titled: false, counted: true)
                listButtons(titled: false, counted: false)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.barWash)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    private func listButtons(titled: Bool, counted: Bool) -> some View {
        HStack(spacing: 10) {
            if counted {
                Text(countText).font(.gd(11.5)).foregroundStyle(dns.isPaused ? Theme.warning : Theme.textSecondary).monospacedDigit()
                    .lineLimit(1).fixedSize()
            }
            BarButton(title: titled ? (dns.isPaused ? "Resume" : "Pause") : nil, symbol: dns.isPaused ? "play.fill" : "pause.fill",
                      help: dns.isPaused ? "Resume: list new lookups again" : "Pause: hold the list still; lookups go on, and show once it’s resumed",
                      isOn: dns.isPaused) { dns.isPaused.toggle() }
                .fixedSize()
            BarButton(title: titled ? "Clear" : nil, symbol: "clear", help: "Clear: empty the list, so only lookups from now on are listed") { dns.clear() }
                .fixedSize()
        }
    }

    private var countText: String {
        let count = dns.entries.count == 1 ? "1 lookup" : "\(dns.entries.count.formatted()) lookups"
        return dns.isPaused ? "Paused · \(count)" : count
    }

    static func title(_ show: DNSLogQuery.Show) -> String {
        switch show {
        case .all: "All"
        case .blocked: "Blocked"
        case .errors: "Errors"
        case .unencrypted: "Unencrypted"
        }
    }

    // MARK: The lookups

    @ViewBuilder private var log: some View {
        if dns.entries.isEmpty {
            let unfiltered = dns.query == DNSLogQuery()
            EmptyStateView(symbol: "magnifyingglass",
                           title: !unfiltered ? "No lookups match" : dns.clearedAt != nil ? "No lookups since the list was cleared" : "No lookups yet",
                           message: unfiltered ? "Lookups show here as apps make them." : nil)
        } else {
            Table(dns.entries, selection: Binding(get: { dns.selection }, set: { dns.selection = $0 })) {
                TableColumn("Time") { entry in
                    Text(entry.date.formatted(date: .omitted, time: .standard)).foregroundStyle(Theme.textSecondary).monospacedDigit().lineLimit(1)
                }
                .width(min: 70, ideal: 82, max: 110)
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
                .width(min: 70, ideal: 96, max: 200)
                TableColumn("Name") { entry in
                    HStack(spacing: 6) {
                        Text(DomainName.unicode(entry.name)).lineLimit(1).truncationMode(.middle).help(entry.name)
                        if entry.type != "A" {
                            Text(entry.type).font(.code(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1).help("Asked for its \(entry.type) records")
                        }
                    }
                }
                .width(min: 100, ideal: 160)
                TableColumn("Status") { entry in
                    HStack(spacing: 5) {
                        ColorDot(color: DNSText.color(entry.status), size: 7)
                        Text(entry.status.title).lineLimit(1)
                    }
                    .help(entry.responseCode.map { "\(entry.status.title) (\(DNSResponseCode.mnemonic($0)))" } ?? entry.status.title)
                    .accessibilityElement(children: .combine)
                }
                .width(min: 70, ideal: 96, max: 130)
                TableColumn("Answer") { entry in
                    Text(entry.message).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(entry.status.isError ? Theme.warning : DNSText.outcomeColor(entry.outcome))
                        .help(entry.message)
                }
                .width(min: 90, ideal: 140)
                TableColumn("Answered By") { entry in
                    HStack(spacing: 4) {
                        Image(systemName: entry.encrypted ? "lock.fill" : "lock.open")
                            .font(.system(size: 10))
                            .foregroundStyle(entry.encrypted ? Theme.allowed : Theme.warning)
                            .help(entry.encrypted ? "Encrypted, or answered by GuardDog itself" : "Sent unencrypted")
                            .accessibilityLabel(entry.encrypted ? "Encrypted" : "Unencrypted")
                        Text(entry.answeredByTitle).lineLimit(1).truncationMode(.middle)
                    }
                    .help(entry.answeredByTitle)
                }
                .width(min: 90, ideal: 130)
                TableColumn("Took") { entry in
                    Text(DNSText.milliseconds(entry.milliseconds)).monospacedDigit().foregroundStyle(Theme.textSecondary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 46, ideal: 56, max: 80)
            }
            .contextMenu(forSelectionType: DNSLogEntry.ID.self) { ids in
                if let entry = dns.entries.first(where: { ids.contains($0.id) }) {
                    Button("Copy Name") { copy(entry.name) }
                    if case let .answered(addresses) = entry.outcome, !addresses.isEmpty {
                        Button("Copy Answer") { copy(addresses.joined(separator: "\n")) }
                    }
                    if entry.status.isError { Button("Copy Error") { copy(entry.message) } }
                    if let process = entry.app { HealthyPawsScanButton(programs: [process]) }
                    Divider()
                    Button("Show Connections to \(entry.name)") {
                        app.monitor.search = entry.name
                        app.monitor.sidebar = .allConnections
                    }
                    if !app.state.settings.dns.exceptions.contains(where: { DNSRouting.covers($0.normalizedDomain, entry.name) }) {
                        Button("Send \(entry.name) to the Network’s DNS") { app.addDNSException(entry.name) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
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
                PropertyRow(label: "Status", value: entry.responseCode.map { "\(entry.status.title) (\(DNSResponseCode.mnemonic($0)))" } ?? entry.status.title,
                            tint: entry.status.isError ? Theme.warning : Theme.textPrimary)
                PropertyRow(label: entry.status.isError ? "Error" : "Answer", value: entry.message, tint: DNSText.outcomeColor(entry.outcome))
                PropertyRow(label: "Answered by", value: entry.answeredBy)
                if let server = entry.server { PropertyRow(label: "Server", value: server, monospaced: true) }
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
            PropertyRow(label: "Exceptions", value: settings.exceptions.isEmpty ? "None"
                        : settings.exceptions.map { DNSExceptionText.summary($0, profiles: app.state.library.profiles) }.joined(separator: "\n"))
            if !settings.unencryptedProfiles.isEmpty {
                PropertyRow(label: "Unencrypted", value: DNSExceptionText.profileNames(settings.unencryptedProfiles, profiles: app.state.library.profiles),
                            tint: Theme.warning)
            }
        }
        InspectorCard(title: "Since it started") {
            PropertyRow(label: "Lookups", value: dns.report.lookups.formatted())
            PropertyRow(label: "Answered", value: DNSText.percent(dns.report.successRate))
            PropertyRow(label: "Blocked", value: dns.report.blocked.formatted())
            PropertyRow(label: "Failed", value: dns.report.failed.formatted())
            if let started = dns.report.startedAt {
                PropertyRow(label: "Started", value: started.formatted(.relative(presentation: .named)))
            }
        }
    }
}

/// Exceptions and profiles in words, for the inspector and Settings ▸ DNS.
enum DNSExceptionText {
    /// "intranet.example.com → 192.168.1.53, in Public Wi-Fi"
    static func summary(_ exception: DNSException, profiles: [Profile]) -> String {
        var text = "\(exception.normalizedDomain) → \(server(exception))"
        if let profile = exception.profileID { text += ", in \(profileName(profile, profiles: profiles))" }
        return text
    }

    /// Where its lookups go: its own server, or the network's.
    static func server(_ exception: DNSException) -> String {
        exception.hasServer ? exception.server?.trimmingCharacters(in: .whitespaces) ?? "" : "Network’s DNS"
    }

    /// The profile it applies in: "Every profile", or the profile's name.
    static func profile(_ exception: DNSException, profiles: [Profile]) -> String {
        exception.profileID.map { profileName($0, profiles: profiles) } ?? "Every profile"
    }

    static func profileName(_ id: UUID, profiles: [Profile]) -> String {
        profiles.first { $0.id == id }?.name ?? "A deleted profile"
    }

    static func profileNames(_ ids: [UUID], profiles: [Profile]) -> String {
        ids.map { profileName($0, profiles: profiles) }.joined(separator: ", ")
    }
}

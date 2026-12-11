import Charts
import GuardDogKit
import SwiftUI

/// The inspector: what's chosen in the list, card by card. With nothing chosen, a summary of everything shown.
struct InspectorView: View {
    let app: AppModel
    private var monitor: MonitorModel { app.monitor }

    var body: some View {
        ScrollView {
            GlassGroup {
                VStack(alignment: .leading, spacing: 12) {
                    if monitor.sidebar == .dns {
                        DNSInspector(app: app)
                    } else if monitor.sidebar.listsRules {
                        RulesInspector(app: app)
                    } else if monitor.sidebar.isRules {
                        OrganizeInspector(app: app)
                    } else if let entry = monitor.logChoice {
                        LogLineCards(app: app, entry: monitor.log.first { $0.id == entry.id } ?? entry)
                    } else if let selection = monitor.selection, let node = monitor.node(for: selection) {
                        SelectionCards(app: app, node: node)
                    } else if monitor.selections.count > 1 {
                        ChosenSummary(app: app)
                    } else {
                        MonitorSummary(app: app)
                    }
                }
            }
            .padding(12)
        }
        .windowGlass()
        .accessibilityLabel("Inspector")
    }
}

/// Everything the list shows: totals, the busiest apps, domains and countries, and what needs attention.
private struct MonitorSummary: View {
    let app: AppModel
    private var monitor: MonitorModel { app.monitor }

    var body: some View {
        let hosts = monitor.hosts
        let denied = hosts.reduce(0) { $0 + $1.verdicts.denied }
        let incoming = hosts.filter { $0.direction == .incoming }.reduce(0) { $0 + $1.totalConnections }
        let busiest = monitor.apps.sorted { $0.sent + $0.received > $1.sent + $1.received }.prefix(5)
        let domains = Self.top(hosts) { $0.domain }
        let countries = Self.top(hosts.filter { $0.geo?.country != nil }) { $0.geo?.country ?? "" }
        VStack(alignment: .leading, spacing: 12) {
            InspectorCard(title: monitor.showsHistory ? "Everything shown" : "Everything now") {
                PropertyRow(label: "Time", value: Self.time(monitor))
                PropertyRow(label: "Apps", value: "\(monitor.apps.count)")
                PropertyRow(label: "Connections", value: monitor.showsHistory ? "\(monitor.connectionCount)"
                                                                               : "\(monitor.connectionCount) (\(monitor.totals.open) open)")
                PropertyRow(label: "Sent", value: ByteText.string(monitor.totals.sent), tint: Theme.textPrimary)
                PropertyRow(label: "Received", value: ByteText.string(monitor.totals.received))
                if denied > 0 {
                    SummaryLink(label: "Denied", value: denied == 1 ? "1 connection" : "\(denied) connections", tint: Theme.denied,
                                help: "List only denied connections") { monitor.verdict = .denied }
                }
                if incoming > 0 {
                    SummaryLink(label: "Incoming", value: incoming == 1 ? "1 connection" : "\(incoming) connections",
                                help: "List only incoming connections") { monitor.direction = .incoming }
                }
                if !app.state.alerts.isEmpty {
                    PropertyRow(label: "Waiting", value: "\(app.state.alerts.count) to answer", tint: Theme.accentText)
                }
                if app.state.reviewCount > 0 {
                    SummaryLink(label: "To review", value: app.state.reviewCount == 1 ? "1 rule" : "\(app.state.reviewCount) rules", tint: Theme.toReview,
                                help: "List only connections decided by rules to review") { monitor.verdict = .toReview }
                }
            }
            if !busiest.isEmpty {
                InspectorCard(title: "Most traffic: apps") {
                    ForEach(Array(busiest), id: \.id) { summary in
                        TopLine(title: summary.identity.displayName, bytes: summary.sent + summary.received,
                                help: "List only \(summary.identity.displayName)’s connections") {
                            monitor.sidebar = .app(summary.id)
                        } icon: {
                            Image(nsImage: AppIcons.icon(for: summary.identity)).resizable().frame(width: 16, height: 16)
                        }
                    }
                }
            }
            if !domains.isEmpty {
                InspectorCard(title: "Most traffic: domains") {
                    ForEach(domains, id: \.0) { domain, bytes in
                        TopLine(title: DomainName.unicode(domain), bytes: bytes, help: "List only the connections to \(DomainName.unicode(domain))") {
                            monitor.search = "host:\(domain)"
                        } icon: {
                            Image(systemName: "globe").foregroundStyle(Theme.icon).frame(width: 16, height: 16)
                        }
                    }
                }
            }
            if !countries.isEmpty {
                InspectorCard(title: "Most traffic: countries") {
                    ForEach(countries, id: \.0) { code, bytes in
                        TopLine(title: Countries.name(code), bytes: bytes, help: "List only the connections to \(Countries.name(code))") {
                            if monitor.countryFilter != code { monitor.toggleCountryFilter(code) }
                        } icon: {
                            Text(Countries.flag(code)).frame(width: 16, height: 16)
                        }
                    }
                }
            }
            Text("Choose an app, a domain or a host to see more about it. Click a line here to list only what it counts.")
                .font(.gd(11.5))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 4)
        }
    }

    /// The time the figures cover, in words.
    static func time(_ monitor: MonitorModel) -> String {
        monitor.showsHistory ? MonitorChartPanel.describe(monitor.timeRange)
            : monitor.fromNow.map { "Since \($0.formatted(date: .omitted, time: .standard)), live" } ?? "The last hour, live"
    }

    /// The five busiest by some key, with their bytes.
    static func top(_ hosts: [HostSummary], by key: (HostSummary) -> String) -> [(String, UInt64)] {
        var totals: [String: UInt64] = [:]
        for host in hosts { totals[key(host), default: 0] += host.sent + host.received }
        return totals.filter { !$0.key.isEmpty && $0.value > 0 }
            .sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .prefix(5).map { ($0.key, $0.value) }
    }
}

/// Several rows chosen at once (⌘-click adds a row or takes it away, ⇧-click chooses the rows between): what they add
/// up to, each of them with its traffic (clicking one chooses it alone), and their busiest domains and countries.
private struct ChosenSummary: View {
    let app: AppModel
    private var monitor: MonitorModel { app.monitor }

    var body: some View {
        let selections = monitor.selections
        let hosts = monitor.hosts(inAny: selections)
        let sent = hosts.reduce(0) { $0 + $1.sent }
        let received = hosts.reduce(0) { $0 + $1.received }
        let connections = hosts.reduce(0) { $0 + $1.totalConnections }
        let open = hosts.reduce(0) { $0 + $1.openConnections }
        let denied = hosts.reduce(0) { $0 + $1.verdicts.denied }
        let apps = Set(hosts.map(\.app)).count
        let domains = MonitorSummary.top(hosts) { $0.domain }
        let countries = MonitorSummary.top(hosts.filter { $0.geo?.country != nil }) { $0.geo?.country ?? "" }
        VStack(alignment: .leading, spacing: 12) {
            InspectorCard(title: "\(selections.count) chosen") {
                PropertyRow(label: "Time", value: MonitorSummary.time(monitor))
                PropertyRow(label: "Apps", value: "\(apps)")
                PropertyRow(label: "Hosts", value: "\(hosts.count)")
                PropertyRow(label: "Connections", value: monitor.showsHistory ? "\(connections)" : "\(connections) (\(open) open)")
                PropertyRow(label: "Sent", value: ByteText.string(sent), tint: Theme.textPrimary)
                PropertyRow(label: "Received", value: ByteText.string(received))
                if denied > 0 {
                    PropertyRow(label: "Denied", value: denied == 1 ? "1 connection" : "\(denied) connections", tint: Theme.denied)
                }
            }
            InspectorCard(title: "Chosen") {
                ForEach(selections, id: \.self) { selection in
                    let title = monitor.title(of: selection)
                    TopLine(title: title, bytes: monitor.hosts(in: selection).reduce(0) { $0 + $1.sent + $1.received },
                            help: "Choose only \(title)") {
                        monitor.selections = [selection]
                    } icon: {
                        icon(for: selection)
                    }
                }
            }
            if !domains.isEmpty {
                InspectorCard(title: "Most traffic: domains") {
                    ForEach(domains, id: \.0) { domain, bytes in
                        TopLine(title: DomainName.unicode(domain), bytes: bytes, help: "List only the connections to \(DomainName.unicode(domain))") {
                            monitor.search = "host:\(domain)"
                        } icon: {
                            Image(systemName: "globe").foregroundStyle(Theme.icon).frame(width: 16, height: 16)
                        }
                    }
                }
            }
            if !countries.isEmpty {
                InspectorCard(title: "Most traffic: countries") {
                    ForEach(countries, id: \.0) { code, bytes in
                        TopLine(title: Countries.name(code), bytes: bytes, help: "List only the connections to \(Countries.name(code))") {
                            if monitor.countryFilter != code { monitor.toggleCountryFilter(code) }
                        } icon: {
                            Text(Countries.flag(code)).frame(width: 16, height: 16)
                        }
                    }
                }
            }
            Text("⌘-click a row to add it or take it away, or ⇧-click to choose the rows between. With nothing chosen, everything shows.")
                .font(.gd(11.5))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 4)
        }
    }

    /// An app's icon, a country's flag, or a symbol for a host, a domain or a group.
    @ViewBuilder private func icon(for selection: MonitorSelection) -> some View {
        if selection.isSingleApp, let key = selection.app, let identity = monitor.identity(key) ?? monitor.app(key)?.identity {
            Image(nsImage: AppIcons.icon(for: identity)).resizable().frame(width: 16, height: 16)
        } else if let country = selection.country, !country.isEmpty {
            Text(Countries.flag(country)).frame(width: 16, height: 16)
        } else {
            Image(systemName: selection.group == .incoming ? "arrow.down.left.circle" : selection.group == .localNetwork ? "house" : "globe")
                .foregroundStyle(Theme.icon).frame(width: 16, height: 16)
        }
    }
}

/// A line of a "most traffic" card: an icon, a name and its bytes. Clicking it lists only what it names.
private struct TopLine<Icon: View>: View {
    let title: String
    let bytes: UInt64
    let help: String
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon().accessibilityHidden(true)
                Text(title).font(.gd(12)).lineLimit(1).truncationMode(.middle).underline(hovering)
                Spacer()
                Text(ByteText.string(bytes)).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointingHand()
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityHint(help)
    }
}

/// A line of the summary that, clicked, lists only the connections it counts.
private struct SummaryLink: View {
    let label: String
    let value: String
    var tint: Color = Theme.textPrimary
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).frame(width: 84, alignment: .trailing)
                Text(value).font(.gd(11.5)).foregroundStyle(tint).underline(hovering)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    .opacity(hovering ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointingHand()
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityHint(help)
    }
}

/// What's chosen: an app, a domain, a country, a group or a host.
private struct SelectionCards: View {
    let app: AppModel
    let node: TrafficNode
    private var monitor: MonitorModel { app.monitor }

    var body: some View {
        switch node.kind {
        case let .app(key):
            if let identity = monitor.identity(key) { AppCards(identity: identity, node: node, flows: monitor.flows(for: node.scope)) }
        case let .host(host):
            if let identity = monitor.identity(host.app) { HostCards(identity: identity, host: host, flows: monitor.flows(for: node.scope)) }
        case .domain, .country, .group:
            GroupCards(node: node, monitor: monitor)
        case .macOS:
            // Choosing macOS's row chooses its programs: the inspector shows them as several rows chosen.
            EmptyView()
        }
        TrafficCard(node: node, chart: monitor.chart, live: !monitor.showsHistory)
        if !node.verdicts.entries.isEmpty {
            BlocklistCard(app: app, entries: node.verdicts.entries, identity: node.scope.app.flatMap { monitor.identity($0) })
        }
        if let key = node.scope.app, let identity = monitor.identity(key), let policy = monitor.policies.policy(for: identity) {
            DeveloperNoteCard(policy: policy, facts: connectionFacts)
        }
        rules
    }

    /// The connection a row stands for, to find what the app's developer says about it: a host's (or a domain's) newest.
    /// None for an app's own row, which stands for all of them.
    private var connectionFacts: FlowFacts? {
        if case .app = node.kind { return nil }
        return monitor.latestFacts(for: node.scope)
    }

    @ViewBuilder private var rules: some View {
        switch node.kind {
        case let .app(key):
            if let identity = monitor.identity(key) {
                RuleCards(app: app, title: "Rules for this app", rules: app.state.rules(about: identity).map { ($0, false) }, verdicts: node.verdicts)
            }
        case .host:
            let matches = monitor.latestFacts(for: node.scope).map { app.state.matchingRules($0) } ?? []
            RuleCards(app: app, title: "Rules that apply, first to last", rules: matches.enumerated().map { ($1.rule, $0 == 0) },
                      verdicts: node.verdicts)
        default:
            if node.scope.app != nil {
                let matches = monitor.latestFacts(for: node.scope).map { app.state.matchingRules($0) } ?? []
                RuleCards(app: app, title: "Rules that apply, first to last", rules: matches.enumerated().map { ($1.rule, $0 == 0) },
                          verdicts: node.verdicts)
            } else {
                // Several apps: the rules that decided their connections.
                RuleCards(app: app, title: "Rules that decided", rules: node.verdicts.ruleIDs.compactMap { app.state.rule($0) }.map { ($0, false) },
                          verdicts: node.verdicts, canMakeRule: node.scope.country == nil)
            }
        }
    }
}

/// A domain, a country or a group: what it is, and its busiest hosts.
private struct GroupCards: View {
    let node: TrafficNode
    let monitor: MonitorModel

    var body: some View {
        let hosts = monitor.hosts(in: node.scope).sorted { $0.sent + $0.received > $1.sent + $1.received }
        HStack(spacing: 10) {
            header
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.gd(15, .semibold)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                Text(subtitle(hosts)).font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 4)
        if case let .domain(domain) = node.kind {
            let note = IPAddress(domain) == nil ? ServerNotes.note(for: domain) : nil
            if DomainName.unicode(domain) != domain || note != nil {
                InspectorCard(title: "Domain") {
                    if DomainName.unicode(domain) != domain {
                        PropertyRow(label: "Shown as", value: DomainName.unicode(domain))
                        PropertyRow(label: "Spelled", value: domain, monospaced: true)
                    }
                    if let note { ServerNoteRows(note: note) }
                }
            }
        }
        InspectorCard(title: hosts.count > 6 ? "Busiest hosts" : "Hosts") {
            ForEach(hosts.prefix(6)) { host in
                let deniedOnly = host.verdicts.denied > 0 && host.verdicts.allowed == 0
                HStack(spacing: 6) {
                    Circle().fill(deniedOnly ? Theme.denied : Theme.allowed)
                        .frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(DomainName.unicode(host.name)).font(IPAddress(host.name) == nil ? .gd(11.5) : .code(11)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(ByteText.string(host.sent + host.received)).font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                // The dot's color, in words.
                .accessibilityValue(deniedOnly ? "Denied" : "Allowed")
            }
            if hosts.count > 6 { Text("and \(hosts.count - 6) more").font(.gd(11.5)).foregroundStyle(Theme.textSecondary) }
        }
    }

    @ViewBuilder private var header: some View {
        switch node.kind {
        case let .country(code) where !code.isEmpty:
            Text(Countries.flag(code)).font(.system(size: 30)).accessibilityHidden(true)
        default:
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(Theme.accent).accessibilityHidden(true)
        }
    }

    private var symbol: String {
        switch node.kind {
        case .group(.incoming): "arrow.down.left.circle"
        case .group(.localNetwork): "house"
        case .country: "mappin.slash"
        default: "globe"
        }
    }

    private var title: String {
        switch node.kind {
        case let .domain(domain): DomainName.unicode(domain)
        case let .country(code): code.isEmpty ? "No known place" : Countries.name(code)
        case let .group(group): group.title
        default: ""
        }
    }

    private func subtitle(_ hosts: [HostSummary]) -> String {
        let apps = Set(hosts.map(\.app)).count
        let hostText = hosts.count == 1 ? "1 host" : "\(hosts.count) hosts"
        if let app = node.scope.app, let identity = monitor.identity(app) { return "\(hostText) reached by \(identity.displayName)" }
        return apps == 1 ? "\(hostText), 1 app" : "\(hostText), \(apps) apps"
    }
}

/// What's chosen's traffic: a small chart of the page shown, and its totals.
private struct TrafficCard: View {
    let node: TrafficNode
    let chart: [ChartBucket]
    let live: Bool

    var body: some View {
        InspectorCard(title: "Traffic") {
            if chart.contains(where: { $0.counts.sent > 0 || $0.counts.received > 0 }) {
                Sparkline(buckets: chart).padding(.bottom, 2)
            }
            PropertyRow(label: "Connections", value: live ? "\(node.totalConnections) (\(node.openConnections) open)" : "\(node.totalConnections)")
            PropertyRow(label: "Sent", value: ByteText.string(node.sent), tint: Theme.sent)
            PropertyRow(label: "Received", value: ByteText.string(node.received), tint: Theme.shieldText)
            PropertyRow(label: "First seen", value: node.firstSeen.formatted(date: .abbreviated, time: .standard))
            PropertyRow(label: "Last active", value: live && node.openConnections > 0 ? "Now" : node.lastActivity.formatted(date: .abbreviated, time: .standard))
        }
    }
}

/// Sent above the line, received below, across the chart's page.
struct Sparkline: View {
    let buckets: [ChartBucket]
    var height: CGFloat = 40

    var body: some View {
        Chart {
            ForEach(buckets, id: \.start) { bucket in
                AreaMark(x: .value("Time", bucket.start), y: .value("Bytes", Double(bucket.counts.sent)), series: .value("Way", "Sent"))
                    .foregroundStyle(Theme.sent.opacity(0.75))
                    .interpolationMethod(.monotone)
                AreaMark(x: .value("Time", bucket.start), y: .value("Bytes", -Double(bucket.counts.received)), series: .value("Way", "Received"))
                    .foregroundStyle(Theme.received.opacity(0.75))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(height: height)
        .accessibilityLabel("Traffic over time")
        .accessibilityValue("Sent \(ByteText.string(buckets.reduce(0) { $0 + $1.counts.sent })), received \(ByteText.string(buckets.reduce(0) { $0 + $1.counts.received }))")
    }
}

/// An app: who made it and whether its signature proves it, and what it has done.
private struct AppCards: View {
    let identity: ProcessIdentity
    let node: TrafficNode
    let flows: [LiveFlow]

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: AppIcons.icon(for: identity)).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(identity.displayName).font(.gd(15, .semibold)).foregroundStyle(Theme.textPrimary)
                Text("\(identity.signer.verifiedTitle) · \(node.hostCount == 1 ? "1 host" : "\(node.hostCount) hosts")")
                    .font(.gd(11.5)).foregroundStyle(identity.signer.isTrusted ? Theme.textSecondary : Theme.warning)
            }
        }
        .padding(.horizontal, 4)
        IdentityCard(title: "App", identity: identity)
        let helpers = Set(flows.compactMap(\.facts.via)).sorted { $0.displayName < $1.displayName }
        ForEach(helpers, id: \.key) { helper in
            IdentityCard(title: "Connects through", identity: helper)
        }
    }
}

/// A host: where it is, how the app reached it, and the connections to it.
private struct HostCards: View {
    let identity: ProcessIdentity
    let host: HostSummary
    let flows: [LiveFlow]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: host.direction == .incoming ? "arrow.down.left.circle" : (host.scope == .localNetwork ? "house" : "globe"))
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(DomainName.unicode(host.name)).font(.gd(15, .semibold)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                Text(host.direction == .incoming ? "Connected to \(identity.displayName)" : "Reached by \(identity.displayName)")
                    .font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 4)
        InspectorCard(title: "Host") {
            PropertyRow(label: "Name", value: IPAddress(host.name) == nil ? host.name : "Not known")
            if IPAddress(host.name) == nil, host.domain != host.name { PropertyRow(label: "Domain", value: host.domain) }
            if IPAddress(host.name) == nil, let note = ServerNotes.note(for: host.name) { ServerNoteRows(note: note) }
            PropertyRow(label: host.addresses.count == 1 ? "Address" : "Addresses", value: host.addresses.joined(separator: "\n"), monospaced: true)
            PropertyRow(label: "Network", value: Self.scope(host.scope))
            if let geo = host.geo {
                if let country = geo.country {
                    PropertyRow(label: "Country", value: "\(Countries.flag(country)) \(Countries.name(country))")
                    if let continent = Continent.of(country) { PropertyRow(label: "Continent", value: continent.title) }
                }
                if let organization = geo.organization { PropertyRow(label: "Network of", value: organization) }
                if let asn = geo.asn { PropertyRow(label: "AS number", value: "AS\(asn)", monospaced: true) }
            }
            PropertyRow(label: "Direction", value: host.direction == .incoming ? "Incoming" : "Outgoing")
            PropertyRow(label: host.ports.count == 1 ? "Port" : "Ports", value: host.ports.map(String.init).joined(separator: ", "), monospaced: true)
            PropertyRow(label: "Protocol", value: host.transports.map(\.title).joined(separator: ", "))
            if !host.viaNames.isEmpty { PropertyRow(label: "Through", value: host.viaNames.joined(separator: "\n")) }
        }
        if !flows.isEmpty {
            InspectorCard(title: "Latest connections") {
                ForEach(flows.prefix(8)) { flow in
                    HStack(spacing: 6) {
                        Circle().fill(flow.isOpen ? Theme.success : Theme.textTertiary).frame(width: 6, height: 6).accessibilityHidden(true)
                        Text(flow.facts.started.formatted(date: .omitted, time: .standard)).font(.gd(11.5)).monospacedDigit()
                        Text(flow.facts.remote?.address ?? "").font(.code(11)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(ByteText.string(flow.sent + flow.received)).font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(flow.isOpen ? "Open" : "Closed")
                }
            }
        }
    }

    static func scope(_ scope: IPAddress.Scope?) -> String {
        switch scope {
        case .loopback: "This Mac"
        case .localNetwork: "Local network"
        case .multicast: "Many devices (multicast)"
        case .broadcast: "Every device on the network"
        case .internet: "Internet"
        case nil: "Not known"
        }
    }
}

/// A line of the log, chosen: the one connection, what was decided about it and by what, and the app that made it.
private struct LogLineCards: View {
    let app: AppModel
    let entry: LoggedConnection

    var body: some View {
        let name = DomainName.unicode(entry.key.name)
        HStack(spacing: 10) {
            Image(nsImage: AppIcons.icon(for: entry.app)).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.gd(15, .semibold)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                Text(entry.key.direction == .incoming ? "Connected to \(entry.app.displayName)" : "Reached by \(entry.app.displayName)")
                    .font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 4)
        InspectorCard(title: "Connection") {
            PropertyRow(label: "Started", value: entry.started.formatted(date: .abbreviated, time: .standard))
            PropertyRow(label: "Ended", value: entry.ended?.formatted(date: .abbreviated, time: .standard) ?? "Open, or not known")
            PropertyRow(label: "Direction", value: entry.key.direction == .incoming ? "Incoming" : "Outgoing")
            if let remote = entry.remote {
                PropertyRow(label: "Address", value: remote.address.contains(":") ? "[\(remote.address)]:\(remote.port)" : "\(remote.address):\(remote.port)",
                            monospaced: true)
            }
            PropertyRow(label: "Protocol", value: entry.transport.title)
            if let via = entry.viaName { PropertyRow(label: "Through", value: via) }
            if IPAddress(entry.key.name) == nil, let note = ServerNotes.note(for: entry.key.name) { ServerNoteRows(note: note) }
            PropertyRow(label: "Sent", value: ByteText.string(entry.sent), tint: Theme.sent)
            PropertyRow(label: "Received", value: ByteText.string(entry.received), tint: Theme.shieldText)
            PropertyRow(label: "Verdict", value: ConnectionLogView.word(entry.verdict), tint: ConnectionLogView.color(entry.verdict))
            PropertyRow(label: "Why", value: Self.why(entry.verdict))
        }
        if let id = entry.verdict.ruleID, let rule = app.state.rule(id) {
            InspectorCard(title: "Rule that decided") {
                RuleLine(app: app, rule: rule, decides: true)
            }
        }
        if let listed = entry.verdict.entry {
            BlocklistCard(app: app, entries: [listed], identity: entry.app)
        }
        if let policy = app.monitor.policies.policy(for: entry.app) {
            DeveloperNoteCard(policy: policy, facts: facts)
        }
        IdentityCard(title: "App", identity: entry.app)
        BarButton(title: "Show the Row", symbol: "list.bullet.indent", help: "Choose this connection’s host in the list") {
            app.monitor.logChoice = nil
            if app.monitor.host(entry.key.id) != nil { app.monitor.selection = .host(app: entry.key.app, host: entry.key.id) }
        }
        .padding(.horizontal, 4)
    }

    /// The line as the filter saw the connection, near enough to find what the app's developer says about it.
    private var facts: FlowFacts {
        FlowFacts(id: entry.id, started: entry.started, direction: entry.key.direction, transport: entry.transport, remote: entry.remote,
                  local: nil, remoteHostname: IPAddress(entry.key.name) == nil ? entry.key.name : nil, app: entry.app, via: nil, pid: 0)
    }

    /// Why a connection went the way it did, in words.
    static func why(_ verdict: FlowVerdict) -> String {
        switch verdict.reason {
        case .rule: "A rule decided"
        case .blocklist: verdict.entry.map { "The blocklist entry “\($0)”" } ?? "A blocklist entry"
        case .silentMode: "Decided silently, with a rule to review"
        case .fallback: "No one could answer: a rule to review"
        case .answered: "Answered in an alert"
        case .autoAnswered: "No one answered in time: a rule to review"
        case .filterOff: "The network filter was off"
        case .exempt: "macOS’s own name lookups are never held up"
        case .expired: "macOS gave up waiting for an answer"
        case .waiting: "Waiting for an answer"
        case .watching: "Seen while GuardDog only watched"
        }
    }
}

/// What a well-known server is for, and what denying it does (GuardDog's own notes, compiled in).
private struct ServerNoteRows: View {
    let note: ServerNotes.Note

    var body: some View {
        PropertyRow(label: "The server", value: note.about)
        if let ifDenied = note.ifDenied { PropertyRow(label: "If denied", value: ifDenied) }
    }
}

/// What the app's developer says about its connections (its Internet Access Policy, kept inside the app), and about the
/// connection chosen when the policy mentions it.
private struct DeveloperNoteCard: View {
    let policy: InternetAccessPolicy
    /// The connection chosen (a host's newest, or a log line's); nil for an app's row.
    let facts: FlowFacts?

    var body: some View {
        InspectorCard(title: "Developer’s note") {
            if let about = policy.applicationDescription { PropertyRow(label: "About the app", value: about) }
            if let name = policy.developerName { PropertyRow(label: "Developer", value: name) }
            if let facts {
                if let entry = policy.connection(for: facts) {
                    PropertyRow(label: "Purpose", value: entry.purpose.isEmpty ? "The developer doesn’t say." : entry.purpose)
                    if let consequences = entry.denyConsequences { PropertyRow(label: "If denied", value: consequences, tint: Theme.warning) }
                } else {
                    Text("The developer’s note doesn’t mention this connection.").font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                }
            }
            Text("Written by the app’s developer and kept inside the app.").font(.gd(11)).foregroundStyle(Theme.textTertiary)
        }
    }
}

/// A program's code signature, and where it is.
private struct IdentityCard: View {
    let title: String
    let identity: ProcessIdentity

    var body: some View {
        InspectorCard(title: title) {
            PropertyRow(label: "Name", value: identity.displayName)
            // What one of macOS's own programs is for, from the notes inside GuardDog.
            if let note = ProcessNotes.note(for: identity) { PropertyRow(label: "What it is", value: note) }
            PropertyRow(label: "Signed by", value: identity.signer.verifiedTitle, tint: identity.signer.isTrusted ? Theme.textPrimary : Theme.warning)
            if let team = identity.teamID { PropertyRow(label: "Team", value: team, monospaced: true) }
            if let signingID = identity.signingID { PropertyRow(label: "Identifier", value: signingID, monospaced: true) }
            if let bundleID = identity.bundleID, bundleID != identity.signingID { PropertyRow(label: "Bundle ID", value: bundleID, monospaced: true) }
            // How code signing names it, as other tools quote it.
            if !identity.isUnknown { PropertyRow(label: "Code ID", value: identity.codeID, monospaced: true) }
            if let kind = identity.extensionKind { PropertyRow(label: "Kind", value: kind.title) }
            PropertyRow(label: "Path", value: identity.path.isEmpty ? "Not known" : identity.path, monospaced: true)
        }
    }
}

/// The rules about what's chosen in the Monitor, the one that decides first, each with what can be done to it.
private struct RuleCards: View {
    let app: AppModel
    let title: String
    /// The rules, each with whether it's the one that decides.
    let rules: [(Rule, Bool)]
    let verdicts: VerdictTally
    var canMakeRule = true

    var body: some View {
        InspectorCard(title: title) {
            if verdicts.allowed + verdicts.denied + verdicts.waiting > 0 {
                HStack(spacing: 12) {
                    tally(verdicts.allowed, "allowed", Theme.allowed)
                    tally(verdicts.denied, "denied", Theme.denied)
                    tally(verdicts.waiting, "waiting", Theme.accentText)
                }
            }
            if rules.isEmpty {
                Text("No rule covers this yet.").font(.gd(11.5)).foregroundStyle(Theme.textTertiary)
            }
            ForEach(rules, id: \.0.id) { rule, decides in
                RuleLine(app: app, rule: rule, decides: decides)
            }
            if canMakeRule {
                BarButton(title: "New Rule…", symbol: "plus", help: "A new rule, shaped like what’s chosen (⌘N)") { app.actions.newRule() }
            }
        }
    }

    @ViewBuilder private func tally(_ count: Int, _ word: String, _ color: Color) -> some View {
        if count > 0 {
            Text("\(count) \(word)").font(.gd(11.5, .medium)).foregroundStyle(color)
        }
    }
}

/// One rule in a card: its action, what it says, and a menu.
struct RuleLine: View {
    let app: AppModel
    let rule: Rule
    var decides = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ActionCapsule(action: rule.action, needsReview: rule.needsReview)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.sentence).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                let notes = [decides ? "Decides" : nil, rule.isEnabled ? nil : "Off", rule.owner == .anyone ? nil : "For \(rule.owner.title)",
                             rule.lifetime.isTemporary ? RuleText.lifetime(rule.lifetime) : nil,
                             rule.priority == .normal ? nil : rule.priority.title + " priority"].compactMap { $0 }
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · ")).font(.gd(10.5, .medium))
                        .foregroundStyle(decides ? Theme.accentText : Theme.textSecondary)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Edit Rule…") { app.actions.edit(rule) }
                if rule.needsReview { Button("Approve") { app.actions.approve([rule.id]) } }
                Button(rule.isEnabled ? "Turn Off" : "Turn On") { app.actions.setEnabled([rule.id], !rule.isEnabled) }
                Divider()
                Button("Delete…") { app.actions.delete([rule.id]) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("What to do with this rule")
            .accessibilityLabel("Actions for \(rule.sentence)")
        }
        .opacity(rule.isEnabled ? 1 : 0.6)
        .accessibilityElement(children: .contain)
    }
}

/// The inspector beside the rules: the chosen rule in full, a few chosen at once, or a summary.
private struct RulesInspector: View {
    let app: AppModel

    var body: some View {
        let chosen = app.state.rules.filter { app.monitor.ruleSelection.contains($0.id) }
        if chosen.count == 1, let rule = chosen.first {
            RuleDetails(app: app, rule: rule)
        } else if chosen.count > 1 {
            InspectorCard(title: "\(chosen.count) rules") {
                ForEach(chosen.prefix(6)) { RuleLine(app: app, rule: $0) }
                if chosen.count > 6 { Text("and \(chosen.count - 6) more").font(.gd(11.5)).foregroundStyle(Theme.textSecondary) }
                HStack(spacing: 6) {
                    if chosen.contains(where: \.needsReview) {
                        BarButton(title: "Approve", help: "They leave To Review") { app.actions.approve(chosen.map(\.id)) }
                    }
                    BarButton(title: chosen.allSatisfy(\.isEnabled) ? "Turn Off" : "Turn On", help: "Turn the rules on or off") {
                        app.actions.setEnabled(chosen.map(\.id), !chosen.allSatisfy(\.isEnabled))
                    }
                    BarButton(title: "Delete…", help: "Delete the rules") { app.actions.delete(chosen.map(\.id)) }
                }
            }
        } else {
            let rules = app.state.rules
            InspectorCard(title: "Rules") {
                PropertyRow(label: "Rules", value: "\(rules.count)")
                PropertyRow(label: "Allow", value: "\(rules.count { $0.action == .allow })", tint: Theme.allowed)
                PropertyRow(label: "Deny", value: "\(rules.count { $0.action == .deny })", tint: Theme.denied)
                PropertyRow(label: "Ask", value: "\(rules.count { $0.action == .ask })")
                if rules.contains(where: { $0.action == .hide }) { PropertyRow(label: "Hide", value: "\(rules.count { $0.action == .hide })") }
                PropertyRow(label: "To review", value: "\(app.state.reviewCount)", tint: Theme.toReview)
                PropertyRow(label: "Temporary", value: "\(app.state.temporaryCount)")
                PropertyRow(label: "Off", value: "\(rules.count { !$0.isEnabled })")
            }
            InspectorCard(title: "Which rule decides") {
                Text("The most specific rule that matches a connection decides: a high-priority rule first, then one for an exact host or address, then an address range, then a domain, then any server. Then fewer ports, a named protocol, a named app, one person’s programs before everyone’s, and one direction. Deny goes before Ask, and Ask before Allow, when all else is equal.")
                    .font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One rule in full.
private struct RuleDetails: View {
    let app: AppModel
    let rule: Rule

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProcessIcon(match: rule.process, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                ActionCapsule(action: rule.action, needsReview: rule.needsReview)
                Text(rule.sentence).font(.gd(13, .semibold)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 4)
        HStack(spacing: 6) {
            BarButton(title: "Edit…", symbol: "pencil", help: "Edit the rule", isProminent: true) { app.actions.edit(rule) }
            if rule.needsReview {
                BarButton(title: "Approve", symbol: "checkmark", help: "It leaves To Review") { app.actions.approve([rule.id]) }
            }
            BarButton(title: rule.isEnabled ? "Turn Off" : "Turn On", help: "Turn the rule on or off") { app.actions.setEnabled([rule.id], !rule.isEnabled) }
            BarButton(title: "Delete…", help: "Delete the rule") { app.actions.delete([rule.id]) }
        }
        .padding(.horizontal, 4)
        let reasons = RuleMaintenance.whyNotInEffect(rule, rules: app.state.rules, library: app.state.library, settings: app.state.settings)
        if !reasons.isEmpty {
            InspectorCard(title: "Not in Effect") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(reasons, id: \.self) { reason in
                        Label {
                            Text(reason).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "pause.circle").foregroundStyle(Theme.warning)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        InspectorCard(title: "Rule") {
            PropertyRow(label: "Process", value: rule.process.title)
            if let program = rule.process.program {
                PropertyRow(label: "Path", value: program.identity.path, monospaced: true)
                PropertyRow(label: "Signed by", value: program.identity.signer.title)
                PropertyRow(label: "Signature", value: program.checksIdentity ? "Checked" : "Not checked", tint: program.checksIdentity ? Theme.textPrimary : Theme.warning)
            }
            PropertyRow(label: "Direction", value: rule.direction.title)
            PropertyRow(label: rule.remote.entries.count > 1 ? "Servers" : "Server",
                        value: rule.remote.entries.isEmpty ? rule.remote.title : rule.remote.entries.joined(separator: "\n"),
                        monospaced: !rule.remote.entries.isEmpty)
            PropertyRow(label: "Ports", value: rule.ports.description, monospaced: !rule.ports.isAny)
            PropertyRow(label: "Protocol", value: rule.transport?.title ?? "Any")
            if rule.owner != .anyone { PropertyRow(label: "Run by", value: rule.owner.title) }
            PropertyRow(label: "Priority", value: rule.priority.title)
            if let place = RuleMaintenance.precedence(app.state.rules).firstIndex(where: { $0.id == rule.id }) {
                PropertyRow(label: "Precedence", value: "\(place + 1) of \(app.state.rules.count)")
            }
            PropertyRow(label: "Lasts", value: RuleText.lifetime(rule.lifetime))
            PropertyRow(label: "State", value: rule.isEnabled ? (rule.needsReview ? "On, to review" : "On") : "Off")
        }
        InspectorCard(title: "History") {
            PropertyRow(label: "Origin", value: RuleText.origin(rule.origin))
            PropertyRow(label: "Made", value: rule.created.formatted(date: .abbreviated, time: .shortened))
            if rule.modified > rule.created.addingTimeInterval(1) {
                PropertyRow(label: "Changed", value: rule.modified.formatted(date: .abbreviated, time: .shortened))
            }
            PropertyRow(label: "Last used", value: rule.lastUsed?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
            PropertyRow(label: "Uses", value: "\(rule.useCount)")
        }
        if !rule.notes.isEmpty {
            InspectorCard(title: "Notes") {
                Text(rule.notes).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The blocklist entries that denied what's chosen: each can be turned off, or allowed for the app alone.
private struct BlocklistCard: View {
    let app: AppModel
    let entries: [String]
    let identity: ProcessIdentity?

    var body: some View {
        InspectorCard(title: "Denied by blocklists") {
            ForEach(entries.prefix(5), id: \.self) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: SidebarSymbols.blocklist).foregroundStyle(Theme.denied)
                        Text(entry).font(.code(12)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    if let identity, !identity.isUnknown {
                        BarButton(title: "Allow for \(identity.displayName) Only", help: "A high-priority rule lets this app through; the list still denies the rest") {
                            app.actions.allowListed(entry, for: identity)
                        }
                    }
                    HStack(spacing: 6) {
                        BarButton(title: "Turn Off Entry", help: "The entry stops denying anything, in every list") {
                            app.actions.turnOffListed(entry)
                        }
                        BarButton(title: "Show in Blocklist", help: "The list that has the entry, searched for it") {
                            app.actions.showInBlocklist(entry)
                        }
                    }
                }
            }
            if entries.count > 5 {
                Text("and \(entries.count - 5) more").font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
            }
            Button("Show Blocklists") { app.monitor.sidebar = .blocklists }
                .buttonStyle(.link)
                .font(.gd(11.5))
        }
    }
}

/// Beside the groups, blocklists, profiles and networks: how things stand.
private struct OrganizeInspector: View {
    let app: AppModel

    var body: some View {
        let state = app.state
        let library = state.library
        InspectorCard(title: "Profile") {
            PropertyRow(label: "On", value: state.activeProfile?.name ?? "None")
            PropertyRow(label: "Mode", value: state.mode.title)
            PropertyRow(label: "Network", value: library.currentNetwork?.name ?? "Not known")
            PropertyRow(label: "New networks", value: NetworkText.unknown(state.settings.unknownNetwork, library: library))
        }
        InspectorCard(title: "Blocklists") {
            let on = library.blocklists.filter(\.isEnabled)
            PropertyRow(label: "Lists on", value: "\(on.count) of \(library.blocklists.count)")
            PropertyRow(label: "Entries", value: on.reduce(0) { $0 + $1.entryCount }.formatted())
            PropertyRow(label: "Turned off", value: library.disabledEntries.count.formatted())
            let failing = library.blocklists.filter { $0.subscription?.lastError != nil }.count
            if failing > 0 { PropertyRow(label: "Failing", value: "\(failing)", tint: Theme.danger) }
        }
        InspectorCard(title: "Rule groups") {
            PropertyRow(label: "Groups", value: "\(library.groups.count)")
            PropertyRow(label: "Subscribed", value: "\(library.groups.filter(\.isRemote).count)")
            PropertyRow(label: "Off", value: "\(library.groups.filter { !$0.isEnabled }.count)")
        }
        InspectorCard(title: "Which rule decides") {
            Text("A blocklist entry counts as a deny rule for every app, of normal priority. A rule for an exact host, a high-priority rule, or an app’s own rule for the domain still decides before it. Rules in a profile apply only while it’s on; rules in a group, only while the group is on.")
                .font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Words about networks.
enum NetworkText {
    static func unknown(_ action: UnknownNetworkAction, library: RuleLibrary) -> String {
        switch action {
        case .nothing: "Do nothing"
        case .ask: "Ask"
        case let .activate(id): id.flatMap { library.profile($0)?.name }.map { "Turn on \($0)" } ?? "Turn profiles off"
        }
    }
}

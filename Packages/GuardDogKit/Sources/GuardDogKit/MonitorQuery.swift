import Foundation

// MARK: - Searching

/// What's typed in the Monitor's search field, read as terms: plain words match anything, and a word with a scope
/// matches one thing — `app:mail`, `host:example.com`, `ip:192.0.2.0/24`, `port:443` or `port:8000-8100`,
/// `country:fr` or `country:france`, `org:cloudflare` or `org:as13335`. A value with spaces goes in quotes
/// (`app:"Visual Studio Code"`), and a term starting with `-` leaves out what it matches. Every term must match.
public struct SearchQuery: Hashable, Sendable {
    public enum Scope: String, CaseIterable, Sendable {
        case any, app, host, ip, port, country, city, org

        public var title: String {
            switch self {
            case .any: "Anything"
            case .app: "App"
            case .host: "Host"
            case .ip: "IP Address"
            case .port: "Port"
            case .country: "Country"
            case .city: "City"
            case .org: "Organization"
            }
        }
    }

    public struct Term: Hashable, Sendable {
        public var scope: Scope
        /// Lower case.
        public var value: String
        public var excluded: Bool

        public init(scope: Scope, value: String, excluded: Bool = false) {
            self.scope = scope
            self.value = value.lowercased()
            self.excluded = excluded
        }
    }

    public var terms: [Term]

    public init(terms: [Term]) {
        self.terms = terms
    }

    public init(_ text: String) {
        terms = Self.words(text).compactMap { word in
            var word = word
            var excluded = false
            if word.hasPrefix("-"), word.count > 1 {
                excluded = true
                word.removeFirst()
            }
            if let colon = word.firstIndex(of: ":"), let scope = Scope(rawValue: word[..<colon].lowercased()), scope != .any {
                let value = String(word[word.index(after: colon)...])
                return value.isEmpty ? nil : Term(scope: scope, value: value, excluded: excluded)
            }
            return Term(scope: .any, value: word, excluded: excluded)
        }
    }

    public var isEmpty: Bool { terms.isEmpty }

    /// Splits on spaces outside quotes, and drops the quotes.
    private static func words(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quoted = false
        for character in text {
            if character == "\"" {
                quoted.toggle()
            } else if character.isWhitespace, !quoted {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// Whether a host (and its app) matches every term.
    public func matches(_ host: HostSummary, app: ProcessIdentity?) -> Bool {
        terms.allSatisfy { term in Self.matches(term, host, app) != term.excluded }
    }

    private static func matches(_ term: Term, _ host: HostSummary, _ app: ProcessIdentity?) -> Bool {
        let value = term.value
        switch term.scope {
        case .any:
            return [Scope.app, .host, .ip, .port, .country, .city, .org].contains { matches(Term(scope: $0, value: value), host, app) }
        case .app:
            guard let app else { return host.viaNames.contains { $0.lowercased().contains(value) } }
            return app.displayName.lowercased().contains(value) || app.path.lowercased().contains(value)
                || (app.signingID?.lowercased().contains(value) ?? false) || host.viaNames.contains { $0.lowercased().contains(value) }
        case .host:
            return host.name.lowercased().contains(value) || DomainName.unicode(host.name).lowercased().contains(value)
        case .ip:
            if value.contains("/"), let pattern = AddressPattern(value) {
                return host.addresses.contains { IPAddress($0).map(pattern.contains) ?? false }
            }
            return host.addresses.contains { $0.lowercased().contains(value) }
        case .port:
            let parts = value.split(separator: "-").compactMap { UInt16($0) }
            if parts.count == 2 { return host.ports.contains { (parts[0]...max(parts[0], parts[1])).contains($0) } }
            if parts.count == 1, !value.contains("-") { return host.ports.contains(parts[0]) }
            return false
        case .country:
            guard let code = host.geo?.country else { return false }
            if value.count == 2 { return code.lowercased() == value }
            return Countries.name(code).lowercased().contains(value) || Countries.name(code, locale: Locale(identifier: "en")).lowercased().contains(value)
        case .city:
            // The town or city (or its region): "city:frankfurt", "city:\"new york\"", "city:hesse".
            guard let place = host.geo?.place else { return false }
            return place.city.lowercased().contains(value) || (place.region?.lowercased().contains(value) ?? false)
        case .org:
            guard let geo = host.geo else { return false }
            if value.hasPrefix("as"), let number = UInt32(value.dropFirst(2)) { return geo.asn == number }
            return geo.organization?.lowercased().contains(value) ?? false
        }
    }
}

// MARK: - Filtering

/// Which connections the Monitor's filter bar lets through, by what was decided about them.
public enum VerdictFilter: String, CaseIterable, Sendable {
    case all, allowed, denied, toReview
    /// Connections a rule plays a sound or shows a notification for.
    case told

    public var title: String {
        switch self {
        case .all: "Any Verdict"
        case .allowed: "Allowed"
        case .denied: "Denied"
        case .toReview: "To Review"
        case .told: "Sound or Notification"
        }
    }
}

/// The Monitor's filter bar, and the search field: which hosts the list, the map and the log show.
public struct MonitorFilter: Hashable, Sendable {
    public var search: SearchQuery
    /// Nil: both ways.
    public var direction: FlowDirection?
    public var verdict: VerdictFilter
    public var showLocalNetwork: Bool
    /// Connections made by other people's processes, when several people are logged in.
    public var showOtherUsers: Bool
    /// The user whose connections are this person's own.
    public var currentUser: UInt32?
    /// Connections network extensions made (VPN, proxy and filter providers), which mostly carry other apps' traffic
    /// again; `networkExtensions` are those apps' keys.
    public var showNetworkExtensions: Bool
    public var networkExtensions: Set<String>

    public init(search: SearchQuery = SearchQuery(""), direction: FlowDirection? = nil, verdict: VerdictFilter = .all,
                showLocalNetwork: Bool = true, showOtherUsers: Bool = true, currentUser: UInt32? = nil,
                showNetworkExtensions: Bool = true, networkExtensions: Set<String> = []) {
        self.search = search
        self.direction = direction
        self.verdict = verdict
        self.showLocalNetwork = showLocalNetwork
        self.showOtherUsers = showOtherUsers
        self.currentUser = currentUser
        self.showNetworkExtensions = showNetworkExtensions
        self.networkExtensions = networkExtensions
    }

    /// Whether anything is filtered out besides the search.
    public var isNarrowed: Bool {
        direction != nil || verdict != .all || !showLocalNetwork || !showOtherUsers || !showNetworkExtensions
    }

    /// The hosts that pass. `needsReview` says whether a rule is listed under To Review; `tells`, whether a rule plays a
    /// sound or shows a notification for a host's connections.
    public func apply(_ hosts: [HostSummary], identities: [String: ProcessIdentity],
                      needsReview: (UUID) -> Bool = { _ in false }, tells: (HostSummary) -> Bool = { _ in false }) -> [HostSummary] {
        hosts.filter { host in
            if let direction, host.direction != direction { return false }
            if !showLocalNetwork, host.group == .localNetwork { return false }
            if !showOtherUsers, let currentUser, !host.userIDs.isEmpty, !host.userIDs.contains(currentUser) { return false }
            if !showNetworkExtensions, networkExtensions.contains(host.app) { return false }
            switch verdict {
            case .all: break
            case .allowed: if host.verdicts.allowed == 0 { return false }
            case .denied: if host.verdicts.denied == 0 { return false }
            case .toReview: if !host.verdicts.ruleIDs.contains(where: needsReview) { return false }
            case .told: if !tells(host) { return false }
            }
            return search.isEmpty || search.matches(host, app: identities[host.app])
        }
    }
}

// MARK: - Grouping

/// Hosts an app's list keeps apart from the others.
public enum TrafficGroup: String, Hashable, Sendable, Codable {
    /// Connections other computers made to this Mac.
    case incoming
    /// Connections to devices on the local network.
    case localNetwork

    public var title: String {
        switch self {
        case .incoming: "Incoming"
        case .localNetwork: "Local Network"
        }
    }
}

/// How the Monitor's list is arranged.
public enum TrafficGrouping: String, CaseIterable, Hashable, Sendable {
    /// App ▸ domain ▸ host, with incoming and local network connections apart under each app.
    case app
    /// Domain ▸ app ▸ host.
    case domain
    /// Country ▸ app ▸ domain ▸ host.
    case country

    public var title: String {
        switch self {
        case .app: "App"
        case .domain: "Domain"
        case .country: "Country"
        }
    }
}

/// What a row of the list (or a country on the map) stands for: some of the hosts. A host is in a scope when it
/// matches every part that's set.
public struct TrafficScope: Hashable, Sendable, Codable {
    /// The app's key.
    public var app: String?
    /// The host's id (`HostSummary.id`).
    public var host: String?
    public var domain: String?
    /// A country's code, or "" for hosts with no known location.
    public var country: String?
    public var group: TrafficGroup?

    public init(app: String? = nil, host: String? = nil, domain: String? = nil, country: String? = nil, group: TrafficGroup? = nil) {
        self.app = app
        self.host = host
        self.domain = domain
        self.country = country
        self.group = group
    }

    public static func app(_ key: String) -> TrafficScope { TrafficScope(app: key) }
    public static func host(app: String, host: String) -> TrafficScope { TrafficScope(app: app, host: host) }
    public static func domain(_ domain: String, app: String? = nil) -> TrafficScope { TrafficScope(app: app, domain: domain) }
    public static func country(_ code: String) -> TrafficScope { TrafficScope(country: code) }

    public func contains(_ host: HostSummary) -> Bool {
        if let app, host.app != app { return false }
        if let id = self.host, host.id != id { return false }
        if let domain, host.domain != domain { return false }
        if let country, (host.geo?.country ?? "") != country { return false }
        if let group, host.group != group { return false }
        return true
    }

    /// Just one app, or one of its hosts.
    public var isSingleApp: Bool { app != nil && domain == nil && country == nil && group == nil && host == nil }

    /// The history's way of saying the same, given the hosts it covers.
    public func historyScope(_ hosts: [HostSummary]) -> HistoryScope {
        if isSingleApp, let app { return HistoryScope(apps: [app]) }
        return HistoryScope(hosts: hosts.filter(contains).map(\.key))
    }
}

extension Array where Element == TrafficScope {
    /// The history's way of saying what any of the scopes covers (several rows chosen at once), given the hosts listed:
    /// the apps chosen whole, and the other hosts the rest cover.
    public func historyScope(_ hosts: [HostSummary]) -> HistoryScope {
        var apps: [String] = []
        for scope in self where scope.isSingleApp {
            if let app = scope.app, !apps.contains(app) { apps.append(app) }
        }
        let parts = filter { !$0.isSingleApp }
        let keys = parts.isEmpty ? [] : hosts.filter { host in !apps.contains(host.app) && parts.contains { $0.contains(host) } }.map(\.key)
        return HistoryScope(apps: apps, hosts: keys)
    }
}

/// A row of the Monitor's list: an app, a domain, a country, a group or a host, with its traffic summed up.
public struct TrafficNode: Identifiable, Sendable, Equatable {
    public enum Kind: Equatable, Sendable {
        case app(String)
        /// macOS's own background programs, together: its children are their rows. Its scope is no app's, and covers
        /// nothing it could make a rule for: what it stands for is its programs' scopes (`scopes`).
        case macOS
        case domain(String)
        case country(String)
        case group(TrafficGroup)
        case host(HostSummary)
    }

    /// Unique in the tree, and the same from one refresh to the next.
    public var id: String
    public var kind: Kind
    public var scope: TrafficScope
    public var children: [TrafficNode]
    public var hostCount: Int
    public var verdicts: VerdictTally
    public var openConnections: Int
    public var totalConnections: Int
    public var sent: UInt64
    public var received: UInt64
    public var firstSeen: Date
    public var lastActivity: Date
    /// The country every host below is in, when they share one.
    public var country: String?

    public var host: HostSummary? { if case let .host(host) = kind { host } else { nil } }

    /// Whether it's the row of macOS's background programs.
    public var isMacOS: Bool { kind == .macOS }

    /// What choosing the row chooses: its scope, or for macOS's row, each of its programs'.
    public var scopes: [TrafficScope] { isMacOS ? children.map(\.scope) : [scope] }

    /// The nodes below, at every depth, and this one.
    public func flattened() -> [TrafficNode] {
        [self] + children.flatMap { $0.flattened() }
    }
}

/// Arranges hosts into the Monitor's list.
public enum TrafficTree {
    /// The id of the row macOS's background programs are listed under, and its name.
    public static let macOSID = "m:macOS"
    public static let macOSTitle = "macOS"

    /// The list's rows. Arranged by app, the apps in `macOS` (macOS's own background programs, by their keys) are listed
    /// under one row of their own, which sums them up and sorts among the apps as "macOS"; `names` gives apps' names.
    public static func build(_ hosts: [HostSummary], grouping: TrafficGrouping, order: TrafficOrder, macOS: Set<String> = [],
                             names: (String) -> String) -> [TrafficNode] {
        let nodes: [TrafficNode]
        switch grouping {
        case .app:
            nodes = underMacOS(byApp(hosts, parent: "", base: TrafficScope()), hosts: hosts, services: macOS)
        case .domain:
            nodes = Dictionary(grouping: hosts, by: \.domain).map { domain, hosts in
                let id = "d:" + domain
                let scope = TrafficScope.domain(domain)
                let apps = Dictionary(grouping: hosts, by: \.app).map { app, hosts in
                    var appScope = scope
                    appScope.app = app
                    return node(id + "/a:" + app, .app(app), appScope, hosts.map(hostNode), hosts)
                }
                return node(id, .domain(domain), scope, apps, hosts)
            }
        case .country:
            nodes = Dictionary(grouping: hosts) { $0.geo?.country ?? "" }.map { country, hosts in
                let id = "c:" + country
                let scope = TrafficScope.country(country)
                return node(id, .country(country), scope, byApp(hosts, parent: id + "/", base: scope), hosts)
            }
        }
        return sorted(nodes, order, names)
    }

    /// App ▸ domain ▸ host, with incoming connections and the local network apart. A domain with one host is shown as
    /// that host.
    private static func byApp(_ hosts: [HostSummary], parent: String, base: TrafficScope) -> [TrafficNode] {
        Dictionary(grouping: hosts, by: \.app).map { app, hosts in
            let id = parent + "a:" + app
            var scope = base
            scope.app = app
            var children: [TrafficNode] = []
            let grouped = Dictionary(grouping: hosts) { $0.group }
            for (group, hosts) in grouped {
                if let group {
                    var groupScope = scope
                    groupScope.group = group
                    children.append(node(id + "/g:" + group.rawValue, .group(group), groupScope, hosts.map(hostNode), hosts))
                } else {
                    children += byDomain(hosts, parent: id + "/", base: scope)
                }
            }
            return node(id, .app(app), scope, children, hosts)
        }
    }

    /// The apps' rows, macOS's background programs' under a row of their own (none when none of them is listed).
    private static func underMacOS(_ apps: [TrafficNode], hosts: [HostSummary], services: Set<String>) -> [TrafficNode] {
        guard !services.isEmpty else { return apps }
        var others: [TrafficNode] = [], members: [TrafficNode] = []
        for app in apps {
            if case let .app(key) = app.kind, services.contains(key) { members.append(app) } else { others.append(app) }
        }
        guard !members.isEmpty else { return apps }
        return others + [node(macOSID, .macOS, TrafficScope(), members, hosts.filter { services.contains($0.app) })]
    }

    private static func byDomain(_ hosts: [HostSummary], parent: String, base: TrafficScope) -> [TrafficNode] {
        Dictionary(grouping: hosts, by: \.domain).map { domain, hosts in
            if hosts.count == 1 { return hostNode(hosts[0]) }
            var scope = base
            scope.domain = domain
            return node(parent + "d:" + domain, .domain(domain), scope, hosts.map(hostNode), hosts)
        }
    }

    private static func hostNode(_ host: HostSummary) -> TrafficNode {
        node("h:" + host.id, .host(host), TrafficScope.host(app: host.app, host: host.id), [], [host])
    }

    private static func node(_ id: String, _ kind: TrafficNode.Kind, _ scope: TrafficScope, _ children: [TrafficNode],
                             _ hosts: [HostSummary]) -> TrafficNode {
        var verdicts = VerdictTally()
        var rules = Set<UUID>()
        var entries = Set<String>()
        for host in hosts {
            verdicts.allowed += host.verdicts.allowed
            verdicts.denied += host.verdicts.denied
            verdicts.waiting += host.verdicts.waiting
            for rule in host.verdicts.ruleIDs where rules.insert(rule).inserted { verdicts.ruleIDs.append(rule) }
            for entry in host.verdicts.entries where entries.insert(entry).inserted { verdicts.entries.append(entry) }
        }
        let countries = Set(hosts.map { $0.geo?.country ?? "" })
        return TrafficNode(id: id, kind: kind, scope: scope, children: children, hostCount: hosts.count, verdicts: verdicts,
                           openConnections: hosts.reduce(0) { $0 + $1.openConnections },
                           totalConnections: hosts.reduce(0) { $0 + $1.totalConnections },
                           sent: hosts.reduce(0) { $0 + $1.sent }, received: hosts.reduce(0) { $0 + $1.received },
                           firstSeen: hosts.map(\.firstSeen).min() ?? .distantPast,
                           lastActivity: hosts.map(\.lastActivity).max() ?? .distantPast,
                           country: countries.count == 1 ? countries.first.flatMap { $0.isEmpty ? nil : $0 } : nil)
    }

    /// Orders the nodes at every depth; `names` gives apps' names.
    private static func sorted(_ nodes: [TrafficNode], _ order: TrafficOrder, _ names: (String) -> String) -> [TrafficNode] {
        // Each node's name once, rather than twice at every comparison (an app's is read from its program's path).
        nodes.map { node in
            var node = node
            node.children = sorted(node.children, order, names)
            return (node: node, name: sortName(node, names))
        }.sorted { first, second in
            let a = first.node, b = second.node
            // Groups go after the app's domains and hosts.
            let aGroup = if case .group = a.kind { true } else { false }
            let bGroup = if case .group = b.kind { true } else { false }
            if aGroup != bGroup { return bGroup }
            switch order {
            case .traffic where a.sent + a.received != b.sent + b.received: return a.sent + a.received > b.sent + b.received
            case .connections where a.totalConnections != b.totalConnections: return a.totalConnections > b.totalConnections
            case .lastActivity where a.lastActivity != b.lastActivity: return a.lastActivity > b.lastActivity
            case .denials where a.verdicts.denied != b.verdicts.denied: return a.verdicts.denied > b.verdicts.denied
            default: return TrafficLedger.byName(first.name, second.name, a.id, b.id)
            }
        }.map(\.node)
    }

    private static func sortName(_ node: TrafficNode, _ names: (String) -> String) -> String {
        switch node.kind {
        case let .app(key): names(key)
        case .macOS: macOSTitle
        case let .domain(domain): domain
        case let .country(code): code.isEmpty ? "\u{10FFFF}" : Countries.name(code)
        case let .group(group): group.title
        case let .host(host): host.name
        }
    }
}

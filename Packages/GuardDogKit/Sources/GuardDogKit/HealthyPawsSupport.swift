import Foundation

// What GuardDog works out for HealthyPaws, PuggleSoft's malware scanner, while the two work together: which blocklists
// list places that attack people, which program is worth having checked and how often, what a program has been doing,
// and the rules that cut one off.

public extension CatalogEntry {
    /// The categories of the lists of places that attack people. Reaching one says something about a program; reaching an
    /// address on a list of ads says nothing.
    static let threatCategories: Set<String> = ["Malware & Phishing", "Scams", "Threat Addresses"]

    var isThreat: Bool { Self.threatCategories.contains(category) }
}

public enum ThreatLists {
    /// Of these blocklists, those that are on and came from the catalog's lists of places that attack people.
    public static func ids(of lists: [Blocklist], catalog: [CatalogEntry]) -> Set<UUID> {
        let threats = Set(catalog.filter(\.isThreat).map(\.id))
        return Set(lists.filter { $0.isEnabled && $0.catalogID.map(threats.contains) == true }.map(\.id))
    }
}

public extension ProcessIdentity {
    /// Where HealthyPaws finds it: the app it belongs to, else the program itself.
    var checkPath: String { appPath ?? path }

    /// Whether it's the program at `path`, or one inside the app or folder there.
    func isWithin(_ path: String) -> Bool {
        guard !path.isEmpty, !self.path.isEmpty else { return false }
        return self.path == path || appPath == path || self.path.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    }
}

public enum SuspectProgram {
    /// The program to have checked after a connection was stopped: the process that connected for the app when one did,
    /// else the app. Never part of macOS, which macOS keeps to itself, nor one of the apps signed by `ownTeam`.
    public static func of(app: ProcessIdentity, via: ProcessIdentity?, ownTeam: String) -> ProcessIdentity? {
        [via, app].compactMap { $0 }.first { $0.signer != .apple && $0.teamID != ownTeam && !$0.path.isEmpty }
    }
}

/// How often GuardDog sends HealthyPaws the same program: once a day, or once an hour for each place it tries while
/// HealthyPaws has asked GuardDog to watch it.
public struct CheckPacing: Sendable {
    public static let day: TimeInterval = 24 * 60 * 60
    public static let hour: TimeInterval = 60 * 60

    private var sent: [String: Date] = [:]

    public init() {}

    /// Whether to send it now; if so, it's counted as sent.
    public mutating func take(program: String, host: String, isWatched: Bool, now: Date) -> Bool {
        let key = isWatched ? program + "\n" + host : program
        if let last = sent[key], now.timeIntervalSince(last) < (isWatched ? Self.hour : Self.day) { return false }
        sent[key] = now
        if sent.count > 1_000 { sent = sent.filter { now.timeIntervalSince($0.value) < Self.day } }
        return true
    }
}

/// What GuardDog keeps for HealthyPaws between runs: the programs it was asked to watch, and which app each program it
/// sent was connecting for, so a rule can cut that off too.
public struct HealthyPawsMemory: Codable, Equatable, Sendable {
    public struct Route: Codable, Equatable, Sendable {
        public var app: ProcessIdentity
        public var via: ProcessIdentity
    }

    private static let most = 100

    /// The path watched, and until when.
    public private(set) var watched: [String: Date] = [:]
    public private(set) var routes: [Route] = []

    public init() {}

    public mutating func watch(_ path: String, until: Date, now: Date) {
        watched = watched.filter { $0.value > now }
        guard until > now, !path.isEmpty, watched.count < Self.most else { return }
        watched[path] = min(until, now.addingTimeInterval(7 * CheckPacing.day))
    }

    public func isWatching(_ identity: ProcessIdentity, now: Date) -> Bool {
        watched.contains { $0.value > now && identity.isWithin($0.key) }
    }

    /// `via` connected for `app`.
    public mutating func remember(_ via: ProcessIdentity, for app: ProcessIdentity) {
        guard via.key != app.key else { return }
        routes.removeAll { $0.app.location == app.location && $0.via.location == via.location }
        routes.append(Route(app: app, via: via))
        if routes.count > Self.most { routes.removeFirst(routes.count - Self.most) }
    }
}

/// What a program has done on the network, from the history.
public struct ProgramActivity: Equatable, Sendable {
    public struct Destination: Equatable, Sendable {
        public var host: String
        public var lastSeen: Date
        public var connections: Int
    }

    /// When GuardDog first saw it connect; nil when it never has.
    public var firstSeen: Date?
    /// Where it connected to, the latest first.
    public var destinations: [Destination]

    public init(path: String, hosts: [HistoryHost], limit: Int = 50) {
        let own = hosts.filter { $0.app.isWithin(path) }
        firstSeen = own.map(\.firstSeen).min()
        let byName = Dictionary(grouping: own.filter { $0.key.direction == .outgoing }, by: \.key.name)
        destinations = byName.map { name, hosts in
            Destination(host: name, lastSeen: hosts.map(\.lastActivity).max() ?? .distantPast,
                        connections: hosts.reduce(0) { $0 + $1.counts.connections })
        }
        .sorted { $0.lastSeen > $1.lastSeen || ($0.lastSeen == $1.lastSeen && $0.host < $1.host) }
        .prefix(limit).map { $0 }
    }
}

public enum CutOffRules {
    /// The rules that deny the program at `path` every connection, both ways. They go by where it is rather than by its
    /// signature, so it stays cut off when its code changes. `identities` are those GuardDog has seen there; `routes`,
    /// the apps it has seen it connect for; `executable`, the program's own file, for one GuardDog has never seen.
    public static func rules(for path: String, executable: String, identities: [ProcessIdentity],
                             routes: [HealthyPawsMemory.Route], notes: String) -> [Rule] {
        let unseen = ProcessIdentity(signingID: nil, teamID: nil, signer: .unchecked, path: executable, cdhash: nil)
        var programs = (identities.filter { $0.isWithin(path) } + [unseen]).map { ProgramMatch(identity: $0, checksIdentity: false) }
        programs += routes.filter { $0.via.isWithin(path) }.map { ProgramMatch(identity: $0.app, via: $0.via, checksIdentity: false) }
        var seen: Set<[String]> = []
        return programs.filter { seen.insert([$0.identity.location, $0.via?.location ?? ""]).inserted }.map { program in
            Rule(process: .program(program), direction: .both, action: .deny, priority: .high, notes: notes, origin: .user)
        }
    }
}

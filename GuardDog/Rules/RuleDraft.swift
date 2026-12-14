import Foundation
import GuardDogKit
import Observation

/// A rule being written or changed in the editor: its fields as the editor shows them, checked as they change, and
/// made into a rule when it's saved.
@Observable
@MainActor
final class RuleDraft {
    /// Which programs, as the editor's menu offers them.
    enum ProcessChoice: Hashable {
        case any, anySigned, macOS, macOSServices, simulator
        /// A program, by its key.
        case program(String)
    }

    /// What kind of remote, as the editor's menu offers them.
    enum RemoteKind: String, CaseIterable, Hashable {
        case any, hosts, domains, addresses, localNetwork, multicast, broadcast, bonjour

        var title: String {
            switch self {
            case .any: "Any server"
            case .hosts: "Hosts"
            case .domains: "Domains"
            case .addresses: "Addresses"
            case .localNetwork: "Local network"
            case .multicast: "Multicast"
            case .broadcast: "Broadcast"
            case .bonjour: "Bonjour"
            }
        }

        var hasEntries: Bool { self == .hosts || self == .domains || self == .addresses }

        var prompt: String {
            switch self {
            case .hosts: "www.example.com, api.example.com"
            case .domains: "example.com"
            case .addresses: "192.0.2.10, 198.51.100.0/24, 2001:db8::/32"
            default: ""
            }
        }
    }

    /// How long the rule lasts, as the editor offers it.
    enum LifetimeChoice: Hashable {
        case forever
        /// As it was: a temporary rule being changed keeps its time.
        case unchanged
        case oneMinute, fiveMinutes, oneHour, oneDay

        var title: String {
            switch self {
            case .forever: "Forever"
            case .unchanged: "As it is"
            case .oneMinute: "For 1 Minute"
            case .fiveMinutes: "For 5 Minutes"
            case .oneHour: "For 1 Hour"
            case .oneDay: "For 24 Hours"
            }
        }
    }

    let original: Rule?
    /// The programs the menu offers: the ones the Monitor has seen, and the rule's own.
    let programs: [ProcessIdentity]
    /// What the menu calls each program, by key: its name, told apart from others of the same name
    /// (`ProcessIdentity.menuTitles`).
    let programTitles: [String: String]
    /// The processes seen connecting for each program, by its key.
    let vias: [String: [ProcessIdentity]]

    var action: RuleAction
    /// Which connections a notification or sound rule tells about, and the sound it plays (nil: the standard one).
    var noticeScope: NoticeScope
    var sound: String?
    /// Whose programs the rule is about.
    var owner: RuleOwner
    /// The owners the menu offers: everyone, macOS, the person using GuardDog, and the rule's own.
    let owners: [RuleOwner]
    var process: ProcessChoice
    /// The process connecting for the program, by its key; nil for any.
    var via: String?
    var checksIdentity: Bool
    /// How the rule knew the process it connects through, kept while that process stays the same: a rule read from
    /// another firewall's file can know it by its path while the app is known by its signature.
    let viaChecksIdentity: Bool?
    /// The process the rule connected through as it was, by its key.
    private let originalVia: String?
    var direction: DirectionMatch
    var remoteKind: RemoteKind
    var entries: String
    var ports: String
    var transport: TransportProtocol?
    var priority: RulePriority
    var lifetime: LifetimeChoice
    var isEnabled: Bool
    var needsReview: Bool
    var notes: String
    /// The group the rule is filed in, and the profile it applies in (nil: every profile).
    var groupID: UUID?
    var profileID: UUID?
    /// The groups a rule can be filed in (the person's own), and the profiles.
    let groups: [RuleGroup]
    let profiles: [Profile]
    /// The group the rule came in, when it isn't one of the person's own: it stays there.
    let fixedGroup: RuleGroup?

    /// A new rule (shaped like `template`, when one is given), or a change to `rule`.
    init(rule: Rule?, template: Rule? = nil, programs known: [ProcessIdentity], vias: [String: [ProcessIdentity]],
         library: RuleLibrary = RuleLibrary()) {
        original = rule
        let base = rule ?? template ?? Rule(process: .any, action: .allow, origin: .user)
        groups = library.groups.filter { $0.kind == .local }
        profiles = library.profiles
        groupID = base.groupID
        profileID = base.profileID
        fixedGroup = library.group(base.groupID).flatMap { $0.kind == .local ? nil : $0 }
        var programs = known
        if case let .program(program) = base.process, !programs.contains(where: { $0.key == program.identity.key }) {
            programs.append(program.identity)
        }
        let titles = ProcessIdentity.menuTitles(programs)
        programTitles = titles
        self.programs = programs.sorted {
            (titles[$0.key] ?? $0.displayName).localizedStandardCompare(titles[$1.key] ?? $1.displayName) == .orderedAscending
        }
        var vias = vias
        if case let .program(program) = base.process, let via = program.via, !(vias[program.identity.key] ?? []).contains(where: { $0.key == via.key }) {
            vias[program.identity.key, default: []].append(via)
        }
        self.vias = vias
        action = base.action
        noticeScope = base.noticeScope
        sound = base.sound
        owner = base.owner
        var owners: [RuleOwner] = [.anyone, .system, .user(UInt32(getuid()))]
        if !owners.contains(base.owner) { owners.append(base.owner) }
        self.owners = owners
        switch base.process {
        case .any: process = .any
        case .anySigned: process = .anySigned
        case .macOS: process = .macOS
        case .macOSServices: process = .macOSServices
        case .simulator: process = .simulator
        case let .program(program): process = .program(program.identity.key)
        }
        via = base.process.program?.via?.key
        checksIdentity = base.process.program?.checksIdentity ?? true
        viaChecksIdentity = base.process.program?.viaChecksIdentity
        originalVia = base.process.program?.via?.key
        direction = base.direction
        switch base.remote {
        case .any: remoteKind = .any
        case .hosts: remoteKind = .hosts
        case .domains: remoteKind = .domains
        case .addresses: remoteKind = .addresses
        case .localNetwork: remoteKind = .localNetwork
        case .multicast: remoteKind = .multicast
        case .broadcast: remoteKind = .broadcast
        case .bonjour: remoteKind = .bonjour
        }
        entries = base.remote.entries.joined(separator: ", ")
        ports = base.ports.isAny ? "" : base.ports.description
        transport = base.transport
        priority = base.priority
        lifetime = rule.map { $0.lifetime.isTemporary ? .unchanged : .forever } ?? .forever
        isEnabled = base.isEnabled
        needsReview = rule?.needsReview ?? false
        notes = base.notes
    }

    var isNew: Bool { original == nil }

    var program: ProcessIdentity? {
        guard case let .program(key) = process else { return nil }
        return programs.first { $0.key == key }
    }

    /// The processes the menu offers for connecting through.
    var viaChoices: [ProcessIdentity] {
        guard case let .program(key) = process else { return [] }
        return vias[key] ?? []
    }

    /// The entries of a list, one by one.
    var entryList: [String] {
        entries.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == " " }).map { String($0) }.filter { !$0.isEmpty }
    }

    /// What's wrong with the draft, if anything: nil when it can be saved.
    var problem: String? {
        do {
            _ = try makeRule()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// What the rule will say, or what's wrong.
    var preview: String {
        (try? makeRule().sentence) ?? problem ?? ""
    }

    /// The rule as drafted.
    func makeRule(now: Date = Date()) throws -> Rule {
        let processMatch: ProcessMatch
        switch process {
        case .any: processMatch = .any
        case .anySigned: processMatch = .anySigned
        case .macOS: processMatch = .macOS
        case .macOSServices: processMatch = .macOSServices
        case .simulator: processMatch = .simulator
        case .program:
            guard let program else { throw FilterCoreError.invalidRule("Choose the app the rule is about.") }
            let throughProcess = via.flatMap { key in viaChoices.first { $0.key == key } }
            let keepsVia = throughProcess != nil && throughProcess?.key == originalVia
            processMatch = .program(ProgramMatch(identity: program, via: throughProcess, checksIdentity: checksIdentity,
                                                 viaChecksIdentity: keepsVia ? viaChecksIdentity : nil))
        }
        let list = entryList
        let remote: RemoteMatch
        switch remoteKind {
        case .any: remote = .any
        case .hosts, .domains:
            guard !list.isEmpty else { throw FilterCoreError.invalidRule(remoteKind == .hosts ? "Name at least one host." : "Name at least one domain.") }
            let names = list.map(HostName.normalized)
            if let bad = names.first(where: { !Self.isHostName($0) }) {
                throw FilterCoreError.invalidRule("“\(bad)” isn’t a host name.")
            }
            remote = remoteKind == .hosts ? .hosts(names) : .domains(names)
        case .addresses:
            guard !list.isEmpty else { throw FilterCoreError.invalidRule("Name at least one address.") }
            if let bad = list.first(where: { AddressPattern($0) == nil }) {
                throw FilterCoreError.invalidRule("“\(bad)” isn’t an address, a range or a network.")
            }
            remote = .addresses(list)
        case .localNetwork: remote = .localNetwork
        case .multicast: remote = .multicast
        case .broadcast: remote = .broadcast
        case .bonjour: remote = .bonjour
        }
        guard let portSet = PortSet(parsing: ports) else {
            throw FilterCoreError.invalidRule("“\(ports)” isn’t a list of ports: write them like 80, 443, 8000-8100.")
        }
        let ruleLifetime: RuleLifetime = switch lifetime {
        case .forever: .forever
        case .unchanged: original?.lifetime ?? .forever
        case .oneMinute: .until(now.addingTimeInterval(60))
        case .fiveMinutes: .until(now.addingTimeInterval(5 * 60))
        case .oneHour: .until(now.addingTimeInterval(60 * 60))
        case .oneDay: .until(now.addingTimeInterval(24 * 60 * 60))
        }
        var rule = original ?? Rule(process: processMatch, action: action, origin: .user, created: now)
        rule.process = processMatch
        rule.action = action
        rule.noticeScope = noticeScope
        rule.sound = action == .playSound ? sound : nil
        rule.owner = owner
        rule.direction = direction
        rule.remote = remote
        rule.ports = portSet
        rule.transport = transport
        rule.priority = priority
        rule.lifetime = ruleLifetime
        rule.isEnabled = isEnabled
        rule.needsReview = needsReview
        rule.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.groupID = fixedGroup?.id ?? groupID
        rule.profileID = profileID
        return rule
    }

    /// Letters, digits, hyphens and dots, as names are written (an international name in its Punycode form, or in its
    /// own letters).
    static func isHostName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 253 && !name.hasPrefix("-") && !name.contains("..")
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_" }
    }
}

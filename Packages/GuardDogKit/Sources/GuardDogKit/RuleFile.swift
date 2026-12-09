import CryptoKit
import Foundation

// Rule files: GuardDog's own (.guarddogrules: every field of every rule), and the JSON rule-group format many
// firewalls for the Mac share (.lsrules), which GuardDog reads. The same reader reads a rule group subscribed to at an
// address, and a blocklist given as a rule group.

public enum RuleFileError: Error, LocalizedError, Equatable {
    case notJSON
    case noRules
    /// The file is another firewall's backup of everything it has, which is imported as a whole (`Migration`).
    case otherFirewallBackup

    public var errorDescription: String? {
        switch self {
        case .notJSON: "The file isn’t a rule file: it isn’t JSON with rules in it."
        case .noRules: "The file has no rules GuardDog can read."
        case .otherFirewallBackup:
            "The file is another firewall’s backup of everything it has, not a rule file: import it as a backup from another firewall instead."
        }
    }
}

/// What a rule file holds.
public struct RuleFile: Sendable, Equatable {
    public var name: String
    public var description: String
    public var rules: [Rule]
    /// Names and addresses the file denies for every process, beside its rules.
    public var deniedHosts: [String]
    public var deniedDomains: [String]
    public var deniedAddresses: [String]
    /// Rules that couldn't be read, with why.
    public var skipped: [String]

    public init(name: String = "", description: String = "", rules: [Rule] = [], deniedHosts: [String] = [], deniedDomains: [String] = [],
                deniedAddresses: [String] = [], skipped: [String] = []) {
        self.name = name
        self.description = description
        self.rules = rules
        self.deniedHosts = deniedHosts
        self.deniedDomains = deniedDomains
        self.deniedAddresses = deniedAddresses
        self.skipped = skipped
    }

    /// The file's name for the format GuardDog writes.
    public static let formatName = "guarddog-rules"
    public static let fileExtension = "guarddogrules"
    /// The JSON rule-group format GuardDog reads.
    public static let sharedFileExtension = "lsrules"

    // MARK: Reading

    /// Reads either format. Rules come with new identifiers, as rules of this Mac's; use counts start again.
    public static func read(_ data: Data, now: Date = Date()) throws -> RuleFile {
        guard let object = try? JSONSerialization.jsonObject(with: data), let top = object as? [String: Any] else { throw RuleFileError.notJSON }
        var file: RuleFile
        if top["format"] as? String == formatName {
            file = try readOwn(data, now: now)
        } else if Migration.isBackup(top) {
            throw RuleFileError.otherFirewallBackup
        } else {
            file = readShared(top, now: now)
        }
        file.deniedHosts = file.deniedHosts.map(HostName.normalized).filter(BlocklistParser.isName)
        file.deniedDomains = file.deniedDomains.map(HostName.normalized).filter(BlocklistParser.isName)
        file.deniedAddresses = file.deniedAddresses.filter { AddressPattern($0) != nil }
        guard !file.rules.isEmpty || !file.deniedHosts.isEmpty || !file.deniedDomains.isEmpty || !file.deniedAddresses.isEmpty else {
            throw RuleFileError.noRules
        }
        return file
    }

    private struct OwnFile: Codable {
        var format: String
        var version: Int
        var name: String?
        var description: String?
        var exported: Date?
        var rules: [Rule]
    }

    private static func readOwn(_ data: Data, now: Date) throws -> RuleFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let own = try decoder.decode(OwnFile.self, from: data)
        var rules: [Rule] = []
        var skipped: [String] = []
        for var rule in own.rules {
            switch rule.lifetime {
            case .forever: break
            case let .until(end) where end > now: break
            case .until:
                skipped.append("\(rule.sentence): it has ended.")
                continue
            case .untilQuit, .untilLogout, .untilRestart:
                skipped.append("\(rule.sentence): it lasted only while an app ran, someone was logged in or the Mac was on.")
                continue
            }
            rule.id = UUID()
            rule.useCount = 0
            rule.lastUsed = nil
            rule.created = now
            rule.modified = now
            if rule.origin == .factory || rule.origin == .subscription { rule.origin = .imported }
            rules.append(rule)
        }
        return RuleFile(name: own.name ?? "", description: own.description ?? "", rules: rules, skipped: skipped)
    }

    /// The shared JSON rule-group format: "rules" with "process", "via", "remote", "remote-hosts",
    /// "remote-domains", "remote-addresses", "ports", "protocol", "direction", "action", "priority", "disabled" and
    /// "notes", and the "denied-remote-hosts", "denied-remote-domains" and "denied-remote-addresses" lists.
    private static func readShared(_ top: [String: Any], now: Date) -> RuleFile {
        var file = RuleFile(name: top["name"] as? String ?? "", description: top["description"] as? String ?? "")
        file.deniedHosts = strings(top["denied-remote-hosts"])
        file.deniedDomains = strings(top["denied-remote-domains"])
        file.deniedAddresses = strings(top["denied-remote-addresses"])
        for (offset, item) in (top["rules"] as? [Any] ?? []).enumerated() {
            guard let entry = item as? [String: Any] else {
                file.skipped.append("Rule \(offset + 1) isn’t a rule.")
                continue
            }
            switch sharedRules(entry, now: now) {
            case let .success(rules): file.rules += rules
            case let .failure(reason): file.skipped.append("Rule \(offset + 1): \(reason.message)")
            }
        }
        return file
    }

    private struct Skip: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private static func sharedRules(_ entry: [String: Any], now: Date) -> Result<[Rule], Skip> {
        guard let processText = entry["process"] as? String, !processText.isEmpty else { return .failure(Skip("it names no process.")) }
        let process: ProcessMatch
        switch sharedProcess(processText, via: entry["via"] as? String, home: SharedProcessName.home(of: getuid())) {
        case let .success(match): process = match
        case let .failure(reason): return .failure(reason)
        }
        let action: RuleAction
        switch (entry["action"] as? String ?? "").lowercased() {
        case "allow": action = .allow
        case "deny": action = .deny
        case "ask": action = .ask
        default: return .failure(Skip("its action isn’t allow, deny or ask."))
        }
        let direction: DirectionMatch = switch (entry["direction"] as? String)?.lowercased() {
        case "incoming": .incoming
        case "both": .both
        default: .outgoing
        }
        let priority: RulePriority = (entry["priority"] as? String)?.lowercased() == "high" ? .high : .normal
        var ports = PortSet.any
        if let value = entry["ports"] {
            let text = (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
            guard let parsed = PortSet(parsing: text) else { return .failure(Skip("its ports “\(text)” can’t be read.")) }
            ports = parsed
        }
        var transport: TransportProtocol?
        if let value = entry["protocol"] {
            let text = ((value as? String) ?? (value as? NSNumber)?.stringValue ?? "").lowercased()
            switch text {
            case "", "any": transport = nil
            case "tcp", "6": transport = .tcp
            case "udp", "17": transport = .udp
            case "icmp", "icmpv6", "1", "58": transport = .icmp
            default: return .failure(Skip("its protocol “\(text)” isn’t TCP, UDP or ICMP."))
            }
        }
        var remotes: [RemoteMatch] = []
        let hosts = strings(entry["remote-hosts"]).map(HostName.normalized).filter { !$0.isEmpty }
        let domains = strings(entry["remote-domains"]).map(HostName.normalized).filter { !$0.isEmpty }
        let addresses = strings(entry["remote-addresses"])
        if !hosts.isEmpty { remotes.append(.hosts(hosts)) }
        if !domains.isEmpty { remotes.append(.domains(domains)) }
        if !addresses.isEmpty {
            if let bad = addresses.first(where: { AddressPattern($0) == nil }) { return .failure(Skip("“\(bad)” isn’t an address, a range or a network.")) }
            remotes.append(.addresses(addresses))
        }
        if let remote = entry["remote"] as? String {
            switch remote.lowercased() {
            case "any": remotes.append(.any)
            case "local-net": remotes.append(.localNetwork)
            case "multicast": remotes.append(.multicast)
            case "broadcast": remotes.append(.broadcast)
            case "bonjour": remotes.append(.bonjour)
            default: return .failure(Skip("“\(remote)” isn’t a kind of remote GuardDog has."))
            }
        }
        if remotes.isEmpty { remotes = [.any] }
        let notes = entry["notes"] as? String ?? ""
        let enabled = !(entry["disabled"] as? Bool ?? false)
        return .success(remotes.map { remote in
            Rule(process: process, direction: direction, remote: remote, ports: ports, transport: transport, action: action, priority: priority,
                 isEnabled: enabled, notes: notes, origin: .imported, created: now)
        })
    }

    /// The programs a rule file's "process" and "via" name, as a rule matches them: a program named by its signature
    /// ("identifier.TEAMID/com.example.app") is checked by it, one named by its path is matched by where it is.
    private static func sharedProcess(_ processText: String, via viaText: String?, home: String?) -> Result<ProcessMatch, Skip> {
        let process: SharedProcessName
        switch SharedProcessName.parse(processText, home: home) {
        case let .success(name): process = name
        case let .failure(error): return .failure(Skip(error.message + "."))
        }
        var via: SharedProcessName?
        if let viaText, !viaText.trimmingCharacters(in: .whitespaces).isEmpty {
            switch SharedProcessName.parse(viaText, home: home) {
            case let .success(name): via = name
            case let .failure(error): return .failure(Skip("the process it connects through: " + error.message + "."))
            }
        }
        return SharedProcessName.match(process: process, via: via).mapError { Skip($0.message + ".") }
    }

    /// A program known only by its path, as a rule file names it: rules for it match by path.
    static func pathIdentity(_ path: String) -> ProcessIdentity {
        let system = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
        return ProcessIdentity(signingID: nil, teamID: nil, signer: system ? .apple : .unsigned, path: path, cdhash: nil)
    }

    /// A list given as an array of strings, or as one string with commas or new lines between entries.
    private static func strings(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap { $0 as? String }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        if let text = value as? String {
            return text.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }

    /// What the file denies every process, as blocklist entries: its denied lists, and its rules that deny any process
    /// some names or addresses on any port.
    public var blocklistContent: BlocklistContent {
        var content = BlocklistContent(hosts: deniedHosts, domains: deniedDomains, addresses: deniedAddresses)
        for rule in rules where rule.isEnabled && rule.action == .deny && rule.process == .any && rule.ports.isAny && rule.transport == nil
            && rule.direction != .incoming && rule.profileID == nil {
            switch rule.remote {
            case let .hosts(list): content.hosts += list.map(HostName.normalized).filter(BlocklistParser.isName)
            case let .domains(list): content.domains += list.map(HostName.normalized).filter(BlocklistParser.isName)
            case let .addresses(list): content.addresses += list.filter { AddressPattern($0) != nil }
            default: break
            }
        }
        return content.tidied()
    }

    // MARK: Writing

    /// GuardDog's own rule file, with every field of every rule.
    public static func export(_ rules: [Rule], name: String, description: String = "", now: Date = Date()) throws -> Data {
        try RuleStore.encoder.encode(OwnFile(format: formatName, version: 1, name: name, description: description, exported: now, rules: rules))
    }

    /// The shared JSON rule-group format, for other tools to read: what of each rule the format can say. The format
    /// knows programs only by path, so rules there don't check a program's signature; it has no profiles, owners or
    /// temporary rules, and only Allow, Deny and Ask. Rules it can't hold are left out, each with why.
    public static func exportShared(_ rules: [Rule], name: String, description: String = "") throws -> (data: Data, skipped: [String]) {
        var entries: [[String: Any]] = []
        var skipped: [String] = []
        for rule in rules {
            switch sharedEntries(rule) {
            case let .success(written): entries += written
            case let .failure(reason): skipped.append("\(rule.sentence): \(reason.message)")
            }
        }
        var top: [String: Any] = ["name": name, "rules": entries]
        if !description.isEmpty { top["description"] = description }
        let data = try JSONSerialization.data(withJSONObject: top, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return (data, skipped)
    }

    private static func sharedEntries(_ rule: Rule) -> Result<[[String: Any]], Skip> {
        guard rule.lifetime == .forever else { return .failure(Skip("it’s temporary.")) }
        guard rule.profileID == nil else { return .failure(Skip("it’s in a profile, which the format doesn’t have.")) }
        guard rule.priority != .override else { return .failure(Skip("it’s GuardDog’s own answer to changed code.")) }
        var entry: [String: Any] = [:]
        switch rule.process {
        case .any:
            entry["process"] = "any"
        case let .program(program):
            guard !program.identity.path.isEmpty else { return .failure(Skip("its program has no path.")) }
            entry["process"] = program.identity.path
            if let via = program.via {
                guard !via.path.isEmpty else { return .failure(Skip("the process it goes through has no path.")) }
                entry["via"] = via.path
            }
        case .anySigned, .macOS, .macOSServices, .simulator:
            return .failure(Skip("“\(rule.process.title)” isn’t a process the format has."))
        }
        switch rule.action {
        case .allow: entry["action"] = "allow"
        case .deny: entry["action"] = "deny"
        case .ask: entry["action"] = "ask"
        case .hide, .notify, .playSound: return .failure(Skip("the format has only Allow, Deny and Ask rules."))
        }
        switch rule.remote {
        case .any: entry["remote"] = "any"
        case let .hosts(list): entry["remote-hosts"] = list
        case let .domains(list): entry["remote-domains"] = list
        case let .addresses(list): entry["remote-addresses"] = list
        case .localNetwork: entry["remote"] = "local-net"
        case .multicast: entry["remote"] = "multicast"
        case .broadcast: entry["remote"] = "broadcast"
        case .bonjour: entry["remote"] = "bonjour"
        }
        if !rule.ports.isAny { entry["ports"] = rule.ports.description }
        if let transport = rule.transport {
            guard transport != .other else { return .failure(Skip("its protocol isn’t TCP, UDP or ICMP.")) }
            entry["protocol"] = transport.rawValue
        }
        if rule.priority == .high { entry["priority"] = "high" }
        if !rule.isEnabled { entry["disabled"] = true }
        if !rule.notes.isEmpty { entry["notes"] = rule.notes }
        // The format says one direction a rule: a rule for both is written twice.
        let directions: [String] = switch rule.direction {
        case .outgoing: ["outgoing"]
        case .incoming: ["incoming"]
        case .both: ["outgoing", "incoming"]
        }
        return .success(directions.map { direction in
            var entry = entry
            entry["direction"] = direction
            return entry
        })
    }

    // MARK: Subscribed groups

    /// A remote group's rules, read from its download: filed in the group, with identifiers that stay the same while a
    /// rule doesn't change (so a rule turned off stays off across updates), and turned off when the group says so.
    public static func subscribedRules(_ file: RuleFile, group: RuleGroup) -> [Rule] {
        var seen = Set<UUID>()
        return file.rules.compactMap { rule in
            var rule = rule
            rule.id = stableID(rule, group: group.id)
            guard seen.insert(rule.id).inserted else { return nil }
            rule.groupID = group.id
            rule.profileID = nil
            rule.origin = .subscription
            rule.needsReview = group.rulesToReview?.contains(rule.id) == true
            rule.lifetime = .forever
            if group.disabledRules.contains(rule.id) { rule.isEnabled = false }
            return rule
        }
    }

    /// An identifier made from what a rule is (in a group), the same every time it's read.
    static func stableID(_ rule: Rule, group: UUID) -> UUID {
        let text = [group.uuidString, RuleMerge.key(rule), rule.action.rawValue, rule.priority.rawValue, rule.notes].joined(separator: "\u{1F}")
        var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10],
                           bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// How imported rules join the rules already there.
public enum MergePolicy: String, Codable, Sendable, CaseIterable {
    /// The rules already there go, and the imported ones take their place.
    case replace
    /// Where an imported rule is about the same connections as one already there, the imported one wins.
    case preferImported
    /// Where an imported rule is about the same connections as one already there, the one already there stays.
    case preferExisting

    public var title: String {
        switch self {
        case .replace: "Replace the rules there"
        case .preferImported: "Merge, preferring the imported rules"
        case .preferExisting: "Merge, keeping the rules there"
        }
    }
}

public enum RuleMerge {
    /// What a rule is about, apart from what it does: the process, direction, remote, ports, protocol and profile. Two
    /// rules with the same key are about the same connections.
    public static func key(_ rule: Rule) -> String {
        let process: String = switch rule.process {
        case .any: "any"
        case .anySigned: "signed"
        case .macOS: "macos"
        case .macOSServices: "services"
        case .simulator: "simulator"
        case let .program(program):
            (program.checksIdentity ? program.identity.key : "path:" + program.identity.location)
                + "|" + (program.via.map { program.checksViaIdentity ? $0.key : "path:" + $0.location } ?? "")
        }
        let remote: String = switch rule.remote {
        case .any: "any"
        case let .hosts(list): "hosts:" + Set(list.map(HostName.normalized)).sorted().joined(separator: ",")
        case let .domains(list): "domains:" + Set(list.map(HostName.normalized)).sorted().joined(separator: ",")
        case let .addresses(list): "addresses:" + Set(list.map { $0.trimmingCharacters(in: .whitespaces) }).sorted().joined(separator: ",")
        case .localNetwork: "local"
        case .multicast: "multicast"
        case .broadcast: "broadcast"
        case .bonjour: "bonjour"
        }
        return [process, rule.direction.rawValue, remote, rule.ports.description, rule.transport?.rawValue ?? "any",
                rule.profileID?.uuidString ?? ""].joined(separator: "\u{1E}")
    }

    /// The changes that bring imported rules into a set of rules already there (a group's, or the rules in no group),
    /// as the policy says. Rules that come with GuardDog are never replaced.
    public static func merge(existing: [Rule], imported: [Rule], policy: MergePolicy) -> RuleChanges {
        var changes = RuleChanges()
        let kept = existing.filter { $0.origin != .factory }
        if policy == .replace {
            changes.delete = kept.map(\.id)
            changes.add = imported
            return changes
        }
        var byKey: [String: Rule] = [:]
        for rule in kept where byKey[key(rule)] == nil { byKey[key(rule)] = rule }
        var added = Set<String>()
        for rule in imported {
            let ruleKey = key(rule)
            if var there = byKey[ruleKey] {
                guard policy == .preferImported else { continue }
                there.action = rule.action
                there.priority = rule.priority
                there.isEnabled = rule.isEnabled
                there.lifetime = rule.lifetime
                if !rule.notes.isEmpty { there.notes = rule.notes }
                if !there.sameSettings(as: byKey[ruleKey]!) {
                    changes.update.append(there)
                    byKey[ruleKey] = there
                }
            } else if added.insert(ruleKey).inserted {
                changes.add.append(rule)
            }
        }
        return changes
    }
}

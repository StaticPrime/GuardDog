import Foundation

// Blocklists: lists of names and addresses that are denied for every app. A list is read from any of the usual forms
// (`BlocklistParser`), and every list that's on is filed together (`BlocklistIndex`) so a connection is checked against
// hundreds of thousands of entries in a few lookups.

/// What a blocklist lists.
public struct BlocklistContent: Codable, Hashable, Sendable {
    /// Names blocked exactly (a hosts file's).
    public var hosts: [String]
    /// Domains blocked with every name under them.
    public var domains: [String]
    /// Addresses, ranges and networks.
    public var addresses: [String]
    /// Lines that were neither a comment nor an entry GuardDog could read.
    public var skipped: Int

    public init(hosts: [String] = [], domains: [String] = [], addresses: [String] = [], skipped: Int = 0) {
        self.hosts = hosts
        self.domains = domains
        self.addresses = addresses
        self.skipped = skipped
    }

    public var count: Int { hosts.count + domains.count + addresses.count }
    public var isEmpty: Bool { count == 0 }

    /// Each list sorted, with each entry once. Addresses that reach this Mac, the local network, multicast or reserved
    /// space are left out: a list made for servers on the internet mustn't cut the Mac off from its own network.
    func tidied() -> BlocklistContent {
        let unique = Set(addresses)
        let kept = unique.filter { AddressPattern($0).map { !$0.touchesReservedSpace } ?? false }
        return BlocklistContent(hosts: Array(Set(hosts)).sorted(), domains: Array(Set(domains)).sorted(), addresses: kept.sorted(),
                                skipped: skipped + unique.count - kept.count)
    }
}

extension AddressPattern {
    /// Addresses that aren't the internet's: this Mac, private networks, shared and link-local space, benchmarking
    /// space (which some VPNs use), multicast, broadcast and the reserved rest.
    static let reservedSpace: [AddressPattern] = [
        "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "198.18.0.0/15",
        "224.0.0.0/3", "::/127", "::ffff:0:0/96", "fe80::/10", "fc00::/7", "ff00::/8",
    ].compactMap(AddressPattern.init)

    /// Whether any address of the pattern is in reserved space.
    public var touchesReservedSpace: Bool {
        Self.reservedSpace.contains { $0.overlaps(self) }
    }
}

/// What a blocklist lists, for exporting it: its entries, and for a list kept on this Mac, the file they were read from.
public struct BlocklistFile: Codable, Hashable, Sendable {
    public var content: BlocklistContent
    public var file: Data?

    public init(content: BlocklistContent, file: Data? = nil) {
        self.content = content
        self.file = file
    }
}

public enum BlocklistError: Error, LocalizedError, Equatable {
    case empty
    case notText
    case unreadableJSON(String)

    public var errorDescription: String? {
        switch self {
        case .empty: "The list has no entries GuardDog can read."
        case .notText: "The list isn’t text."
        case let .unreadableJSON(reason): "The rule group couldn’t be read: \(reason)"
        }
    }
}

/// Reads blocklists: hosts files, domain lists, address lists, ad-blocking filters (only their "||domain^" lines) and
/// JSON rule groups (what they deny).
public enum BlocklistParser {
    /// Reads a downloaded list. Throws when nothing in it can be read as an entry.
    public static func parse(_ data: Data, format: BlocklistFormat = .automatic) throws -> BlocklistContent {
        let format = format == .automatic ? detect(data) : format
        let content: BlocklistContent
        if format == .json {
            do {
                content = try RuleFile.read(data).blocklistContent
            } catch {
                throw BlocklistError.unreadableJSON(error.localizedDescription)
            }
        } else {
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw BlocklistError.notText }
            if text.contains("\0") { throw BlocklistError.notText }
            content = parse(text: text, format: format)
        }
        guard !content.isEmpty else { throw BlocklistError.empty }
        return content
    }

    /// Tells a list's form from its first lines.
    public static func detect(_ data: Data) -> BlocklistFormat {
        let head = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
        if let first = head.first(where: { !$0.isWhitespace }), first == "{" || first == "[" {
            // An ad-blocking filter starts with "[Adblock Plus 2.0]".
            if !head.hasPrefix("[Adblock") && !head.hasPrefix("[uBlock") && !head.hasPrefix("[AdGuard") { return .json }
        }
        var hosts = 0, adblock = 0, addresses = 0, domains = 0
        for line in head.split(whereSeparator: \.isNewline).prefix(2_000) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let first = trimmed.first, !"#!;[".contains(first) else { continue }
            if trimmed.hasPrefix("||") || trimmed.hasPrefix("@@||") {
                adblock += 1
                continue
            }
            let tokens = trimmed.split(whereSeparator: \.isWhitespace)
            if tokens.count >= 2, IPAddress(String(tokens[0])) != nil {
                hosts += 1
            } else if let token = tokens.first, AddressPattern(String(token)) != nil {
                addresses += 1
            } else {
                domains += 1
            }
        }
        let best = max(hosts, adblock, addresses, domains)
        if best == 0 { return .domains }
        if best == adblock { return .adblock }
        if best == hosts { return .hosts }
        if best == addresses { return .addresses }
        return .domains
    }

    /// Names a hosts file maps that are about the Mac itself, never blocked.
    static let localNames: Set<String> = [
        "localhost", "localhost.localdomain", "local", "broadcasthost", "ip6-localhost", "ip6-loopback", "ip6-localnet",
        "ip6-mcastprefix", "ip6-allnodes", "ip6-allrouters", "ip6-allhosts", "0.0.0.0",
    ]

    public static func parse(text: String, format: BlocklistFormat) -> BlocklistContent {
        var content = BlocklistContent()
        var exceptions = Set<String>()
        for raw in text.utf8.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            var line = Substring(raw).trimmingCharacters(in: .whitespaces)
            guard let first = line.first else { continue }
            if first == "!" || first == "#" || first == ";" || first == "[" { continue }
            if format == .adblock {
                if line.hasPrefix("@@") {
                    if let domain = adblockDomain(String(line.dropFirst(2))) { exceptions.insert(domain) }
                } else if let domain = adblockDomain(line) {
                    content.domains.append(domain)
                } else {
                    content.skipped += 1
                }
                continue
            }
            // A comment after an entry: "0.0.0.0 ads.example.net # tracker", "203.0.113.0/24 ; SBL123".
            if let hash = line.firstIndex(where: { $0 == "#" || $0 == ";" }) { line = String(line[..<hash]).trimmingCharacters(in: .whitespaces) }
            guard !line.isEmpty else { continue }
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if tokens.count >= 2, IPAddress(tokens[0]) != nil {
                // A hosts line: the names after the address.
                for token in tokens.dropFirst() {
                    let name = HostName.normalized(token)
                    guard !localNames.contains(name) else { continue }
                    if isName(name) {
                        if format == .domains { content.domains.append(name) } else { content.hosts.append(name) }
                    } else {
                        content.skipped += 1
                    }
                }
                continue
            }
            let token = tokens[0]
            if AddressPattern(token) != nil {
                content.addresses.append(token)
            } else if token.hasPrefix("||"), let domain = adblockDomain(token) {
                content.domains.append(domain)
            } else {
                let name = HostName.normalized(token)
                if !localNames.contains(name), isName(name) {
                    if format == .hosts { content.hosts.append(name) } else { content.domains.append(name) }
                } else {
                    content.skipped += 1
                }
            }
        }
        if !exceptions.isEmpty { content.domains.removeAll { exceptions.contains($0) } }
        return content.tidied()
    }

    /// The domain of an ad-blocking filter's "||example.net^" line; nil for any other kind of line, or one with options
    /// other than "important" or "all" (it's meant for a browser, not for a whole Mac).
    static func adblockDomain(_ line: String) -> String? {
        guard line.hasPrefix("||") else { return nil }
        var body = Substring(line.dropFirst(2))
        if let dollar = body.firstIndex(of: "$") {
            let options = body[body.index(after: dollar)...].split(separator: ",").map { $0.lowercased() }
            guard options.allSatisfy({ $0 == "important" || $0 == "all" }) else { return nil }
            body = body[..<dollar]
        }
        if body.hasSuffix("^|") { body = body.dropLast() }
        guard body.hasSuffix("^") else { return nil }
        let name = HostName.normalized(String(body.dropLast()))
        return isName(name) ? name : nil
    }

    /// Whether text is a host or domain name with at least two labels: letters, digits, hyphens and underscores.
    public static func isName(_ name: String) -> Bool {
        guard name.count <= 253, name.contains("."), !name.hasPrefix("."), !name.hasSuffix("."), IPAddress(name) == nil else { return false }
        for label in name.split(separator: ".", omittingEmptySubsequences: false) {
            guard !label.isEmpty, label.count <= 63 else { return false }
            for character in label.utf8 {
                switch character {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): continue
                default: return false
                }
            }
        }
        return true
    }
}

/// One entry of the blocklists that are on, as the filter lists them.
public struct BlocklistEntry: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case host, domain, address
    }

    /// The entry as listed: "ads.example.net", "203.0.113.0/24".
    public var text: String
    public var kind: Kind
    /// The lists (and remote groups) that have it.
    public var sources: [UUID]
    public var isEnabled: Bool
    public var useCount: Int
    public var lastUsed: Date?

    public init(text: String, kind: Kind, sources: [UUID], isEnabled: Bool = true, useCount: Int = 0, lastUsed: Date? = nil) {
        self.text = text
        self.kind = kind
        self.sources = sources
        self.isEnabled = isEnabled
        self.useCount = useCount
        self.lastUsed = lastUsed
    }

    /// The entry's text: one text is only ever one kind, and turning an entry off is filed by it.
    public var id: String { text }
}

/// How often an entry denied a connection.
public struct BlocklistEntryUse: Codable, Hashable, Sendable {
    public var count: Int
    public var last: Date

    public init(count: Int, last: Date) {
        self.count = count
        self.last = last
    }
}

/// How often a list (or subscribed group) denied connections: each connection a blocklist denied counts for every list
/// that was on and named it, by its name or its address, whichever list's entry decided.
public struct BlocklistUse: Codable, Hashable, Sendable {
    public var list: UUID
    public var count: Int
    /// Those no other list that was on named: what turning this one off would have let through.
    public var alone: Int
    public var last: Date

    public init(list: UUID, count: Int, alone: Int, last: Date) {
        self.list = list
        self.count = count
        self.alone = alone
        self.last = last
    }
}

/// What the blocklists denied: by list, and in all.
public struct BlocklistTotals: Codable, Hashable, Sendable {
    /// The lists that denied something; a list that never did isn't here.
    public var lists: [BlocklistUse]
    /// Every connection (and, with Settings ▸ DNS's blocking, every lookup) a blocklist denied, each once however many
    /// lists named it.
    public var denied: Int
    public var lastDenied: Date?

    public init(lists: [BlocklistUse] = [], denied: Int = 0, lastDenied: Date? = nil) {
        self.lists = lists
        self.denied = denied
        self.lastDenied = lastDenied
    }

    public func use(of list: UUID) -> BlocklistUse? { lists.first { $0.list == list } }
}

/// Which entries to list: of one list or all of them, matching a search, a page at a time.
public struct BlocklistEntryQuery: Codable, Hashable, Sendable {
    /// One list (or remote group); nil for every list that's on.
    public var source: UUID?
    public var search: String
    public var onlyDisabled: Bool
    public var onlyUsed: Bool
    public var offset: Int
    public var limit: Int

    public init(source: UUID? = nil, search: String = "", onlyDisabled: Bool = false, onlyUsed: Bool = false, offset: Int = 0, limit: Int = 500) {
        self.source = source
        self.search = search
        self.onlyDisabled = onlyDisabled
        self.onlyUsed = onlyUsed
        self.offset = offset
        self.limit = limit
    }
}

public struct BlocklistEntryPage: Codable, Hashable, Sendable {
    public var entries: [BlocklistEntry]
    /// How many entries match, in all.
    public var total: Int

    public init(entries: [BlocklistEntry], total: Int) {
        self.entries = entries
        self.total = total
    }
}

/// The entry that denies a connection, and how it ranks against the rules that match it: as a rule of normal priority
/// that denies any process the entry's names or addresses, both ways, on any port, would rank.
public struct BlocklistMatch: Codable, Sendable, Equatable {
    public var entry: String
    public var kind: BlocklistEntry.Kind
    public var sources: [UUID]
    public var rank: RuleRank

    /// The identifier ranks carry for blocklist entries.
    public static let rankID = UUID(uuidString: "00000000-0000-4000-8000-0000000000B1")!

    public static func == (a: BlocklistMatch, b: BlocklistMatch) -> Bool {
        a.entry == b.entry && a.kind == b.kind && a.sources == b.sources
    }
}

/// Every entry of the blocklists that are on, filed for quick lookups: names in hash tables, addresses by their
/// networks' lengths. Up to 64 lists.
public struct BlocklistIndex: Sendable {
    /// A list and what it lists.
    public struct Source: Sendable {
        public var id: UUID
        public var content: BlocklistContent

        public init(id: UUID, content: BlocklistContent) {
            self.id = id
            self.content = content
        }
    }

    public static let maximumSources = 64

    private var sourceIDs: [UUID] = []
    private var hosts: [String: UInt64] = [:]
    private var domains: [String: UInt64] = [:]

    /// An address network, as a key: its first address's bits (IPv4 in `low`) and its length.
    private struct NetworkKey: Hashable {
        var high: UInt64
        var low: UInt64
        var bits: UInt8
        var isIPv4: Bool
    }

    private struct AddressEntry {
        var text: String
        var sources: UInt64
    }

    private var networks: [NetworkKey: AddressEntry] = [:]
    /// The lengths of the networks listed, longest (most specific) first.
    private var ipv4Lengths: [UInt8] = []
    private var ipv6Lengths: [UInt8] = []
    /// Ranges that aren't one network ("192.0.2.10-192.0.2.20" in IPv6, which is rare), checked one by one.
    private var otherRanges: [(pattern: AddressPattern, entry: AddressEntry)] = []

    public private(set) var entryCount = 0

    public init(_ sources: [Source] = []) {
        for (offset, source) in sources.prefix(Self.maximumSources).enumerated() {
            sourceIDs.append(source.id)
            let bit = UInt64(1) << UInt64(offset)
            for host in source.content.hosts { hosts[host, default: 0] |= bit }
            for domain in source.content.domains { domains[domain, default: 0] |= bit }
            for text in source.content.addresses { add(text, bit: bit) }
        }
        ipv4Lengths = Array(Set(networks.keys.filter(\.isIPv4).map(\.bits))).sorted(by: >)
        ipv6Lengths = Array(Set(networks.keys.filter { !$0.isIPv4 }.map(\.bits))).sorted(by: >)
        entryCount = hosts.count + domains.count + networks.count + otherRanges.count
    }

    public var isEmpty: Bool { entryCount == 0 }

    private mutating func add(_ text: String, bit: UInt64) {
        guard let pattern = AddressPattern(text) else { return }
        switch pattern {
        case let .single(address):
            let key = Self.key(address, bits: UInt8(address.bytes.count * 8))
            networks[key, default: AddressEntry(text: text, sources: 0)].sources |= bit
        case let .range(low, high):
            let bits = low.bytes.count * 8 - pattern.openBits
            // A network ("192.0.2.0/24") fits one key; any other range is checked by itself.
            if low.masked(bits, filling: 0) == low, low.masked(bits, filling: 0xFF) == high {
                let key = Self.key(low, bits: UInt8(bits))
                networks[key, default: AddressEntry(text: text, sources: 0)].sources |= bit
            } else if let index = otherRanges.firstIndex(where: { $0.pattern == pattern }) {
                otherRanges[index].entry.sources |= bit
            } else {
                otherRanges.append((pattern, AddressEntry(text: text, sources: bit)))
            }
        }
    }

    private static func key(_ address: IPAddress, bits: UInt8) -> NetworkKey {
        let bytes = address.bytes
        if bytes.count == 4 {
            let value = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let mask: UInt64 = bits == 0 ? 0 : (UInt64(0xFFFF_FFFF) << UInt64(32 - Int(bits))) & 0xFFFF_FFFF
            return NetworkKey(high: 0, low: value & mask, bits: bits, isIPv4: true)
        }
        let high = bytes[0..<8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let low = bytes[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let highMask: UInt64 = bits == 0 ? 0 : (bits >= 64 ? .max : .max << UInt64(64 - Int(bits)))
        let lowMask: UInt64 = bits <= 64 ? 0 : (bits >= 128 ? .max : .max << UInt64(128 - Int(bits)))
        return NetworkKey(high: high & highMask, low: low & lowMask, bits: bits, isIPv4: false)
    }

    private func ids(_ mask: UInt64) -> [UUID] {
        sourceIDs.enumerated().filter { mask & (UInt64(1) << UInt64($0.offset)) != 0 }.map(\.element)
    }

    /// The entry that denies a connection, if one does: the most specific one that isn't turned off. An exact name
    /// ranks above an address network, which ranks above a domain, as with rules.
    public func match(_ facts: FlowFacts, disabled: Set<String> = []) -> BlocklistMatch? {
        guard !isEmpty else { return nil }
        return match(host: facts.remoteHostname, address: facts.remoteAddress, disabled: disabled)
    }

    public func match(host: String?, address: IPAddress?, disabled: Set<String> = []) -> BlocklistMatch? {
        var best: (entry: String, kind: BlocklistEntry.Kind, sources: UInt64, score: Int)?
        if let host {
            if let mask = hosts[host], !disabled.contains(host) {
                best = (host, .host, mask, RemoteScore.exact)
            } else if !domains.isEmpty {
                for suffix in HostName.suffixes(of: host) {
                    let name = String(suffix)
                    if let mask = domains[name], !disabled.contains(name) {
                        best = (name, .domain, mask, RemoteScore.domain(labels: HostName.labelCount(name)))
                        break
                    }
                }
            }
        }
        if let address, best?.score != RemoteScore.exact, let found = addressMatch(address, disabled: disabled),
           best == nil || found.score > best!.score {
            best = (found.entry.text, .address, found.entry.sources, found.score)
        }
        guard let best else { return nil }
        let rank = RuleRank(priority: RulePriority.normal.rank, remote: best.score, portCount: PortSet.any.count, namesProtocol: false,
                            process: ProcessMatch.any.specificity, oneDirection: false, action: 2, created: .distantPast, id: BlocklistMatch.rankID)
        return BlocklistMatch(entry: best.entry, kind: best.kind, sources: ids(best.sources), rank: rank)
    }

    /// Every list that names this: a host's name or address as a connection gives it, or an entry as it's listed. A
    /// name counts for the domains it sits in, and an address for the networks it's in. Entries turned off don't count.
    public func sources(naming text: String, disabled: Set<String> = []) -> [UUID] {
        guard !isEmpty else { return [] }
        var mask: UInt64 = 0
        if !disabled.contains(text) { mask |= hosts[text] ?? 0 }
        if !domains.isEmpty {
            for suffix in HostName.suffixes(of: text) {
                let name = String(suffix)
                if !disabled.contains(name) { mask |= domains[name] ?? 0 }
            }
        }
        if let pattern = AddressPattern(text) {
            switch pattern {
            case let .single(address):
                for bits in address.isIPv4 ? ipv4Lengths : ipv6Lengths {
                    if let entry = networks[Self.key(address, bits: bits)], !disabled.contains(entry.text) { mask |= entry.sources }
                }
                for (range, entry) in otherRanges where range.contains(address) && !disabled.contains(entry.text) {
                    mask |= entry.sources
                }
            case let .range(low, _):
                // A network or range, as an entry gives it.
                let key = Self.key(low, bits: UInt8(low.bytes.count * 8 - pattern.openBits))
                if let entry = networks[key], entry.text == text, !disabled.contains(text) { mask |= entry.sources }
                for (_, entry) in otherRanges where entry.text == text && !disabled.contains(text) { mask |= entry.sources }
            }
        }
        return ids(mask)
    }

    private func addressMatch(_ address: IPAddress, disabled: Set<String>) -> (entry: AddressEntry, score: Int)? {
        let full = address.bytes.count * 8
        for bits in address.isIPv4 ? ipv4Lengths : ipv6Lengths {
            guard let entry = networks[Self.key(address, bits: bits)], !disabled.contains(entry.text) else { continue }
            let open = full - Int(bits)
            return (entry, open == 0 ? RemoteScore.exact : RemoteScore.range(openBits: open))
        }
        var best: (entry: AddressEntry, score: Int)?
        for (pattern, entry) in otherRanges where pattern.contains(address) && !disabled.contains(entry.text) {
            let score = RemoteScore.range(openBits: pattern.openBits)
            if best == nil || score > best!.score { best = (entry, score) }
        }
        return best
    }

    /// Every entry, for listing: sorted by kind (names, then addresses) and text.
    public func allEntries() -> [BlocklistEntry] { entries().entries }

    /// The entries `keep` keeps, in the order they're listed (names, then addresses, each by text), a page at a time,
    /// and how many it keeps in all. With a million entries and more, listing them all takes seconds: they're narrowed
    /// down first, a page near the start is picked out without putting them all in order, and only the page's entries
    /// are made in full.
    public func entries(where keep: (String) -> Bool = { _ in true }, offset: Int = 0, limit: Int = .max) -> (entries: [BlocklistEntry], total: Int) {
        var items: [ListedItem] = []
        for (host, mask) in hosts where keep(host) { items.append(ListedItem(text: host, kind: .host, sources: mask)) }
        for (domain, mask) in domains where keep(domain) { items.append(ListedItem(text: domain, kind: .domain, sources: mask)) }
        for entry in networks.values where keep(entry.text) { items.append(ListedItem(text: entry.text, kind: .address, sources: entry.sources)) }
        for (_, entry) in otherRanges where keep(entry.text) { items.append(ListedItem(text: entry.text, kind: .address, sources: entry.sources)) }
        let offset = max(0, offset), limit = max(0, limit)
        let (end, overflow) = offset.addingReportingOverflow(limit)
        let first = Self.first(overflow ? items.count : end, of: items, by: ListedItem.precedes)
        let page = first.dropFirst(offset).prefix(limit)
        return (page.map { BlocklistEntry(text: $0.text, kind: $0.kind, sources: ids($0.sources)) }, items.count)
    }

    /// An entry as it's listed, before it's made in full.
    private struct ListedItem {
        var text: String
        var kind: BlocklistEntry.Kind
        var sources: UInt64

        /// Names before addresses, then by text; a name listed both exactly and as a domain, the exact one first.
        static func precedes(_ a: ListedItem, _ b: ListedItem) -> Bool {
            let (first, second) = (a.kind == .address, b.kind == .address)
            if first != second { return second }
            if a.text != b.text { return a.text < b.text }
            return a.kind == .host && b.kind != .host
        }
    }

    /// The first `count` of `items` in order. A few from many are picked out in one pass, keeping the best so far in
    /// order, rather than putting them all in order: most are passed over after one comparison.
    static func first<Item>(_ count: Int, of items: [Item], by precedes: (Item, Item) -> Bool) -> [Item] {
        guard count > 0 else { return [] }
        guard count < items.count / 8 else { return Array(items.sorted(by: precedes).prefix(count)) }
        var best: [Item] = []
        best.reserveCapacity(count + 1)
        for item in items {
            if best.count == count {
                guard precedes(item, best[count - 1]) else { continue }
                best.removeLast()
            }
            var low = 0, high = best.count
            while low < high {
                let middle = (low + high) / 2
                if precedes(best[middle], item) { low = middle + 1 } else { high = middle }
            }
            best.insert(item, at: low)
        }
        return best
    }
}

extension String {
    /// Whether the text has these bytes in it, as they are: for searching a million blocklist entries, which are written
    /// in ASCII, where comparing characters as Unicode does takes several times as long.
    func containsBytes(_ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        let found = utf8.withContiguousStorageIfAvailable { text in
            needle.withUnsafeBufferPointer { needle in
                memmem(text.baseAddress, text.count, needle.baseAddress, needle.count) != nil
            }
        }
        return found ?? contains(String(decoding: needle, as: UTF8.self))
    }
}

/// A well-known public blocklist GuardDog lists for people to choose from. GuardDog describes each as a data source,
/// as its maintainers describe it; the lists are theirs, downloaded from them.
public struct CatalogEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var maintainer: String
    public var category: String
    public var description: String
    public var format: BlocklistFormat
    /// About how many entries it has.
    public var approxEntries: Int
    public var url: URL
    public var license: String
    public var licenseURL: URL?
    public var homepage: URL?
}

/// The blocklists GuardDog offers, from the catalog that comes with it.
public enum BlocklistCatalog {
    public struct File: Codable, Sendable {
        public var version: Int
        public var lists: [CatalogEntry]
    }

    public static func load(from url: URL) throws -> [CatalogEntry] {
        try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).lists
    }

    /// The categories, in the order the catalog first uses them.
    public static func categories(_ entries: [CatalogEntry]) -> [String] {
        var seen: [String] = []
        for entry in entries where !seen.contains(entry.category) { seen.append(entry.category) }
        return seen
    }
}

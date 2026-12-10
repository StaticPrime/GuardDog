import Foundation

// Blocklists in files. Export Blocklists writes the lists chosen into one file (`BlocklistExport`), to bring them to
// another Mac or give them to someone: those subscribed to by their addresses, those kept on this Mac with their files.
// Import Blocklists reads such a file back (`BlocklistImportPlan`), or makes a list kept on this Mac from any list file.
// A list's entries alone go into a text or JSON file (`BlocklistEntriesFile`).

/// Blocklists in a file of their own, with the entries turned off.
public struct BlocklistExport: Codable, Hashable, Sendable {
    public var format: String
    public var version: Int
    public var exported: Date
    public var lists: [Item]
    /// Entries turned off, in every list that has them.
    public var turnedOff: [String]

    /// One list: where it's downloaded from, or, for one kept on a Mac, the file its entries are read from.
    public struct Item: Codable, Hashable, Sendable {
        public var name: String
        public var format: BlocklistFormat
        public var isEnabled: Bool
        /// The catalog entry it was chosen from.
        public var catalogID: String?
        public var address: URL?
        public var interval: UpdateInterval?
        public var file: Data?

        public init(name: String, format: BlocklistFormat, isEnabled: Bool = true, catalogID: String? = nil, address: URL? = nil,
                    interval: UpdateInterval? = nil, file: Data? = nil) {
            self.name = name
            self.format = format
            self.isEnabled = isEnabled
            self.catalogID = catalogID
            self.address = address
            self.interval = interval
            self.file = file
        }
    }

    public static let formatName = "guarddog-blocklists"
    public static let fileExtension = "guarddogblocklists"

    public init(lists: [Item], turnedOff: [String] = [], exported: Date = Date()) {
        format = Self.formatName
        version = 1
        self.exported = exported
        self.lists = lists
        self.turnedOff = turnedOff
    }

    /// The lists given, as they're exported: each subscribed one by its address, each kept on this Mac with its file
    /// (`files`, by list; one whose file isn't there is left out), and the entries turned off, sorted.
    public init(_ lists: [Blocklist], files: [UUID: Data], turnedOff: Set<String>, exported: Date = Date()) {
        let items = lists.compactMap { list -> Item? in
            if let subscription = list.subscription {
                return Item(name: list.name, format: list.format, isEnabled: list.isEnabled, catalogID: list.catalogID, address: subscription.url,
                            interval: subscription.interval)
            }
            return files[list.id].map { Item(name: list.name, format: list.format, isEnabled: list.isEnabled, file: $0) }
        }
        self.init(lists: items, turnedOff: turnedOff.sorted(), exported: exported)
    }

    public func encoded() throws -> Data { try RuleStore.encoder.encode(self) }

    /// Reads a blocklists file. Throws when the file isn't one.
    public static func read(_ data: Data) throws -> BlocklistExport {
        struct Header: Decodable { var format: String? }
        guard (try? RuleStore.decoder.decode(Header.self, from: data))?.format == formatName else { throw BlocklistFileError.notABlocklistsFile }
        do {
            return try RuleStore.decoder.decode(BlocklistExport.self, from: data)
        } catch {
            throw BlocklistFileError.unreadable(error.localizedDescription)
        }
    }

    /// Whether data is a blocklists file, as its first bytes say (a list file is read as a list instead).
    public static func isExport(_ data: Data) -> Bool {
        struct Header: Decodable { var format: String? }
        return (try? RuleStore.decoder.decode(Header.self, from: data))?.format == formatName
    }
}

public enum BlocklistFileError: Error, LocalizedError, Equatable {
    case notABlocklistsFile
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .notABlocklistsFile: "The file isn’t a GuardDog blocklists file."
        case let .unreadable(reason): "The blocklists file couldn’t be read: \(reason)"
        }
    }
}

/// What importing a blocklists file does with each list in it, against the lists there are.
public struct BlocklistImportPlan: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// Not here yet: added.
        case new
        /// Here already, from the same address or catalog entry: nothing changes.
        case alreadyAdded(String)
        /// A list kept on this Mac by the same name: importing puts the file's entries in place of its own.
        case replaces(String)
        /// It can't be added, with why.
        case unreadable(String)
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: Int
        public var item: BlocklistExport.Item
        public var status: Status
        /// The list as it's saved (for a new list, or one replaced); nil when nothing would be.
        public var list: Blocklist?
        /// How many entries a file holds, read; nil for a list downloaded from an address.
        public var entryCount: Int?

        /// Whether it's chosen to begin with: a new list is; one that replaces a list's entries waits to be chosen.
        public var isChosenFirst: Bool { status == .new }
        public var canImport: Bool { list != nil }
    }

    public var entries: [Entry]
    /// The entries the file turned off that aren't off here.
    public var turnedOff: [String]

    public init(_ export: BlocklistExport, library: RuleLibrary, now: Date = Date()) {
        var names = library.blocklists.map(\.name)
        func unique(_ name: String) -> String {
            var candidate = name, number = 2
            while names.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
                candidate = "\(name) \(number)"
                number += 1
            }
            names.append(candidate)
            return candidate
        }
        var planned: [Entry] = []
        for (offset, item) in export.lists.enumerated() {
            let name = item.name.trimmingCharacters(in: .whitespaces)
            var entry = Entry(id: offset, item: item, status: .new)
            if name.isEmpty {
                entry.status = .unreadable("It has no name.")
            } else if let address = item.address {
                let candidate = Blocklist(name: name, catalogID: item.catalogID, format: item.format, isEnabled: item.isEnabled,
                                          subscription: Subscription(url: address, interval: item.interval ?? .daily), created: now)
                if !Subscription.isValid(address) {
                    entry.status = .unreadable("GuardDog downloads only from https addresses.")
                } else if let existing = library.blocklists.first(where: { Migration.sameList(candidate, $0) })
                            ?? planned.compactMap(\.list).first(where: { Migration.sameList(candidate, $0) }) {
                    entry.status = .alreadyAdded(existing.name)
                } else {
                    var list = candidate
                    list.name = unique(name)
                    entry.list = list
                }
            } else if let file = item.file {
                do {
                    guard file.count <= Blocklist.sizeLimit else { throw BlocklistFileError.unreadable("The list is larger than GuardDog reads (64 MB).") }
                    entry.entryCount = try BlocklistParser.parse(file, format: item.format).count
                    if let existing = library.blocklists.first(where: { $0.isLocal && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                        entry.status = .replaces(existing.name)
                        var list = existing
                        list.format = item.format
                        entry.list = list
                    } else {
                        entry.list = Blocklist(name: unique(name), format: item.format, isEnabled: item.isEnabled, subscription: nil, created: now)
                    }
                } catch {
                    entry.status = .unreadable(error.localizedDescription)
                }
            } else {
                entry.status = .unreadable("It has neither an address nor a file.")
            }
            planned.append(entry)
        }
        entries = planned
        turnedOff = export.turnedOff.filter { !library.disabledEntries.contains($0) }
    }
}

/// A list's entries in a file of their own.
public enum BlocklistEntriesFile {
    /// One entry per line, after a few lines of comment saying what the list is: names, then addresses and networks.
    /// Read back as a list, each name blocks the names under it too.
    public static func text(_ content: BlocklistContent, name: String, exported: Date = Date()) -> Data {
        var lines = ["# \(name)", "# Exported from GuardDog on \(exported.formatted(.iso8601.year().month().day())): \(content.count) entries."]
        lines += Set(content.domains + content.hosts).sorted() + content.addresses
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// The JSON rule-group format other tools read too: the names blocked exactly, the domains blocked with every name
    /// under them, and the addresses and networks, each on its own. Read back, every entry is as it was.
    public static func json(_ content: BlocklistContent, name: String) throws -> Data {
        var top: [String: Any] = ["name": name, "description": "Blocklist entries exported from GuardDog."]
        if !content.hosts.isEmpty { top["denied-remote-hosts"] = content.hosts }
        if !content.domains.isEmpty { top["denied-remote-domains"] = content.domains }
        if !content.addresses.isEmpty { top["denied-remote-addresses"] = content.addresses }
        return try JSONSerialization.data(withJSONObject: top, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

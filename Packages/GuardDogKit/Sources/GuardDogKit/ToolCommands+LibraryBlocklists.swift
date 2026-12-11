import Foundation

// `guarddog blocklists …`: the Blocklists page, the Add Lists catalog and the sheet for a list of one's own, a list's
// page with its entries, and the entries turned off in every list, from the command line.

extension ToolCatalog {
    static var libraryBlocklistCommands: [any ToolCommand.Type] {
        [ToolCommands.BlocklistsList.self, ToolCommands.BlocklistsShow.self, ToolCommands.BlocklistsCatalog.self, ToolCommands.BlocklistsAdd.self,
         ToolCommands.BlocklistsEnable.self, ToolCommands.BlocklistsDisable.self, ToolCommands.BlocklistsUpdate.self,
         ToolCommands.BlocklistsEdit.self, ToolCommands.BlocklistsRename.self, ToolCommands.BlocklistsRemove.self,
         ToolCommands.BlocklistsEntries.self, ToolCommands.BlocklistsEntriesDisable.self, ToolCommands.BlocklistsEntriesEnable.self,
         ToolCommands.BlocklistsCheck.self]
    }
}

/// A blocklist, as the blocklists commands write it with --json.
struct LibraryBlocklistItem: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var isEnabled: Bool
    /// automatic, hosts, domains, addresses, adblock or json.
    var format: String
    var entryCount: Int
    /// Where it's downloaded from; none for a list kept on this Mac, from a file.
    var subscription: LibrarySubscriptionInfo?
    /// The catalog list it was added from.
    var catalogID: String?
    var created: Date
    /// A list kept on this Mac: when its entries were last read from a file.
    var imported: Date?
    /// `list` and `show`: the connections a blocklist denied that the list names (whichever list's entry decided), those
    /// no other list that was on named, and when it last did. Left out when the filter doesn't say.
    var denied: Int?
    var deniedAlone: Int?
    var lastDenied: Date?
}

/// What `blocklists list` writes with --json.
struct LibraryBlocklistList: Codable, Equatable, Sendable {
    var blocklists: [LibraryBlocklistItem]
    /// The entries of the lists that are on.
    var entriesOn: Int
    /// The entries turned off, in every list that has them.
    var entriesTurnedOff: Int
    /// Every connection a blocklist denied, each once, and when the last was. Left out when the filter doesn't say.
    var denied: Int?
    var lastDenied: Date?
}

/// What `blocklists edit` and `rename` write with --json.
struct LibraryBlocklistChange: Codable, Equatable, Sendable {
    var changed: Bool
    var blocklist: LibraryBlocklistItem
}

/// What `blocklists enable` and `disable` write with --json: the lists named, as they are now, and those that changed.
struct LibraryBlocklistToggle: Codable, Equatable, Sendable {
    var blocklists: [LibraryBlocklistItem]
    var changed: [UUID]
}

/// What `blocklists add` writes with --json.
struct LibraryBlocklistAdded: Codable, Equatable, Sendable {
    var added: [LibraryBlocklistItem]
    /// Those named that were there already.
    var alreadyAdded: [LibraryBlocklistItem]
}

/// A list of GuardDog's catalog, as `blocklists catalog` writes it with --json.
struct LibraryCatalogItem: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var maintainer: String
    var category: String
    var description: String
    var format: String
    /// About how many entries it has.
    var approxEntries: Int
    var url: URL
    var license: String
    var licenseURL: URL?
    var homepage: URL?
    var isAdded: Bool
    /// The blocklist added from it.
    var blocklistID: UUID?
}

/// What `blocklists catalog` writes with --json.
struct LibraryCatalogList: Codable, Equatable, Sendable {
    var categories: [String]
    var lists: [LibraryCatalogItem]
}

/// An entry of the blocklists, as `blocklists entries` and `check` write it with --json.
struct LibraryEntryItem: Codable, Equatable, Sendable {
    var entry: String
    /// host (that name), domain (the domain and every name in it) or address (addresses).
    var kind: String
    /// Whether it's on: an entry turned off is off in every list that has it.
    var isEnabled: Bool
    /// The blocklists and subscribed groups that have it.
    var lists: [LibraryListRef]
    /// How many connections it denied, and when it last did.
    var denied: Int
    var lastDenied: Date?
}

/// What `blocklists entries` writes with --json.
struct LibraryEntryPage: Codable, Equatable, Sendable {
    /// How many entries match, in all.
    var total: Int
    var entries: [LibraryEntryItem]
}

/// What `blocklists entries enable` and `disable` write with --json.
struct LibraryEntryChange: Codable, Equatable, Sendable {
    /// Whether they're on now.
    var enabled: Bool
    var changed: [String]
    /// Those that were so already.
    var unchanged: [String]
}

/// What `blocklists check` finds for a host or address.
struct LibraryCheckResult: Codable, Equatable, Sendable {
    var host: String
    var blocked: Bool
    /// The entry that blocks it, and what kind it is.
    var entry: String?
    var kind: String?
    /// The lists that block it.
    var lists: [LibraryListRef]
    /// Every entry that names it or covers it, in any list, on or off.
    var listedBy: [LibraryEntryItem]
}

/// What `blocklists check` writes with --json.
struct LibraryCheckReport: Codable, Equatable, Sendable {
    var checks: [LibraryCheckResult]
}

/// What the blocklists commands share.
enum LibraryBlocklists {
    static func item(_ list: Blocklist) -> LibraryBlocklistItem {
        LibraryBlocklistItem(id: list.id, name: list.name, isEnabled: list.isEnabled, format: list.format.rawValue, entryCount: list.entryCount,
                             subscription: list.subscription.map(LibraryTool.subscriptionInfo), catalogID: list.catalogID, created: list.created,
                             imported: list.imported)
    }

    /// A list with how many connections it denied, when the filter says.
    static func item(_ list: Blocklist, totals: BlocklistTotals?) -> LibraryBlocklistItem {
        var item = item(list)
        if let totals {
            let use = totals.use(of: list.id)
            item.denied = use?.count ?? 0
            item.deniedAlone = use?.alone ?? 0
            item.lastDenied = use?.last
        }
        return item
    }

    /// How many connections each list denied; nil from a filter that doesn't count them.
    static func totals(_ filter: FilterConnection) async -> BlocklistTotals? {
        try? await filter.ask(.blocklistTotals) { if case let .blocklistTotals(totals) = $0 { totals } else { nil } }
    }

    /// The lists named by words, as `LibraryTool.several` finds them.
    static func named(_ words: [String], in library: RuleLibrary) throws -> [Blocklist] {
        try LibraryTool.several(words, in: library.blocklists, kind: "blocklist", id: \.id, name: \.name)
    }

    /// A blocklist or subscribed group, named, for the lists an entry is in.
    static func listRef(_ id: UUID, in library: RuleLibrary) -> LibraryListRef {
        if let list = library.blocklist(id) { return LibraryListRef(id: id, name: list.name, isEnabled: list.isEnabled) }
        if let group = library.group(id) { return LibraryListRef(id: id, name: group.name, isEnabled: group.isEnabled) }
        return LibraryListRef(id: id, name: ToolLookup.shortID(id), isEnabled: false)
    }

    static func entryItem(_ entry: BlocklistEntry, library: RuleLibrary) -> LibraryEntryItem {
        LibraryEntryItem(entry: entry.text, kind: entry.kind.rawValue, isEnabled: entry.isEnabled,
                         lists: entry.sources.map { listRef($0, in: library) }, denied: entry.useCount, lastDenied: entry.lastUsed)
    }

    /// What an entry covers, as the entries' Covers column says: "This name", "The domain", "Addresses".
    static func covers(_ kind: BlocklistEntry.Kind) -> String {
        switch kind {
        case .host: "This name"
        case .domain: "The domain"
        case .address: "Addresses"
        }
    }

    /// The lists (and subscribed groups) that are off: their entries aren't among those of the lists that are on.
    static func sourcesOff(_ library: RuleLibrary) -> [UUID] {
        library.blocklists.filter { !$0.isEnabled }.map(\.id) + library.groups.filter { $0.isRemote && !$0.isEnabled }.map(\.id)
    }

    // MARK: The catalog

    /// The blocklists that come with GuardDog, as the app reads them from its Resources folder.
    static func catalog(_ context: CommandContext) throws -> [CatalogEntry] {
        guard let resources = context.environment.resources else {
            throw CommandLineError(.failure, "GuardDog’s blocklist catalog comes inside GuardDog.app: run the guarddog that’s in it.")
        }
        do {
            return try BlocklistCatalog.load(from: resources.appendingPathComponent("blocklist-catalog.json"))
        } catch {
            throw CommandLineError(.failure, "GuardDog’s blocklist catalog can’t be read: \(error.localizedDescription)")
        }
    }

    /// The catalog list a person named: by its ID or name (apart from capitals and accents), or the start of either when
    /// that names one.
    static func catalogEntry(_ text: String, in catalog: [CatalogEntry]) throws -> CatalogEntry {
        let typed = text.trimmingCharacters(in: .whitespaces)
        let same = { (a: String) in a.compare(typed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if let found = catalog.first(where: { same($0.id) || same($0.name) }) { return found }
        let started = catalog.filter { entry in
            [entry.id, entry.name].contains { $0.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        }
        if started.count == 1 { return started[0] }
        if started.count > 1 {
            let names = started.map { LibraryTool.quoted($0.name) }
            throw CommandLineError(.failure, "“\(typed)” could be \(names.dropLast().joined(separator: ", ")) or \(names[names.count - 1]): "
                                   + "say which.")
        }
        throw CommandLineError(.failure, "There’s no list “\(typed)” in GuardDog’s catalog: “guarddog blocklists catalog” lists them, or "
                               + "give a list’s https address.")
    }

    // MARK: Entries

    /// Entries a page at a time: the first `limit` the query finds, and how many it finds in all.
    static func entries(_ query: BlocklistEntryQuery, limit: Int, filter: FilterConnection) async throws -> (entries: [BlocklistEntry], total: Int) {
        var found: [BlocklistEntry] = []
        var query = query
        var total = 0
        repeat {
            query.limit = min(5_000, limit - found.count)
            let page = try await filter.ask(.blocklistEntries(query)) { if case let .blocklistEntries(page) = $0 { page } else { nil } }
            total = page.total
            found += page.entries
            query.offset += page.entries.count
            if page.entries.isEmpty { break }
        } while found.count < min(limit, total)
        return (found, total)
    }

    /// The most entries a lookup reads, page by page.
    static let mostRead = 250_000

    /// Where to look for entries: the lists that are on, then each list (and subscribed group) that's off.
    static func sources(_ library: RuleLibrary) -> [UUID?] {
        [nil] + sourcesOff(library).map(Optional.some)
    }

    /// The entry with this text (apart from capitals), in any list, on or off.
    static func entry(_ text: String, library: RuleLibrary, filter: FilterConnection) async throws -> BlocklistEntry? {
        for source in sources(library) {
            let found = try await entries(BlocklistEntryQuery(source: source, search: text), limit: mostRead, filter: filter).entries
            if let exact = found.first(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) { return exact }
        }
        return nil
    }

    /// An entry as lists keep it: a name in lower case, without a trailing dot; an address or network as typed.
    static func entryText(_ typed: String) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        return AddressPattern(trimmed) != nil ? trimmed : HostName.normalized(trimmed)
    }

    /// Whether an entry names or covers a host or an address.
    static func covers(_ entry: BlocklistEntry, host: String?, address: IPAddress?) -> Bool {
        switch entry.kind {
        case .host: return entry.text == host
        case .domain:
            guard let host else { return false }
            return host == entry.text || host.hasSuffix("." + entry.text)
        case .address:
            guard let address, let pattern = AddressPattern(entry.text) else { return false }
            return pattern.contains(address)
        }
    }

    /// What the blocklists make of a host or an address: the entries that name it or cover it in any list, on or off,
    /// and the one that blocks it, chosen as the filter chooses (the most specific entry that's on, of a list that's on).
    static func check(_ typed: String, library: RuleLibrary, filter: FilterConnection) async throws -> LibraryCheckResult {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        let address = IPAddress(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
        let host = address == nil ? HostName.normalized(trimmed) : nil
        // The filter finds entries with some text in them: texts every entry that could cover the host has in it.
        let searches: [String]
        if let host {
            guard BlocklistParser.isName(host) else {
                throw CommandLineError(.misuse, "“\(trimmed)” isn’t a host name or an address: give one such as ads.example.net or 192.0.2.10.")
            }
            // A name in a list has two labels at least, so every one that covers this name ends with its last two.
            searches = [HostName.suffixes(of: host).map(String.init).last { $0.contains(".") } ?? host]
        } else {
            // The address itself, a range that starts with its first part, and any network.
            let text = address?.description ?? trimmed
            searches = [address?.isIPv4 == true ? String(text.prefix { $0 != "." }) + "." : String(text.prefix { $0 != ":" }) + ":", "/"]
        }
        var listed: [String: BlocklistEntry] = [:]
        var order: [String] = []
        var enabledSources: Set<UUID> = []
        for source in sources(library) {
            var found: [BlocklistEntry] = []
            for search in searches {
                found += try await entries(BlocklistEntryQuery(source: source, search: search), limit: mostRead, filter: filter).entries
            }
            for entry in found where covers(entry, host: host, address: address) {
                if source == nil { enabledSources.formUnion(entry.sources) }
                if var known = listed[entry.text] {
                    known.sources += entry.sources.filter { !known.sources.contains($0) }
                    listed[entry.text] = known
                } else {
                    listed[entry.text] = entry
                    order.append(entry.text)
                }
            }
        }
        let entries = order.compactMap { listed[$0] }
        // The filter's own choice, among the entries of the lists that are on.
        let ranked = library.blocklists.map(\.id) + library.groups.map(\.id)
        let sources = ranked.filter(enabledSources.contains).map { id in
            var content = BlocklistContent()
            for entry in entries where entry.sources.contains(id) {
                switch entry.kind {
                case .host: content.hosts.append(entry.text)
                case .domain: content.domains.append(entry.text)
                case .address: content.addresses.append(entry.text)
                }
            }
            return BlocklistIndex.Source(id: id, content: content)
        }
        let match = BlocklistIndex(sources).match(host: host, address: address, disabled: library.disabledEntries)
        return LibraryCheckResult(host: host ?? address?.description ?? trimmed, blocked: match != nil, entry: match?.entry,
                                  kind: match?.kind.rawValue, lists: (match?.sources ?? []).map { listRef($0, in: library) },
                                  listedBy: entries.map { entryItem($0, library: library) })
    }

    /// What `blocklists check` says of a host.
    static func checkText(_ result: LibraryCheckResult, library: RuleLibrary) -> String {
        let host = result.host
        func names(_ lists: [LibraryListRef]) -> String { CommandLineTool.list(lists.map { LibraryTool.quoted($0.name) }) }
        func what(_ entry: String, kind: String) -> String {
            if entry == host { return "it" }
            return kind == "domain" ? "the domain \(entry)" : entry
        }
        if result.blocked, let entry = result.entry, let kind = result.kind {
            let verb = result.lists.count == 1 ? "lists" : "list"
            var text = "\(host) is blocked by \(names(result.lists)), which \(verb) \(what(entry, kind: kind))."
            let off = result.listedBy.filter { !$0.isEnabled }.map(\.entry)
            if !off.isEmpty { text += " \(CommandLineTool.list(off)) \(off.count == 1 ? "covers it too, but is" : "cover it too, but are") turned off." }
            return text
        }
        if let turnedOff = result.listedBy.first(where: { !$0.isEnabled && $0.lists.contains(where: \.isEnabled) }) {
            let lists = turnedOff.lists.filter(\.isEnabled)
            let verb = lists.count == 1 ? "lists" : "list"
            return "\(host) isn’t blocked: \(names(lists)) \(verb) \(what(turnedOff.entry, kind: turnedOff.kind)), but that entry is turned off "
                + "(“guarddog blocklists entries enable \(turnedOff.entry)” turns it on again)."
        }
        let lists = result.listedBy.flatMap(\.lists).reduce(into: [LibraryListRef]()) { found, list in
            if !found.contains(where: { $0.id == list.id }) { found.append(list) }
        }
        if !lists.isEmpty {
            return "\(host) isn’t blocked: only \(names(lists)) \(lists.count == 1 ? "lists it, and it’s" : "list it, and they’re") off."
        }
        if library.blocklists.isEmpty, !library.groups.contains(where: \.isRemote) {
            return "\(host) isn’t blocked: there are no blocklists. Add one with “guarddog blocklists add”."
        }
        return "No blocklist lists \(host)."
    }

    // MARK: Changes

    /// Turns lists on or off, as their On box does, saying how each is now.
    static func setEnabled(_ words: [String], on: Bool, context: CommandContext) async throws {
        let filter = try await context.filter()
        let library = try await filter.library()
        let lists = try named(words, in: library)
        let changing = lists.filter { $0.isEnabled != on }
        let value = LibraryBlocklistToggle(blocklists: lists.map { list in
            var list = list
            list.isEnabled = on
            return item(list)
        }, changed: changing.map(\.id))
        let word = on ? "on" : "off"
        if context.isDryRun, !changing.isEmpty {
            context.output.wouldChange("turn \(CommandLineTool.list(changing.map { LibraryTool.quoted($0.name) })) \(word)", value)
            return
        }
        for list in changing {
            var list = list
            list.isEnabled = on
            try await filter.perform(.saveBlocklist(list))
        }
        context.output.show(value, lists.map { list in
            list.isEnabled == on ? "\(list.name) is already \(word)." : "\(list.name) is \(word) now."
        }.joined(separator: "\n"))
    }

    /// Saves a list changed by `blocklists edit` or `rename`, saying what changed.
    static func save(_ edited: Blocklist, from original: Blocklist, library: RuleLibrary, context: CommandContext,
                     filter: FilterConnection) async throws {
        guard edited != original else {
            context.output.show(LibraryBlocklistChange(changed: false, blocklist: item(original)), "Nothing to change: “\(original.name)” is already so.")
            return
        }
        if edited.name != original.name, LibraryTool.isTaken(edited.name, among: library.blocklists.filter { $0.id != original.id }.map(\.name)) {
            throw CommandLineError(.failure, "There’s a blocklist named “\(edited.name)” already: give this one another name.")
        }
        var changes: [String] = []
        if edited.name != original.name { changes.append("it’s named “\(edited.name)” now") }
        if let url = edited.subscription?.url, url != original.subscription?.url { changes.append("it comes from \(url.absoluteString) now") }
        if edited.format != original.format { changes.append("it’s read as \(edited.format.title.lowercased())") }
        if let interval = edited.subscription?.interval, interval != original.subscription?.interval {
            changes.append("it’s updated \(interval.title.lowercased())")
        }
        let value = LibraryBlocklistChange(changed: true, blocklist: item(edited))
        if context.isDryRun {
            context.output.wouldChange("change “\(original.name)”: \(CommandLineTool.list(changes))", value)
            return
        }
        try await filter.perform(.saveBlocklist(edited))
        var text = "Changed “\(original.name)”: \(CommandLineTool.list(changes))."
        if !edited.isLocal, edited.subscription?.url != original.subscription?.url || edited.format != original.format {
            text += " GuardDog’s network filter downloads it again now."
        }
        context.output.show(value, text)
    }

    /// Turns entries off or on again, in every list that has them, as the entries' On boxes do.
    static func setEntries(_ typed: [String], on: Bool, context: CommandContext) async throws {
        let filter = try await context.filter()
        let library = try await filter.library()
        var changing: [String] = []
        var unchanged: [String] = []
        for wanted in typed.map(entryText) {
            // Entries are filed by their text as the lists have it.
            let text: String
            let isOff: Bool
            if let off = library.disabledEntries.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) {
                text = off
                isOff = true
            } else if let listed = try await entry(wanted, library: library, filter: filter) {
                text = listed.text
                isOff = false
            } else {
                throw try await notListed(wanted, on: on, library: library, filter: filter)
            }
            guard !changing.contains(text), !unchanged.contains(text) else { continue }
            if isOff == on { changing.append(text) } else { unchanged.append(text) }
        }
        let value = LibraryEntryChange(enabled: on, changed: changing, unchanged: unchanged)
        let word = on ? "on" : "off"
        var lines = unchanged.map { "\($0) is already \(word)." }
        guard !changing.isEmpty else {
            context.output.show(value, lines.joined(separator: "\n"))
            return
        }
        if context.isDryRun {
            context.output.wouldChange("turn \(CommandLineTool.list(changing)) \(word), in every list that has \(changing.count == 1 ? "it" : "them")", value)
            return
        }
        try await filter.perform(.setEntriesEnabled(changing, on))
        let them = changing.count == 1 ? "it" : "them"
        lines.append(on ? "Turned \(CommandLineTool.list(changing)) on again." : "Turned \(CommandLineTool.list(changing)) off, in every list that has \(them).")
        context.output.show(value, lines.joined(separator: "\n"))
    }

    /// Why an entry can't be turned off or on: no list has it; and, when another entry covers it, which to turn off or on
    /// instead.
    private static func notListed(_ text: String, on: Bool, library: RuleLibrary, filter: FilterConnection) async throws -> CommandLineError {
        let word = on ? "on" : "off"
        let found = try? await check(text, library: library, filter: filter)
        if let covering = found?.listedBy.first(where: { $0.isEnabled != on }) {
            return CommandLineError(.failure, "No blocklist has the entry \(text), but \(covering.entry) covers it: turn that one \(word) instead, "
                                    + "with “guarddog blocklists entries \(on ? "enable" : "disable") \(covering.entry)”. Nothing changed.")
        }
        return CommandLineError(.failure, "No blocklist has the entry \(text), so there’s nothing to turn \(word): “guarddog blocklists check "
                                + "\(text)” says what the lists make of it. Nothing changed.")
    }
}

extension ToolCommands {
    /// `blocklists list`: the Blocklists page.
    public struct BlocklistsList: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "list"], topic: .lists, summary: "List the blocklists: on or off, their entries, and how they update",
            discussion: "Updated says when a list was last downloaded, or that the last try failed, and why below. A list that "
                + "can’t be downloaded keeps what it last downloaded. Subscribed rule groups deny what they list too: “guarddog "
                + "groups” lists them.",
            examples: [CommandExample("guarddog blocklists", "List the blocklists"),
                       CommandExample("guarddog blocklists list --json", "The same, as JSON")],
            json: "{\"blocklists\": [{\"id\", \"name\", \"isEnabled\", \"format\", \"entryCount\", \"catalogID\", \"created\", \"subscription\": "
                + "{\"url\", \"every\", \"lastUpdated\", \"lastChecked\", \"lastError\"}, \"denied\", \"deniedAlone\", \"lastDenied\"}], "
                + "\"entriesOn\", \"entriesTurnedOff\", \"denied\", \"lastDenied\"}.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let totals = await LibraryBlocklists.totals(filter)
            let lists = library.blocklists
            let entriesOn = lists.filter(\.isEnabled).reduce(0) { $0 + $1.entryCount }
            let value = LibraryBlocklistList(blocklists: lists.map { LibraryBlocklists.item($0, totals: totals) }, entriesOn: entriesOn,
                                             entriesTurnedOff: library.disabledEntries.count, denied: totals?.denied,
                                             lastDenied: totals?.lastDenied)
            context.output.show(value, text(lists, entriesOn: entriesOn, library: library, totals: totals, context: context))
        }

        private func text(_ lists: [Blocklist], entriesOn: Int, library: RuleLibrary, totals: BlocklistTotals?, context: CommandContext) -> String {
            guard !lists.isEmpty else {
                return "There are no blocklists. “guarddog blocklists catalog” lists the ones that come with GuardDog, and "
                    + "“guarddog blocklists add” adds one."
            }
            let style = context.output.style
            // Denied, and Only This List: those no other list that was on named.
            var columns: [TextTable.Column] = [.init("On"), .init("Name"), .init("Entries", .right)]
            if totals != nil { columns += [.init("Denied", .right), .init("Only This List", .right)] }
            columns += [.init("Format"), .init("Updated"), .init("ID")]
            let table = TextTable(columns, rows: lists.map { list in
                var row = [list.isEnabled ? "on" : "off", list.name, CommandLineTool.number(list.entryCount)]
                if let totals {
                    let use = totals.use(of: list.id)
                    row += [CommandLineTool.number(use?.count ?? 0), CommandLineTool.number(use?.alone ?? 0)]
                }
                return row + [list.format.title,
                              list.subscription.map { LibraryTool.updated($0, now: context.now, timeZone: context.timeZone) } ?? "From a file",
                              ToolLookup.shortID(list.id)]
            })
            let updatedColumn = totals == nil ? 4 : 6
            var lines = [table.render(style: style) { _, column, text in
                switch column {
                case 0: LibraryTool.stateCell(text, style: style)
                case updatedColumn where text.hasPrefix("Failed"): style.red(text)
                default: text
                }
            }]
            for list in lists {
                guard let error = list.subscription?.lastError else { continue }
                lines.append(style.red("“\(list.name)” couldn’t be updated: \(error)"))
            }
            var summary = "\(CommandLineTool.count(entriesOn, "entry", "entries")) from the lists that are on."
            if let totals, totals.denied > 0 {
                summary += " They’ve denied \(CommandLineTool.count(totals.denied, "connection")) in all"
                summary += totals.lastDenied.map { ", the last \(LibraryTool.ago($0, now: context.now, timeZone: context.timeZone))." } ?? "."
            }
            let off = library.disabledEntries.count
            if off > 0 {
                summary += " \(CommandLineTool.count(off, "entry is", "entries are")) turned off: “guarddog blocklists entries --off” "
                    + "lists \(off == 1 ? "it" : "them")."
            }
            lines += ["", summary]
            return lines.joined(separator: "\n")
        }
    }

    /// `blocklists show`: a list's page, its banner.
    public struct BlocklistsShow: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "show"], topic: .lists, summary: "Show a blocklist: where it’s from, its entries, and how it updates",
            discussion: "“guarddog blocklists entries <list>” lists its entries.",
            arguments: [.required("list", "The blocklist, by name or ID")],
            examples: [CommandExample("guarddog blocklists show \"Example Ad Servers\"", "Where the list comes from, and how it updates")],
            json: "the list as “blocklists list” writes it.")

        var target: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let list = try LibraryTool.blocklist(target, in: library)
            let totals = await LibraryBlocklists.totals(filter)
            context.output.show(LibraryBlocklists.item(list, totals: totals), text(list, totals: totals, context: context))
        }

        private func text(_ list: Blocklist, totals: BlocklistTotals?, context: CommandContext) -> String {
            let style = context.output.style
            var rows = [("Blocklist", style.bold(list.name)), ("State", list.isEnabled ? style.green("On") : "Off")]
            if let subscription = list.subscription {
                rows += [("Address", subscription.url.absoluteString), ("Format", list.format.title),
                         ("Entries", CommandLineTool.number(list.entryCount)), ("Updates", subscription.interval.title)]
                let status = LibraryTool.status(subscription, now: context.now, timeZone: context.timeZone)
                rows.append(("Updated", subscription.lastError == nil ? status : style.red(status)))
            } else {
                rows += [("Kept", "On this Mac, from a file"), ("Format", list.format.title), ("Entries", CommandLineTool.number(list.entryCount))]
                if let imported = list.imported { rows.append(("Read", LibraryTool.ago(imported, now: context.now, timeZone: context.timeZone))) }
            }
            if let totals {
                if let use = totals.use(of: list.id), use.count > 0 {
                    rows.append(("Denied", "\(CommandLineTool.count(use.count, "connection")), \(CommandLineTool.number(use.alone)) no other list named; "
                        + "the last \(LibraryTool.ago(use.last, now: context.now, timeZone: context.timeZone))"))
                } else {
                    rows.append(("Denied", "Nothing yet"))
                }
            }
            if let id = list.catalogID, let entry = (try? LibraryBlocklists.catalog(context))?.first(where: { $0.id == id }) {
                rows.append(("From", "GuardDog’s catalog (\(entry.category)): by \(entry.maintainer), \(entry.license)"))
                if let homepage = entry.homepage { rows.append(("About", homepage.absoluteString)) }
            }
            rows.append(("ID", list.id.uuidString.lowercased()))
            return CommandLineTool.table(rows)
        }
    }

    /// `blocklists catalog`: the Add Lists sheet.
    public struct BlocklistsCatalog: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "catalog"], topic: .lists, summary: "List the blocklists that come with GuardDog, to add",
            discussion: "Well-known blocklists, kept by others and shared freely, by category, each with its maintainer, size, form "
                + "and license. Bigger lists catch more, and now and then something you need: an entry can always be turned off. "
                + "Add one by its name or ID with “guarddog blocklists add”.",
            options: [.value("category", "<category>", "Only this category: Ads & Tracking, Malware & Phishing, Scams or Threat Addresses "
                                 + "(the start of one will do)")],
            examples: [CommandExample("guarddog blocklists catalog", "Every list in the catalog"),
                       CommandExample("guarddog blocklists catalog --category threat", "Only the lists of threat addresses")],
            json: "{\"categories\", \"lists\": [{\"id\", \"name\", \"maintainer\", \"category\", \"description\", \"format\", "
                + "\"approxEntries\", \"url\", \"license\", \"licenseURL\", \"homepage\", \"isAdded\", \"blocklistID\"}]}.")

        var category: String?

        public init(_ input: CommandInput) throws {
            category = input.string("category")
        }

        public func run(_ context: CommandContext) async throws {
            let catalog = try LibraryBlocklists.catalog(context)
            var categories = BlocklistCatalog.categories(catalog)
            if let category {
                let same = categories.filter { $0.compare(category, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
                let started = categories.filter { $0.range(of: category, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
                let words = categories.filter { $0.range(of: category, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                guard let chosen = [same, started, words].first(where: { !$0.isEmpty }) else {
                    throw CommandLineError(.misuse, "There’s no category “\(category)”: the catalog’s are \(CommandLineTool.list(categories.map(LibraryTool.quoted))).")
                }
                categories = chosen
            }
            let library = try await context.filter().library()
            let lists = catalog.filter { categories.contains($0.category) }
            let items = lists.map { entry in
                let added = library.blocklists.first { $0.catalogID == entry.id || $0.subscription?.url == entry.url }
                return LibraryCatalogItem(id: entry.id, name: entry.name, maintainer: entry.maintainer, category: entry.category,
                                          description: entry.description, format: entry.format.rawValue, approxEntries: entry.approxEntries,
                                          url: entry.url, license: entry.license, licenseURL: entry.licenseURL, homepage: entry.homepage,
                                          isAdded: added != nil, blocklistID: added?.id)
            }
            context.output.show(LibraryCatalogList(categories: categories, lists: items), text(items, categories: categories, context: context))
        }

        private func text(_ items: [LibraryCatalogItem], categories: [String], context: CommandContext) -> String {
            let style = context.output.style
            let console = context.environment.console
            let width = min(console.outputIsTerminal ? console.columns : 100, 100)
            var lines: [String] = []
            for category in categories {
                if !lines.isEmpty { lines.append("") }
                lines.append(style.bold(category))
                for item in items where item.category == category {
                    let format = BlocklistFormat(rawValue: item.format)?.title ?? item.format
                    lines.append("  " + style.bold(item.name) + "  " + style.dim(item.id) + (item.isAdded ? "  " + style.green("added") : ""))
                    lines.append(ToolHelp.wrap(item.description, width: width, indent: 4))
                    lines.append(style.dim(ToolHelp.wrap("By \(item.maintainer) · about \(CommandLineTool.number(item.approxEntries)) entries · "
                                                         + "\(format) · \(item.license)", width: width, indent: 4)))
                }
            }
            lines += ["", "Add one with “guarddog blocklists add <name or ID>”, or any list by its https address."]
            return lines.joined(separator: "\n")
        }
    }

    /// `blocklists add`: Add Lists… and Add Another Address….
    public struct BlocklistsAdd: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "add"], topic: .lists, summary: "Add blocklists from GuardDog’s catalog, or by their https address",
            discussion: "Name lists of the catalog (“guarddog blocklists catalog”) by their name or ID, or give any list’s https "
                + "address. GuardDog reads hosts files, lists of domains (a domain covers the names in it), lists of addresses and "
                + "networks, the ||name^ lines of ad-blocking filters, and JSON rule groups; automatic works out which from what the "
                + "list holds. GuardDog’s network filter downloads each list now, and again as often as --every says. A list added "
                + "already is left as it is.",
            arguments: [.variadic("list", "Catalog lists, by name or ID, or https addresses")],
            options: [.value("every", "<interval>", "How often each is downloaded again", choices: LibraryTool.intervalChoices, default: "daily"),
                      .value("name", "<name>", "The name of a list added by its address (unless given: the file’s name)"),
                      .value("format", "<format>", "The form of a list added by its address", choices: LibraryTool.formatChoices,
                             default: "automatic")],
            examples: [CommandExample("guarddog blocklists add \"OISD Small\" phishing-army", "Add two lists from the catalog"),
                       CommandExample("guarddog blocklists add https://example.com/hosts.txt --name \"My List\" --format hosts --every weekly",
                                      "Add a hosts file of your own, downloaded every week")],
            changes: true,
            json: "{\"added\": [the lists as “blocklists list” writes them], \"alreadyAdded\": [those there already]}.")

        var words: [String]
        var interval: UpdateInterval
        var name: String?
        var format: BlocklistFormat?

        public init(_ input: CommandInput) throws {
            words = input.arguments
            interval = input.string("every").flatMap(UpdateInterval.init(rawValue:)) ?? .daily
            name = try input.string("name").map { try LibraryTool.newName($0, what: "list", usage: "--name <name>") }
            format = input.string("format").flatMap(BlocklistFormat.init(rawValue:))
            let addresses = words.filter(LibraryTool.looksLikeAddress)
            if name != nil || format != nil, addresses.count != 1 || words.count != 1 {
                throw CommandLineError(.misuse, "--name and --format are for one list added by its address: a catalog list keeps its own.",
                                       command: Self.spec.path)
            }
            for address in addresses { _ = try LibraryTool.address(address) }
        }

        /// A list to add: from the catalog, or by its address; or one added already, named.
        enum Source {
            case catalog(CatalogEntry)
            case address(URL)
            case existing(Blocklist)
        }

        /// The list a word names: a list of the catalog, else one added already (by its name).
        private func source(_ text: String, library: RuleLibrary, context: CommandContext) throws -> Source {
            do {
                return .catalog(try LibraryBlocklists.catalogEntry(text, in: LibraryBlocklists.catalog(context)))
            } catch {
                let typed = text.trimmingCharacters(in: .whitespaces)
                let existing = library.blocklists.first {
                    $0.name.compare(typed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }
                guard let existing else { throw error }
                return .existing(existing)
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            var sources: [Source] = []
            if words.count > 1, !words.contains(where: LibraryTool.looksLikeAddress),
               let whole = try? source(words.joined(separator: " "), library: library, context: context) {
                sources = [whole]
            } else {
                for word in words {
                    if LibraryTool.looksLikeAddress(word) {
                        sources.append(.address(try LibraryTool.address(word)))
                    } else {
                        sources.append(try source(word, library: library, context: context))
                    }
                }
            }
            var added: [Blocklist] = []
            var already: [Blocklist] = []
            for source in sources {
                let lists = library.blocklists + added
                switch source {
                case let .existing(list):
                    if !already.contains(list) { already.append(list) }
                case let .catalog(entry):
                    if let existing = lists.first(where: { $0.catalogID == entry.id || $0.subscription?.url == entry.url }) {
                        if !already.contains(existing) && !added.contains(existing) { already.append(existing) }
                        continue
                    }
                    added.append(Blocklist(name: entry.name, catalogID: entry.id, format: entry.format,
                                           subscription: Subscription(url: entry.url, interval: interval), created: context.now))
                case let .address(url):
                    if let existing = lists.first(where: { $0.subscription?.url == url }) {
                        if !already.contains(existing) && !added.contains(existing) { already.append(existing) }
                        continue
                    }
                    let names = lists.map(\.name)
                    if let name, LibraryTool.isTaken(name, among: names) {
                        throw CommandLineError(.failure, "There’s a blocklist named “\(name)” already: give the new one another name.")
                    }
                    added.append(Blocklist(name: name ?? LibraryTool.name(for: url, taken: names), format: format ?? .automatic,
                                           subscription: Subscription(url: url, interval: interval), created: context.now))
                }
            }
            let value = LibraryBlocklistAdded(added: added.map(LibraryBlocklists.item), alreadyAdded: already.map(LibraryBlocklists.item))
            var lines = already.map { "“\($0.name)” is added already." }
            guard !added.isEmpty else {
                context.output.show(value, lines.joined(separator: "\n"))
                return
            }
            let names = CommandLineTool.list(added.map { LibraryTool.quoted($0.name) })
            if context.isDryRun {
                context.output.wouldChange("add \(names)", value)
                return
            }
            for list in added { try await filter.perform(.saveBlocklist(list)) }
            let them = added.count == 1 ? "it" : "them"
            lines.append((added.count == 1 ? "Added \(names)." : "Added \(added.count) blocklists: \(names).")
                         + " GuardDog’s network filter downloads \(them) now: “guarddog blocklists” shows how it went.")
            context.output.show(value, lines.joined(separator: "\n"))
        }
    }

    /// `blocklists enable`: a list's On box.
    public struct BlocklistsEnable: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "enable"], topic: .lists, summary: "Turn blocklists on",
            discussion: "A list that’s on denies what it lists, and GuardDog’s network filter keeps it up to date.",
            arguments: [.variadic("list", "The blocklists, by name or ID")],
            examples: [CommandExample("guarddog blocklists enable \"Example Ad Servers\"", "Turn a list on")],
            changes: true,
            json: "{\"blocklists\": [the lists as “blocklists list” writes them], \"changed\": [the IDs of those turned on]}.",
            aliases: [["blocklists", "on"]])

        var targets: [String]

        public init(_ input: CommandInput) throws {
            targets = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await LibraryBlocklists.setEnabled(targets, on: true, context: context)
        }
    }

    /// `blocklists disable`: a list's On box, unticked.
    public struct BlocklistsDisable: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "disable"], topic: .lists, summary: "Turn blocklists off",
            discussion: "A list that’s off denies nothing and isn’t downloaded, but stays, to turn on again.",
            arguments: [.variadic("list", "The blocklists, by name or ID")],
            examples: [CommandExample("guarddog blocklists disable \"Example Ad Servers\"", "Turn a list off")],
            changes: true,
            json: "{\"blocklists\": [the lists as “blocklists list” writes them], \"changed\": [the IDs of those turned off]}.",
            aliases: [["blocklists", "off"]])

        var targets: [String]

        public init(_ input: CommandInput) throws {
            targets = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await LibraryBlocklists.setEnabled(targets, on: false, context: context)
        }
    }

    /// `blocklists update`: Update Now and Update All.
    public struct BlocklistsUpdate: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "update"], topic: .lists, summary: "Download blocklists and subscribed rule groups again now",
            discussion: "With none named, every blocklist and every subscribed rule group. guarddog waits for each download (up to a "
                + "few minutes, or until Ctrl-C) and says how each went; a list that couldn’t be downloaded keeps its last copy. "
                + "Lists that are off aren’t downloaded.",
            arguments: [.variadic("list", "Blocklists or subscribed groups, by name or ID; none for every one", optional: true)],
            examples: [CommandExample("guarddog blocklists update", "Download every list now"),
                       CommandExample("guarddog blocklists update \"Example Ad Servers\"", "Download one list now")],
            changes: true,
            json: "{\"results\": [{\"id\", \"name\", \"kind\" (blocklist or group), \"result\" (updated, failed, downloading or off), "
                + "\"entries\", \"rules\", \"error\", \"checked\"}]}.")

        var targets: [String]

        public init(_ input: CommandInput) throws {
            targets = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let items = LibraryTool.subscriptions(library, rules: try await filter.rules())
            let chosen = targets.isEmpty ? items
                : try LibraryTool.several(targets, in: items, kind: "blocklist or subscribed rule group", id: \.id, name: \.name)
            try await LibraryTool.download(chosen, everything: targets.isEmpty, listCommand: "blocklists", context: context, filter: filter)
        }
    }

    /// `blocklists edit`: Edit Blocklist.
    public struct BlocklistsEdit: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "edit"], topic: .lists, summary: "Change a blocklist’s name, address, form or updates",
            discussion: "Give what to change. A list from GuardDog’s catalog keeps its address and form. A new address or form is "
                + "downloaded again at once.",
            arguments: [.required("list", "The blocklist, by name or ID")],
            options: [.value("name", "<name>", "Its new name"),
                      .value("url", "<address>", "Its new https address"),
                      .value("format", "<format>", "Its form", choices: LibraryTool.formatChoices),
                      .value("every", "<interval>", "How often it’s downloaded again", choices: LibraryTool.intervalChoices)],
            examples: [CommandExample("guarddog blocklists edit \"Example Ad Servers\" --every weekly", "Download a list every week"),
                       CommandExample("guarddog blocklists edit \"My List\" --format domains", "Read a list as one domain a line")],
            changes: true,
            json: "{\"changed\", \"blocklist\"}: the list as “blocklists list” writes it.")

        var target: String
        var name: String?
        var url: URL?
        var format: BlocklistFormat?
        var interval: UpdateInterval?

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            name = try input.string("name").map { try LibraryTool.newName($0, what: "list", usage: "--name <name>") }
            url = try input.string("url").map(LibraryTool.address)
            format = input.string("format").flatMap(BlocklistFormat.init(rawValue:))
            interval = input.string("every").flatMap(UpdateInterval.init(rawValue:))
            guard name != nil || url != nil || format != nil || interval != nil else {
                throw CommandLineError(.misuse, "Say what to change: --name, --url, --format or --every.", command: Self.spec.path)
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let original = try LibraryTool.blocklist(target, in: library)
            if original.catalogID != nil, url != nil || format != nil {
                throw CommandLineError(.misuse, "“\(original.name)” comes from GuardDog’s catalog, so it keeps its address and form.")
            }
            if original.isLocal, url != nil || interval != nil {
                throw CommandLineError(.misuse, "“\(original.name)” is kept on this Mac, from a file, so it has no address to download from.")
            }
            var edited = original
            if let name { edited.name = name }
            if let url { edited.subscription?.url = url }
            if let format { edited.format = format }
            if let interval { edited.subscription?.interval = interval }
            try await LibraryBlocklists.save(edited, from: original, library: library, context: context, filter: filter)
        }
    }

    /// `blocklists rename`.
    public struct BlocklistsRename: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "rename"], topic: .lists, summary: "Rename a blocklist",
            arguments: [.required("list", "The blocklist, by name or ID"), .required("name", "Its new name")],
            examples: [CommandExample("guarddog blocklists rename \"Example Ad Servers\" Ads", "Call a list “Ads”")],
            changes: true,
            json: "{\"changed\", \"blocklist\"}: the list as “blocklists list” writes it.")

        var target: String
        var name: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            name = try LibraryTool.newName(input.arguments[1], what: "list", usage: "guarddog blocklists rename <list> <name>")
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let original = try LibraryTool.blocklist(target, in: library)
            var edited = original
            edited.name = name
            try await LibraryBlocklists.save(edited, from: original, library: library, context: context, filter: filter)
        }
    }

    /// `blocklists remove`: Remove… on the Blocklists page.
    public struct BlocklistsRemove: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "remove"], topic: .lists, summary: "Remove a blocklist",
            discussion: "GuardDog stops using the list and stops updating it. You can add it again later.",
            arguments: [.required("list", "The blocklist, by name or ID")],
            examples: [CommandExample("guarddog blocklists remove \"Example Ad Servers\"", "Stop using a list, after asking"),
                       CommandExample("guarddog blocklists delete \"Example Ad Servers\" --yes", "The same, without asking")],
            asksFirst: true,
            json: "{\"removed\"}: the list as “blocklists list” writes it, as it was.",
            aliases: [["blocklists", "delete"]])

        var target: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
        }

        struct Removed: Codable, Equatable, Sendable {
            var removed: LibraryBlocklistItem
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let list = try LibraryTool.blocklist(target, in: library)
            let value = Removed(removed: LibraryBlocklists.item(list))
            if context.isDryRun {
                context.output.wouldChange("remove “\(list.name)”", value)
                return
            }
            try context.confirm("Remove “\(list.name)”? GuardDog stops using the list and stops updating it.")
            try await filter.perform(.deleteBlocklist(list.id))
            context.output.show(value, "Removed “\(list.name)”. You can add it again later.")
        }
    }

    /// `blocklists entries`: a list's entries, or every list's (the Blocklists page's Entries).
    public struct BlocklistsEntries: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "entries"], topic: .lists, summary: "List blocklist entries: of one list, or of every list that’s on",
            discussion: "Each entry with what it covers (that name, a domain and every name in it, or addresses), the lists that "
                + "have it, how many connections it denied and when it last did. An entry turned off is off in every list that has "
                + "it. --search finds entries with the text in them.",
            arguments: [.optional("list", "One blocklist or subscribed group, by name or ID; none for every list that’s on")],
            options: [.value("search", "<text>", "Only entries with this text in them"),
                      .flag("off", "Only entries turned off"),
                      .flag("used", "Only entries that denied a connection"),
                      .value("limit", "<number>", "The most to list", default: "100")],
            examples: [CommandExample("guarddog blocklists entries --search example.net", "The entries with example.net in them"),
                       CommandExample("guarddog blocklists entries \"Example Ad Servers\" --used", "A list’s entries that denied something"),
                       CommandExample("guarddog blocklists entries --off", "The entries turned off")],
            json: "{\"total\", \"entries\": [{\"entry\", \"kind\" (host, domain or address), \"isEnabled\", \"lists\": [{\"id\", \"name\", "
                + "\"isEnabled\"}], \"denied\", \"lastDenied\"}]}.")

        var target: String?
        var search: String
        var onlyOff: Bool
        var onlyUsed: Bool
        var limit: Int

        public init(_ input: CommandInput) throws {
            target = input.argument(0)
            search = input.string("search")?.trimmingCharacters(in: .whitespaces) ?? ""
            onlyOff = input.has("off")
            onlyUsed = input.has("used")
            limit = try input.int("limit", in: 1...1_000_000) ?? 100
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            var source: UUID?
            if let target {
                let all = library.blocklists.map { (id: $0.id, name: $0.name) } + library.groups.filter(\.isRemote).map { (id: $0.id, name: $0.name) }
                source = try ToolLookup.find(target, in: all, kind: "blocklist or subscribed rule group", id: \.id, name: { $0.name }).id
            }
            let query = BlocklistEntryQuery(source: source, search: search, onlyDisabled: onlyOff, onlyUsed: onlyUsed)
            let (entries, total) = try await LibraryBlocklists.entries(query, limit: limit, filter: filter)
            let value = LibraryEntryPage(total: total, entries: entries.map { LibraryBlocklists.entryItem($0, library: library) })
            context.output.show(value, text(entries, total: total, source: source, library: library, context: context))
        }

        private func text(_ entries: [BlocklistEntry], total: Int, source: UUID?, library: RuleLibrary, context: CommandContext) -> String {
            // Entries turned off in lists that are off (or in none now) aren't among those of the lists that are on.
            let elsewhere = onlyOff && !onlyUsed && search.isEmpty && source == nil ? library.disabledEntries.count - total : 0
            let elsewhereText = elsewhere > 0
                ? "\(CommandLineTool.number(elsewhere)) more turned off \(elsewhere == 1 ? "is" : "are") in lists that are off, or in no list now."
                : nil
            guard !entries.isEmpty else {
                if elsewhere > 0 {
                    return "No entry of a list that’s on is turned off. "
                        + (elsewhere == 1 ? "The entry turned off is" : "The \(elsewhere) entries turned off are")
                        + " in lists that are off, or in no list now."
                }
                if !search.isEmpty || onlyOff || onlyUsed { return "No entries match." }
                if let list = library.blocklist(source), let subscription = list.subscription, subscription.lastUpdated == nil {
                    return "“\(list.name)” isn’t downloaded yet: "
                        + (subscription.lastError ?? "GuardDog’s network filter downloads the list in a moment.")
                }
                if source == nil, !library.blocklists.contains(where: \.isEnabled), !library.groups.contains(where: { $0.isRemote && $0.isEnabled }) {
                    return "No blocklist is on."
                }
                return "No entries."
            }
            let style = context.output.style
            let table = TextTable([.init("On"), .init("Entry"), .init("Covers"), .init("Lists"), .init("Denied", .right), .init("Last denied")],
                                  rows: entries.map { entry in
                [entry.isEnabled ? "on" : "off", entry.text, LibraryBlocklists.covers(entry.kind),
                 entry.sources.map { LibraryBlocklists.listRef($0, in: library).name }.joined(separator: ", "),
                 entry.useCount > 0 ? CommandLineTool.number(entry.useCount) : "",
                 entry.lastUsed.map { LibraryTool.ago($0, now: context.now, timeZone: context.timeZone) } ?? ""]
            })
            var text = table.render(style: style) { row, column, text in
                switch column {
                case 0: LibraryTool.stateCell(text, style: style)
                case 1 where !entries[row].isEnabled: style.dim(text)
                default: text
                }
            }
            text += "\n" + (total > entries.count
                ? "\(CommandLineTool.number(entries.count)) of \(CommandLineTool.count(total, "entry", "entries")): --limit lists more"
                    + (search.isEmpty ? ", --search finds some." : ".")
                : CommandLineTool.count(total, "entry", "entries") + ".")
            if let elsewhereText { text += " " + elsewhereText }
            return text
        }
    }

    /// `blocklists entries disable`: Turn Off, for entries.
    public struct BlocklistsEntriesDisable: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "entries", "disable"], topic: .lists, summary: "Turn blocklist entries off, in every list that has them",
            discussion: "Turn an entry off when it blocks something you need. Give entries as the lists have them (“guarddog "
                + "blocklists check <host>” says which entry blocks a host): a name covered by a domain’s entry isn’t an entry of "
                + "its own.",
            arguments: [.variadic("entry", "The entries: names, domains or addresses, as the lists have them")],
            examples: [CommandExample("guarddog blocklists entries disable metrics.example.org", "Let metrics.example.org through the lists")],
            changes: true,
            json: "{\"enabled\": false, \"changed\": [the entries turned off], \"unchanged\": [those off already]}.",
            aliases: [["blocklists", "entries", "off"]])

        var entries: [String]

        public init(_ input: CommandInput) throws {
            entries = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await LibraryBlocklists.setEntries(entries, on: false, context: context)
        }
    }

    /// `blocklists entries enable`: Turn On, for entries.
    public struct BlocklistsEntriesEnable: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "entries", "enable"], topic: .lists, summary: "Turn blocklist entries on again",
            arguments: [.variadic("entry", "The entries turned off: names, domains or addresses")],
            examples: [CommandExample("guarddog blocklists entries enable metrics.example.org", "Block metrics.example.org again")],
            changes: true,
            json: "{\"enabled\": true, \"changed\": [the entries turned on], \"unchanged\": [those on already]}.",
            aliases: [["blocklists", "entries", "on"]])

        var entries: [String]

        public init(_ input: CommandInput) throws {
            entries = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await LibraryBlocklists.setEntries(entries, on: true, context: context)
        }
    }

    /// `blocklists check`: what the lists make of a host, as a denied connection's inspector says.
    public struct BlocklistsCheck: ToolCommand {
        public static let spec = CommandSpec(
            ["blocklists", "check"], topic: .lists, summary: "Say which blocklists block a host, and whether its entry is off",
            discussion: "The entry that blocks a host is the one the filter would use: an entry for the exact name first, then an "
                + "address network, then the narrowest domain that covers it, of the lists that are on, leaving out entries turned "
                + "off. A rule for the exact host, a high-priority rule, or an app’s own rule for the domain still decides before "
                + "a blocklist.",
            arguments: [.variadic("host", "Host names or addresses: ads.example.net, 192.0.2.10")],
            examples: [CommandExample("guarddog blocklists check ads.example.net", "Which lists block ads.example.net"),
                       CommandExample("guarddog blocklists check 192.0.2.241 www.example.org --json", "Two at once, as JSON")],
            json: "{\"checks\": [{\"host\", \"blocked\", \"entry\", \"kind\", \"lists\": [{\"id\", \"name\", \"isEnabled\"}], \"listedBy\": [every "
                + "entry that covers it, as “blocklists entries” writes them]}]}.")

        var hosts: [String]

        public init(_ input: CommandInput) throws {
            hosts = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            var checks: [LibraryCheckResult] = []
            for host in hosts { checks.append(try await LibraryBlocklists.check(host, library: library, filter: filter)) }
            context.output.show(LibraryCheckReport(checks: checks), checks.map { LibraryBlocklists.checkText($0, library: library) }.joined(separator: "\n"))
        }
    }
}

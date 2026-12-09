import Foundation

// Profiles, networks, rule groups and blocklists from the command line: what the app's Profiles, Networks, Rule Groups
// and Blocklists pages do, with Settings ▸ Profiles & Networks and the sheets that add blocklists and subscribe to
// groups, in the app's own words. The commands are in ToolCommands+LibraryProfiles.swift (and `profile`, the first
// spelling), +LibraryNetworks, +LibraryGroups and +LibraryBlocklists; what they share is here.

extension ToolCatalog {
    static var libraryCommands: [any ToolCommand.Type] {
        libraryProfileCommands + libraryNetworkCommands + libraryGroupCommands + libraryBlocklistCommands
    }

    static var libraryGroups: [CommandGroup] {
        [CommandGroup("profiles", topic: .profiles, summary: "Profiles: sets of rules for a situation, one on at a time",
                      discussion: "A profile is a set of rules for a situation, and can set the mode too. Its rules apply only while "
                          + "it’s on, along with the rules that apply in every profile. One profile is on at a time, or none; a network "
                          + "can turn one on when the Mac joins it (see “guarddog help networks”).",
                      defaultCommand: "list"),
         CommandGroup("networks", topic: .profiles, summary: "The networks the Mac joins, and what joining each does",
                      discussion: "GuardDog’s network filter tells networks apart by their router’s hardware address, which needs no "
                          + "permission. Each network can turn a profile on, or profiles off, as the Mac joins it; what happens on a "
                          + "network GuardDog hasn’t seen is “guarddog networks unknown”.",
                      defaultCommand: "list"),
         CommandGroup("groups", topic: .lists, summary: "Rule groups: your own, GuardDog’s, and those subscribed to",
                      discussion: "A group keeps rules together: turning it off turns its rules off. Your own groups hold rules you "
                          + "file in them; macOS Services and iCloud Services come with GuardDog and can be turned off but not deleted; "
                          + "a subscribed group is a rule file on the web that GuardDog’s network filter keeps up to date, whose rules "
                          + "can be turned off one by one but not changed.",
                      defaultCommand: "list"),
         CommandGroup("blocklists", topic: .lists, summary: "Blocklists: names and addresses denied for every app",
                      discussion: "Blocklists are kept by others and shared freely. GuardDog’s network filter downloads the ones you "
                          + "choose, keeps them up to date, and denies connections to what they list, from every app, as a "
                          + "normal-priority rule would: a rule for an exact host, a high-priority rule, or an app’s own rule for the "
                          + "domain still decides first. An entry that blocks something you need can be turned off, in every list.",
                      defaultCommand: "list")]
    }
}

/// What the profiles, networks, groups and blocklists commands share: finding what's named, and the app's words.
enum LibraryTool {
    // MARK: Finding

    static func profile(_ text: String, in library: RuleLibrary) throws -> Profile {
        try ToolLookup.find(text, in: library.profiles, kind: "profile", id: \.id, name: { $0.name })
    }

    static func group(_ text: String, in library: RuleLibrary) throws -> RuleGroup {
        try ToolLookup.find(text, in: library.groups, kind: "rule group", id: \.id, name: { $0.name })
    }

    static func blocklist(_ text: String, in library: RuleLibrary) throws -> Blocklist {
        try ToolLookup.find(text, in: library.blocklists, kind: "blocklist", id: \.id, name: { $0.name })
    }

    /// The items several words name: the whole line naming one (a name with spaces typed without quotes, as guarddog
    /// took names before), else each word naming one. Each once, in the order named.
    static func several<Item>(_ words: [String], in items: [Item], kind: String, id: (Item) -> UUID, name: (Item) -> String) throws -> [Item] {
        if words.count > 1 {
            let line = words.joined(separator: " ")
            let named = items.filter { name($0).compare(line, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            if named.count == 1 { return named }
        }
        var found: [Item] = []
        var seen = Set<UUID>()
        for word in words {
            let item = try ToolLookup.find(word, in: items, kind: kind, id: id, name: { name($0) })
            if seen.insert(id(item)).inserted { found.append(item) }
        }
        return found
    }

    /// The network a person named: by its router's hardware address (in any spelling), its name, its Wi-Fi name, or the
    /// start of its router's address.
    static func network(_ text: String, in networks: [KnownNetwork]) throws -> KnownNetwork {
        let typed = text.trimmingCharacters(in: .whitespaces)
        if let router = KnownNetwork.normalizedMAC(typed.replacingOccurrences(of: "-", with: ":")),
           let found = networks.first(where: { $0.id == router }) {
            return found
        }
        if let exact = networks.first(where: { $0.name == typed }) { return exact }
        let alike = { (name: String?) in name?.compare(typed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        let named = networks.filter { alike($0.name) }
        if named.count == 1 { return named[0] }
        if named.count > 1 {
            throw CommandLineError(.failure, "More than one network is named “\(typed)”: name it by its router (\(CommandLineTool.list(named.map(\.id)))).")
        }
        let wifi = networks.filter { alike($0.wifiName) }
        if wifi.count == 1 { return wifi[0] }
        let lowered = typed.lowercased()
        if lowered.count >= 2, lowered.allSatisfy({ $0.isHexDigit || $0 == ":" }) {
            let started = networks.filter { $0.id.hasPrefix(lowered) }
            if started.count == 1 { return started[0] }
        }
        let names = networks.map { "“\($0.name)”" }
        guard !names.isEmpty, names.count <= 12 else { throw CommandLineError(.failure, "There’s no network “\(typed)”.") }
        throw CommandLineError(.failure, "There’s no network “\(typed)”. There’s \(CommandLineTool.list(names)).")
    }

    /// Several networks named by words, as `several` finds other things.
    static func networks(_ words: [String], in networks: [KnownNetwork]) throws -> [KnownNetwork] {
        if words.count > 1, let whole = try? network(words.joined(separator: " "), in: networks) { return [whole] }
        var found: [KnownNetwork] = []
        for word in words {
            let network = try network(word, in: networks)
            if !found.contains(where: { $0.id == network.id }) { found.append(network) }
        }
        return found
    }

    // MARK: Names

    /// A name typed for something new: without spaces at either end, and not empty.
    static func newName(_ text: String, what: String, usage: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CommandLineError(.misuse, "Give the \(what) a name: \(usage).") }
        return name
    }

    /// Whether a name is one of these, apart from capitals and accents.
    static func isTaken(_ name: String, among names: [String]) -> Bool {
        names.contains { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// A name as it would be typed in a command: in quotes when it has spaces, or anything else a shell reads apart.
    static func typed(_ name: String) -> String {
        let plain = !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || "-_.@:/+,".contains($0) }
        return plain ? name : "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// "“Work Tools”".
    static func quoted(_ name: String) -> String { "“\(name)”" }

    // MARK: Addresses

    /// A subscription's address, as the app's sheets take one: an https address with a host.
    static func address(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "https://" else {
            throw CommandLineError(.misuse, "Give the list’s address: https://… .")
        }
        guard let url = URL(string: trimmed), url.host() != nil else { throw CommandLineError(.misuse, "“\(trimmed)” isn’t a web address.") }
        guard Subscription.isValid(url) else {
            throw CommandLineError(.misuse, "GuardDog downloads only from https addresses, not “\(trimmed)”.")
        }
        return url
    }

    /// Whether a word is an address rather than a name: "https://…", or anything with "://".
    static func looksLikeAddress(_ text: String) -> Bool {
        text.contains("://") || text.lowercased().hasPrefix("https:") || text.lowercased().hasPrefix("http:")
    }

    /// A name for something subscribed to at an address, when none is given: the file's name without its extension
    /// ("team" for …/team.lsrules), else the server's; with the server added when that's taken, then the whole address.
    static func name(for url: URL, taken: [String]) -> String {
        let file = (url.lastPathComponent as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        let host = url.host() ?? url.absoluteString
        var candidates: [String] = []
        if !file.isEmpty, file != "/", file.contains(where: \.isLetter) { candidates += [file, "\(file) (\(host))"] }
        candidates += [host, host + url.path(percentEncoded: false)]
        return candidates.first { !isTaken($0, among: taken) } ?? url.absoluteString
    }

    // MARK: The app's words

    /// The mode a profile sets, as guarddog takes it: ask, allow, deny, or as-set when it keeps the mode set for GuardDog.
    static func modeWord(_ mode: FilterMode?) -> String { mode.map(CommandLineTool.modeWord) ?? "as-set" }

    /// The mode a profile sets, as the Profiles page says it: "Deny Silently", or "As set".
    static func modeTitle(_ mode: FilterMode?) -> String { mode?.title ?? "As set" }

    /// The modes a profile can set, and as-set.
    static let profileModeChoices = CommandLineTool.modeChoices + [OptionSpec.Choice("as-set", "Keep the mode set for GuardDog")]

    /// A profile's mode read from its word (`profileModeChoices`): nil for as-set.
    static func profileMode(_ word: String) -> FilterMode? { CommandLineTool.mode(named: word) }

    /// How often a subscription is downloaded, as guarddog takes it.
    static let intervalChoices = UpdateInterval.allCases.map { OptionSpec.Choice($0.rawValue, $0.title) }

    /// The forms a blocklist can come in, as guarddog takes them.
    static let formatChoices = BlocklistFormat.allCases.map { OptionSpec.Choice($0.rawValue, $0.title) }

    /// What kind of group it is, as the Rule Groups page says: "Your group", "Comes with GuardDog", "Subscribed:
    /// rules.example.com".
    static func kind(_ group: RuleGroup) -> String {
        switch group.kind {
        case .local: "Your group"
        case .factory: "Comes with GuardDog"
        case .remote: "Subscribed: " + (group.subscription.map { $0.url.host() ?? $0.url.absoluteString } ?? "")
        }
    }

    /// The kind as JSON says it: local, factory or subscribed.
    static func kindWord(_ kind: RuleGroup.Kind) -> String {
        switch kind {
        case .local: "local"
        case .factory: "factory"
        case .remote: "subscribed"
        }
    }

    /// How long ago, briefly: "just now", "5 minutes ago", "2 hours ago", "yesterday", "3 days ago"; the date when it's
    /// a month or more ago, or ahead.
    static func ago(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds > -60 else { return CommandLineTool.timestamp(date, seconds: false, timeZone: timeZone) }
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(CommandLineTool.count(minutes, "minute")) ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(CommandLineTool.count(hours, "hour")) ago" }
        let days = hours / 24
        if days == 1 { return "yesterday" }
        if days < 30 { return "\(days) days ago" }
        return String(CommandLineTool.timestamp(date, seconds: false, timeZone: timeZone).prefix(10))
    }

    /// "2025-12-06 04:46 (1 hour ago)".
    static func when(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        "\(CommandLineTool.timestamp(date, seconds: false, timeZone: timeZone)) (\(ago(date, now: now, timeZone: timeZone)))"
    }

    /// When a subscription was last updated, as the pages' Updated column says: "Failed", "Not yet", "1 hour ago".
    static func updated(_ subscription: Subscription, now: Date, timeZone: TimeZone) -> String {
        if subscription.lastError != nil { return "Failed" }
        return subscription.lastUpdated.map { ago($0, now: now, timeZone: timeZone) } ?? "Not yet"
    }

    /// How a subscription's downloads go, in a line: "2025-12-06 04:46 (1 hour ago)", "Couldn’t update just now: …",
    /// "Waiting to be downloaded".
    static func status(_ subscription: Subscription, now: Date, timeZone: TimeZone) -> String {
        if let error = subscription.lastError {
            let when = subscription.lastChecked.map { " " + ago($0, now: now, timeZone: timeZone) } ?? ""
            let kept = subscription.lastUpdated.map { " It keeps what it downloaded \(ago($0, now: now, timeZone: timeZone)), and tries again later." }
                ?? " It’s tried again later."
            return "Couldn’t update\(when): \(error)\(kept)"
        }
        return subscription.lastUpdated.map { when($0, now: now, timeZone: timeZone) } ?? "Waiting to be downloaded"
    }

    /// "on" or "off", in color on a terminal.
    static func state(_ isOn: Bool, style: TextStyle) -> String { isOn ? style.green("on") : style.dim("off") }

    /// A cell of a table's On column colored: green on, dim off. For `TextTable.render`'s `color`.
    static func stateCell(_ text: String, style: TextStyle) -> String {
        text.hasPrefix("on") ? style.green(text) : style.dim(text)
    }

    // MARK: Rules

    /// A rule as a line of a profile's or a group's rules: what it does, then whether it's off, waits for review or
    /// lasts a while, and its group or profile when it's worth saying.
    static func ruleText(_ rule: Rule, library: RuleLibrary, showsGroup: Bool, showsProfile: Bool, timeZone: TimeZone) -> String {
        var notes: [String] = []
        if showsGroup, let group = library.group(rule.groupID) { notes.append("group \(group.name)") }
        if showsProfile, let profile = library.profile(rule.profileID) { notes.append("in \(profile.name)") }
        switch rule.lifetime {
        case .forever: break
        case let .until(end): notes.append("until \(CommandLineTool.timestamp(end, seconds: false, timeZone: timeZone))")
        case .untilQuit: notes.append("until the app quits")
        case .untilLogout: notes.append("until logout")
        case .untilRestart: notes.append("until restart")
        }
        if !rule.isEnabled { notes.append("off") }
        if rule.needsReview { notes.append("to review") }
        return notes.isEmpty ? rule.sentence : "\(rule.sentence)  [\(notes.joined(separator: ", "))]"
    }

    /// Rules as a table: their IDs to type back, and what each does in its verdict's color.
    static func rulesTable(_ rules: [Rule], library: RuleLibrary, showsGroup: Bool, showsProfile: Bool, context: CommandContext) -> String {
        let table = TextTable([.init("ID"), .init("Rule")], rows: rules.map { rule in
            [ToolLookup.shortID(rule.id), ruleText(rule, library: library, showsGroup: showsGroup, showsProfile: showsProfile, timeZone: context.timeZone)]
        })
        let style = context.output.style
        return table.render(style: style) { row, column, text in
            guard column == 1 else { return text }
            let rule = rules[row]
            guard rule.isEnabled else { return style.dim(text) }
            switch rule.action {
            case .allow: return style.green(text)
            case .deny: return style.red(text)
            case .ask: return style.orange(text)
            case .hide, .notify, .playSound: return text
            }
        }
    }

    static func ruleItem(_ rule: Rule) -> LibraryRuleItem {
        LibraryRuleItem(id: rule.id, sentence: rule.sentence, action: rule.action.rawValue, isEnabled: rule.isEnabled, needsReview: rule.needsReview,
                        until: rule.lifetime.endDate, isTemporary: rule.lifetime.isTemporary, groupID: rule.groupID, profileID: rule.profileID)
    }

    // MARK: Subscriptions

    static func subscriptionInfo(_ subscription: Subscription) -> LibrarySubscriptionInfo {
        LibrarySubscriptionInfo(url: subscription.url, every: subscription.interval.rawValue, lastUpdated: subscription.lastUpdated,
                                lastChecked: subscription.lastChecked, lastError: subscription.lastError)
    }

    /// Every blocklist and subscribed group, as the filter downloads them: blocklists first.
    static func subscriptions(_ library: RuleLibrary, rules: [Rule]) -> [CommandLineTool.SubscriptionItem] {
        (try? CommandLineTool.subscriptions(named: [], in: library, rules: rules)) ?? []
    }

    /// How long `update` waits for the downloads: the filter gives each a minute to answer, and a few more to download
    /// and read.
    static let longestUpdate: Duration = .seconds(150)

    /// Downloads these now (`everything`: every blocklist and subscribed group, as the filter takes an empty list),
    /// waiting for each to be tried and writing how each went as it comes, as the first `blocklists update` did. Stops
    /// waiting after `longestUpdate`, or at Ctrl-C, saying which are still downloading; fails when not every one was
    /// updated. `listCommand` shows how they went later ("blocklists").
    static func download(_ items: [CommandLineTool.SubscriptionItem], everything: Bool, listCommand: String, context: CommandContext,
                         filter: FilterConnection) async throws {
        let output = context.output
        guard !items.isEmpty else {
            output.show(LibraryUpdateReport(results: []), "There are no blocklists or subscribed rule groups to update.")
            return
        }
        for item in items where !item.isEnabled { output.note("\(item.name) is off, so it isn’t downloaded.") }
        let wanted = items.filter(\.isEnabled)
        guard !wanted.isEmpty else { throw CommandLineError(.failure, "Nothing was downloaded: \(items.count == 1 ? "it’s" : "they’re") off.") }
        if context.isDryRun {
            output.wouldChange("download \(CommandLineTool.list(wanted.map { quoted($0.name) })) now",
                               LibraryUpdateReport(results: items.map { LibraryUpdateResult($0, result: $0.isEnabled ? "downloading" : "off") }))
            return
        }
        let started = context.now
        try await filter.perform(.updateSubscriptions(everything ? [] : wanted.map(\.id)))
        output.note("Downloading \(CommandLineTool.count(wanted.count, "list"))…")
        var waiting = wanted.map(\.id)
        var results: [UUID: LibraryUpdateResult] = [:]
        let interrupted = LibraryFlag()
        let interrupts = context.environment.interrupts()
        let listener = Task {
            for await _ in interrupts {
                interrupted.set()
                return
            }
        }
        defer { listener.cancel() }
        let clock = ContinuousClock()
        let start = clock.now
        while true {
            let current = subscriptions(try await filter.library(), rules: try await filter.rules())
            for id in waiting {
                guard let item = current.first(where: { $0.id == id }) else {
                    waiting.removeAll { $0 == id }
                    let name = wanted.first { $0.id == id }?.name ?? ToolLookup.shortID(id)
                    output.text("\(name) was deleted while it downloaded.")
                    results[id] = wanted.first { $0.id == id }.map { LibraryUpdateResult($0, result: "failed", error: "It was deleted.") }
                    continue
                }
                guard let line = CommandLineTool.updateResult(item, since: started) else { continue }
                waiting.removeAll { $0 == id }
                results[id] = LibraryUpdateResult(item, result: item.subscription.lastError == nil ? "updated" : "failed")
                output.text(line)
            }
            if waiting.isEmpty || interrupted.isSet || clock.now - start >= longestUpdate { break }
            // A second between looks; Ctrl-C ends the wait within a tenth of one.
            for _ in 0..<10 where !interrupted.isSet { try await Task.sleep(for: .milliseconds(100)) }
        }
        for id in waiting {
            guard let item = wanted.first(where: { $0.id == id }) else { continue }
            output.text("\(item.name) is still downloading: “guarddog \(listCommand)” shows how it went.")
            results[id] = LibraryUpdateResult(item, result: "downloading")
        }
        output.json(LibraryUpdateReport(results: items.map { results[$0.id] ?? LibraryUpdateResult($0, result: "off") }))
        if results.values.contains(where: { $0.result != "updated" }) { throw CommandLineError(.failure, "Not every list was updated.") }
    }
}

/// Set once, from any thread: Ctrl-C was pressed.
final class LibraryFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}

// MARK: JSON

/// A rule, as a profile's or a group's rules list it with --json.
struct LibraryRuleItem: Codable, Equatable, Sendable {
    var id: UUID
    /// What it does: "Deny Safari to connect to video.example.org".
    var sentence: String
    /// allow, deny, ask, hide, notify or playSound.
    var action: String
    var isEnabled: Bool
    var needsReview: Bool
    /// When it ends, for a rule that lasts until a time.
    var until: Date?
    /// It lasts a while (a time, until the app quits, until logout or restart), not forever.
    var isTemporary: Bool
    var groupID: UUID?
    var profileID: UUID?
}

/// A subscription: where it comes from, how often, and how its downloads went.
struct LibrarySubscriptionInfo: Codable, Equatable, Sendable {
    var url: URL
    /// hourly, daily or weekly.
    var every: String
    var lastUpdated: Date?
    var lastChecked: Date?
    /// Why the last try failed; absent when it worked.
    var lastError: String?
}

/// A blocklist or a rule group, named.
struct LibraryListRef: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    /// Whether the list (or group) is on.
    var isEnabled: Bool
}

/// How an update went for one list.
struct LibraryUpdateResult: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    /// blocklist or group.
    var kind: String
    /// updated, failed, downloading (still, when guarddog stopped waiting) or off (not downloaded).
    var result: String
    var entries: Int
    /// A subscribed group's rules.
    var rules: Int?
    var error: String?
    var checked: Date?

    init(_ item: CommandLineTool.SubscriptionItem, result: String, error: String? = nil) {
        id = item.id
        name = item.name
        kind = item.ruleCount == nil ? "blocklist" : "group"
        self.result = result
        entries = item.entryCount
        rules = item.ruleCount
        self.error = error ?? (result == "failed" ? item.subscription.lastError : nil)
        checked = item.subscription.lastChecked
    }
}

/// What `groups update` and `blocklists update` write with --json.
struct LibraryUpdateReport: Codable, Equatable, Sendable {
    var results: [LibraryUpdateResult]
}

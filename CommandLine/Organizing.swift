import Foundation
import GuardDogKit

// `settings`, `groups`, `blocklists`, `alerts`, `answer` and `syslog`: the requests they send, and what they print.

extension Commands {
    /// `settings`: lists them, shows some, changes one, or puts some back. A change goes to the filter whole, so
    /// Settings ▸ Security's lock applies to it as to the app's.
    static func settings(_ action: GuardDogCommand.SettingsAction, _ filter: FilterClient) async throws {
        let current = try await filter.settings()
        switch action {
        case .list:
            Console.out(CommandLineTool.settingsText(SettingsKeys.entries(current)))
        case let .get(keys):
            var entries: [SettingsKeys.Entry] = []
            for key in keys { entries += try SettingsKeys.entries(key, in: current) }
            Console.out(CommandLineTool.settingsText(entries))
        case let .set(key, value):
            let changed = try CommandLineTool.settings(current, setting: key, to: value)
            try await change(current, to: changed, keys: [key], filter)
        case let .reset(keys):
            let changed = try CommandLineTool.settings(current, resetting: keys)
            try await change(current, to: changed, keys: keys, filter)
        }
    }

    private static func change(_ current: FilterSettings, to changed: FilterSettings, keys: [String], _ filter: FilterClient) async throws {
        var entries: [SettingsKeys.Entry] = []
        for key in keys { entries += try SettingsKeys.entries(key, in: changed) }
        guard changed != current else {
            Console.out(CommandLineTool.settingsText(entries))
            Console.note("Nothing changed: \(keys.count == 1 ? "it was" : "they were") already so.")
            return
        }
        try await filter.perform(.setSettings(changed))
        Console.out(CommandLineTool.settingsText(entries))
    }

    /// `groups`: lists the rule groups, or turns one on or off.
    static func groups(_ action: GuardDogCommand.LibraryAction, _ filter: FilterClient) async throws {
        let library = try await filter.library()
        switch action {
        case .list:
            Console.out(CommandLineTool.groupsText(library, rules: try await filter.rules()))
        case let .setEnabled(name, on):
            var group = try CommandLineTool.group(named: name, in: library)
            guard group.isEnabled != on else {
                Console.out("\(group.name) is already \(on ? "on" : "off").")
                return
            }
            group.isEnabled = on
            try await filter.perform(.saveGroup(group))
            Console.out("\(group.name) is \(on ? "on" : "off") now.")
        case .update:
            throw CommandLineError(.misuse, "Rule groups are updated with “guarddog blocklists update”.")
        }
    }

    /// `blocklists`: lists them, turns one on or off, or downloads them now and says how each went.
    static func blocklists(_ action: GuardDogCommand.LibraryAction, _ filter: FilterClient) async throws {
        let library = try await filter.library()
        switch action {
        case .list:
            Console.out(CommandLineTool.blocklistsText(library))
        case let .setEnabled(name, on):
            var list = try CommandLineTool.blocklist(named: name, in: library)
            guard list.isEnabled != on else {
                Console.out("\(list.name) is already \(on ? "on" : "off").")
                return
            }
            list.isEnabled = on
            try await filter.perform(.saveBlocklist(list))
            Console.out("\(list.name) is \(on ? "on" : "off") now.")
        case let .update(names):
            try await update(names, library: library, filter)
        }
    }

    /// How long `blocklists update` waits for the downloads: the filter gives each a minute to answer, and a few more to
    /// download and read.
    private static let longestUpdate: TimeInterval = 150

    private static func update(_ names: [String], library: RuleLibrary, _ filter: FilterClient) async throws {
        let items = try CommandLineTool.subscriptions(named: names, in: library, rules: try await filter.rules())
        guard !items.isEmpty else {
            Console.out("There are no blocklists or subscribed rule groups to update.")
            return
        }
        for item in items where !item.isEnabled { Console.note("\(item.name) is off, so it isn’t downloaded.") }
        let wanted = items.filter(\.isEnabled)
        guard !wanted.isEmpty else { throw CommandLineError(.failure, "Nothing was downloaded: \(items.count == 1 ? "it’s" : "they’re") off.") }
        let started = Date()
        try await filter.perform(.updateSubscriptions(names.isEmpty ? [] : wanted.map(\.id)))
        Console.note("Downloading \(CommandLineTool.count(wanted.count, "list"))…")
        var waiting = Set(wanted.map(\.id))
        var failed = false
        while !waiting.isEmpty, Date().timeIntervalSince(started) < longestUpdate {
            try await Task.sleep(for: .seconds(1))
            let now = try CommandLineTool.subscriptions(named: [], in: try await filter.library(), rules: try await filter.rules())
            for item in now where waiting.contains(item.id) {
                guard let result = CommandLineTool.updateResult(item, since: started) else { continue }
                waiting.remove(item.id)
                if item.subscription.lastError != nil { failed = true }
                Console.out(result)
            }
        }
        for item in wanted where waiting.contains(item.id) {
            Console.out("\(item.name) is still downloading: “guarddog blocklists” shows how it went.")
        }
        if failed || !waiting.isEmpty { throw CommandLineError(.failure, "Not every list was updated.") }
    }

    /// `alerts`: the connections waiting for an answer, numbered. The list is kept a while, so `answer` answers the one
    /// listed under a number even when others come or go.
    static func listAlerts(_ filter: FilterClient) async throws {
        guard case let .alerts(alerts) = try await filter.send(.alerts) else { throw CommandLineError.unexpectedAnswer }
        Console.out(CommandLineTool.alertsText(alerts))
        AlertListingFile.save(CommandLineTool.AlertListing(listed: Date(), ids: CommandLineTool.numbered(alerts).map(\.id)))
    }

    /// `answer`: answers an alert as its window would, making the rule it says.
    static func answer(_ choice: GuardDogCommand.AlertChoice, _ filter: FilterClient) async throws {
        guard case let .alerts(alerts) = try await filter.send(.alerts) else { throw CommandLineError.unexpectedAnswer }
        let alert = try CommandLineTool.alert(number: choice.number, listing: AlertListingFile.load(), current: alerts)
        let answer = try CommandLineTool.answer(choice, to: alert, settings: try await filter.settings())
        try await filter.perform(.answer(answer))
        Console.out(CommandLineTool.answerText(answer, alert: alert, library: try await filter.library()))
    }
}

/// The alerts `guarddog alerts` listed last, in the person's own temporary folder.
enum AlertListingFile {
    private static var url: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("guarddog-alerts-\(getuid()).json")
    }

    static func save(_ listing: CommandLineTool.AlertListing) {
        try? JSONEncoder().encode(listing).write(to: url, options: .atomic)
    }

    /// The listing, while it's fresh.
    static func load(now: Date = Date()) -> CommandLineTool.AlertListing? {
        guard let data = try? Data(contentsOf: url), let listing = try? JSONDecoder().decode(CommandLineTool.AlertListing.self, from: data),
              listing.isFresh(at: now) else { return nil }
        return listing
    }
}

/// `syslog`: GuardDog's messages, read with macOS's own log tool.
enum SystemLog {
    static let tool = "/usr/bin/log"

    /// Becomes macOS's log tool, so its output, Ctrl-C and exit status are the command's. Returns only by throwing.
    static func run(_ request: GuardDogCommand.SystemLogRequest) throws -> Never {
        let arguments = [tool] + CommandLineTool.systemLogArguments(request)
        let argv = arguments.map { strdup($0) } + [nil]
        execv(tool, argv)
        let reason = String(cString: strerror(errno))
        throw CommandLineError(.failure, "macOS’s log tool couldn’t be run: \(reason).")
    }
}

import Foundation
import GuardDogKit

/// What each command does: the requests it sends, and what it prints of the answers.
enum Commands {
    /// Runs a command, and returns its exit status: 0 when it worked, 1 when it failed, 2 when it wasn't allowed.
    static func run(_ command: GuardDogCommand) async -> Int32 {
        do {
            try await perform(command)
            return 0
        } catch {
            return Console.report(error)
        }
    }

    private static func perform(_ command: GuardDogCommand) async throws {
        switch command {
        case .help:
            Console.out(CommandLineTool.usage)
            return
        case .version:
            Console.out(CommandLineTool.versionText(Bundle.main.infoDictionary))
            return
        case let .syslog(request):
            // macOS's log, read with its own tool: the filter isn't asked.
            try SystemLog.run(request)
        default:
            break
        }
        let isCapture = if case .capture = command { true } else { false }
        let filter = try await FilterClient.connect(keepsEveryEvent: isCapture)
        switch command {
        case .help, .version, .syslog:
            break
        case .status:
            guard case let .status(status) = try await filter.send(.status) else { throw CommandLineError.unexpectedAnswer }
            let settings = try await filter.settings()
            Console.out(CommandLineTool.statusText(status, settings: settings, library: try await filter.library()))
        case let .mode(mode):
            try await setMode(mode, filter)
        case let .filter(change):
            var settings = try await filter.settings()
            if let change {
                settings.filterSwitch = CommandLineTool.filterSwitch(change)
                try await filter.perform(.setSettings(settings))
            }
            Console.out(CommandLineTool.switchText(settings.filterSwitch))
        case let .profile(choice):
            try await profile(choice, filter)
        case let .rules(action):
            try await rules(action, filter)
        case .log(follow: false):
            let now = Date()
            let query = LogQuery(interval: DateInterval(start: now.addingTimeInterval(-CommandLineTool.recentSpan), end: now),
                                 limit: CommandLineTool.recentLimit)
            guard case let .log(connections) = try await filter.send(.log(query)) else { throw CommandLineError.unexpectedAnswer }
            Console.out(connections.isEmpty ? "No connections in the last day." : CommandLineTool.logText(connections))
        case .log(follow: true):
            try await follow(filter)
        case let .traffic(interval):
            guard case let .history(hosts) = try await filter.send(.history(HistoryQuery(interval: interval))) else {
                throw CommandLineError.unexpectedAnswer
            }
            Console.write(Data(CommandLineTool.trafficCSV(hosts).utf8))
        case let .backup(path):
            guard case let .backup(backup) = try await filter.send(.backup) else { throw CommandLineError.unexpectedAnswer }
            try write(try backup.encoded(), to: path)
            Console.out("Backed up \(CommandLineTool.backupSummary(backup)) to \(path).")
        case let .restore(path):
            let backup: FilterBackup
            do {
                backup = try FilterBackup.read(try read(path))
            } catch let error as CommandLineError {
                throw error
            } catch {
                throw CommandLineError(.failure, "\(path) can’t be restored. \(error.localizedDescription)")
            }
            try await filter.asAdministrator(right: CommandLineTool.restoreRight, prompt: CommandLineTool.restorePrompt) { authorization in
                try await filter.perform(.restore(backup, authorization: authorization))
            }
            Console.out("Restored \(CommandLineTool.backupSummary(backup)) from \(path).")
        case .dns(log: false):
            guard case let .dnsStatus(report) = try await filter.send(.dnsStatus) else { throw CommandLineError.unexpectedAnswer }
            Console.out(CommandLineTool.dnsStatusText(report))
        case .dns(log: true):
            guard case let .dnsLog(entries) = try await filter.send(.dnsLog(DNSLogQuery(limit: CommandLineTool.recentLimit))) else {
                throw CommandLineError.unexpectedAnswer
            }
            Console.out(entries.isEmpty ? "No lookups yet." : CommandLineTool.dnsLogText(entries))
        case let .settings(action):
            try await settings(action, filter)
        case let .groups(action):
            try await groups(action, filter)
        case let .blocklists(action):
            try await blocklists(action, filter)
        case .alerts:
            try await listAlerts(filter)
        case let .answer(choice):
            try await answer(choice, filter)
        case .trafficFollow:
            try await followTraffic(filter)
        case let .capture(capture):
            try await CaptureRun.run(capture, filter)
        }
    }

    /// `mode`: shows the mode, or sets it (and marks it chosen).
    private static func setMode(_ mode: FilterMode?, _ filter: FilterClient) async throws {
        let settings = try await filter.settings()
        guard let mode else {
            Console.out(CommandLineTool.modeText(settings.mode))
            return
        }
        let changed = CommandLineTool.settings(settings, withMode: mode)
        guard changed != settings else {
            Console.out("The mode is already \(mode.title).")
            return
        }
        try await filter.perform(.setSettings(changed))
        Console.out("The mode is now \(mode.title).")
    }

    private static func profile(_ choice: GuardDogCommand.ProfileChoice, _ filter: FilterClient) async throws {
        switch choice {
        case .show:
            let settings = try await filter.settings()
            Console.out(CommandLineTool.activeProfileText(try await filter.library(), active: settings.activeProfileID))
        case .list:
            let settings = try await filter.settings()
            Console.out(CommandLineTool.profileList(try await filter.library(), active: settings.activeProfileID))
        case .allOff:
            try await filter.perform(.activateProfile(nil))
            Console.out("Every profile is off now.")
        case let .activate(name):
            let profile = try CommandLineTool.profile(named: name, in: try await filter.library())
            try await filter.perform(.activateProfile(profile.id))
            Console.out("\(profile.name) is on now.")
        }
    }

    private static func rules(_ action: GuardDogCommand.RulesAction, _ filter: FilterClient) async throws {
        switch action {
        case .list:
            let rules = try await filter.rules()
            Console.out(CommandLineTool.rulesText(rules, library: try await filter.library()))
        case let .export(path):
            let rules = CommandLineTool.exportableRules(try await filter.rules(), library: try await filter.library())
            guard !rules.isEmpty else { throw CommandLineError(.failure, "There are no rules of your own to export.") }
            let data = try RuleFile.export(rules, name: CommandLineTool.exportName)
            if let path {
                try write(data, to: path)
                Console.out("Exported \(CommandLineTool.count(rules.count, "rule")) to \(path).")
            } else {
                Console.write(data + Data("\n".utf8))
            }
        case let .import(path):
            let file: RuleFile
            do {
                file = try RuleFile.read(try read(path))
            } catch let error as CommandLineError {
                throw error
            } catch {
                throw CommandLineError(.failure, "\(path) can’t be imported. \(error.localizedDescription)")
            }
            let changes = CommandLineTool.importChanges(file, groupName: CommandLineTool.importGroupName(file, path: path))
            try await filter.perform(.changeRules(changes))
            Console.out(CommandLineTool.importSummary(changes, file: file))
        case let .updateAppGroups(named):
            let library = try await filter.library()
            let kinds = CommandLineTool.appGroupKinds(named: named, library: library)
            guard !kinds.isEmpty else { throw CommandLineError(.failure, CommandLineTool.noAppGroups) }
            let apps = InstalledApps.scan()
            let updates = CommandLineTool.appGroupUpdates(kinds, apps: apps, existing: try await filter.rules(), library: library)
            let changes = CommandLineTool.combined(updates)
            // The same way as any change to the rules: an administrator first when Settings ▸ Security locks them.
            if !changes.isEmpty { try await filter.perform(.changeRules(changes)) }
            Console.out(CommandLineTool.appGroupsText(updates))
        }
    }

    /// `log --follow`: each connection as it starts, until Ctrl-C (or until the filter stops).
    private static func follow(_ filter: FilterClient) async throws {
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { exit(0) }
        interrupt.resume()
        try await filter.perform(.subscribe(true))
        Console.note("Showing each new connection as it starts. Press Ctrl-C to stop.")
        for await batch in filter.events {
            for case let .opened(facts, verdict) in batch {
                Console.out(CommandLineTool.eventLine(facts, verdict: verdict))
            }
        }
        interrupt.cancel()
        throw CommandLineError(.failure, "The connection to GuardDog’s network filter ended.")
    }

    /// `traffic --follow`: a line of CSV for each connection as it closes (or is denied), until Ctrl-C (or until the
    /// filter stops). The connections open as it starts are written as they close too.
    private static func followTraffic(_ filter: FilterClient) async throws {
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { exit(0) }
        interrupt.resume()
        try await filter.perform(.subscribe(true))
        var follower = CommandLineTool.TrafficFollower()
        if case let .snapshot(records) = try await filter.send(.snapshot) { follower.seed(records) }
        Console.out(CommandLineTool.followColumns.joined(separator: ","))
        Console.note("Writing each connection as it closes. Press Ctrl-C to stop.")
        for await batch in filter.events {
            for line in follower.lines(for: batch) { Console.out(line) }
        }
        interrupt.cancel()
        throw CommandLineError(.failure, "The connection to GuardDog’s network filter ended.")
    }

    static func read(_ path: String) throws -> Data {
        do {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw CommandLineError(.failure, error.localizedDescription)
        }
    }

    static func write(_ data: Data, to path: String) throws {
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw CommandLineError(.failure, error.localizedDescription)
        }
    }
}

/// Standard output for what a command says, standard error for why it stopped.
enum Console {
    /// Text, on a line of its own.
    static func out(_ text: String) {
        write(Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }

    static func write(_ data: Data) {
        try? FileHandle.standardOutput.write(contentsOf: data)
    }

    /// A message beside the output, on standard error, so the output stays as it is.
    static func note(_ text: String) {
        try? FileHandle.standardError.write(contentsOf: Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }

    /// A message on standard error in place of the last one written so, on a line that keeps changing (a capture's
    /// progress); an empty one clears the line.
    static func noteInline(_ text: String) {
        try? FileHandle.standardError.write(contentsOf: Data(("\r\u{1B}[K" + text).utf8))
    }

    /// Says why the command stopped, on standard error, and returns the exit status it stops with.
    static func report(_ error: Error) -> Int32 {
        guard let error = error as? CommandLineError else {
            note(error.localizedDescription)
            return 1
        }
        note(error.message)
        if error.showsUsage { note("\n" + CommandLineTool.usage) }
        return error.exitCode
    }
}

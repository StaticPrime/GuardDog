import Foundation
import Testing
@testable import GuardDogKit

// The System area's commands, run as typed: backups, captures, GuardDog's messages in macOS's log, the administrator
// lock, and `about`. Against the sample filter, and a scripted one for what the sample doesn't do.

// MARK: Helpers

/// What the System tests share.
enum ToolSystem {
    /// The sample for the tests that only read from it, made once: making one takes a while. Tests that change it,
    /// count what it was asked, or capture (a sample's events go to one command) make their own.
    static let shared = SampleChannel(now: ToolHarness.now)

    /// A sample of the test's own, at the harness's time so the times in the output are known. Making one takes a while
    /// (it has a week of history), so the suites that make many run their tests one at a time: made all at once, they
    /// slow the kit's timing test down.
    static func sample(administratorSaysYes: Bool = true) -> SampleChannel {
        SampleChannel(now: ToolHarness.now, administratorSaysYes: administratorSaysYes)
    }

    /// The captures a command asked for.
    static func captures(_ requests: [FilterRequest]) -> [CaptureRequest] {
        requests.compactMap { if case let .startCapture(request) = $0 { request } else { nil } }
    }

    /// How many times a command asked to stop a capture.
    static func stops(_ requests: [FilterRequest]) -> Int {
        requests.filter { if case .stopCapture = $0 { true } else { false } }.count
    }

    /// The restores a command asked for.
    static func restores(_ requests: [FilterRequest]) -> [FilterRequest] {
        requests.filter {
            switch $0 {
            case .restore, .restoreBackup: true
            default: false
            }
        }
    }

    /// The sample's own backups, newest first.
    static func kept(_ sample: SampleChannel) -> [BackupInfo] {
        guard case let .backups(list) = sample.answer(.backups) else { return [] }
        return list.sorted { $0.created > $1.created }
    }

    /// The sample's rules, groups, blocklists, profiles and settings, as a backup has them: its own rules, not those of
    /// the groups it subscribes to (they're downloaded again).
    static func backup(_ sample: SampleChannel) -> FilterBackup? {
        if case let .backup(backup) = sample.answer(.backup) { backup } else { nil }
    }

    /// How many rules of its own the sample has.
    static func ownRules(_ sample: SampleChannel) -> Int { backup(sample)?.rules.count ?? -1 }

    /// The sample's rules and settings as a backup made an hour ago, with only its first `rules` rules, in a file of a
    /// folder of its own.
    static func backupFile(_ sample: SampleChannel, rules: Int) throws -> (path: String, backup: FilterBackup) {
        guard case let .backup(current) = sample.answer(.backup) else { throw CommandLineError.unexpectedAnswer }
        let backup = FilterBackup(created: ToolHarness.now.addingTimeInterval(-3_600), appVersion: "1.0.0 (2)",
                                  rules: Array(current.rules.prefix(rules)), library: current.library, settings: current.settings)
        let url = ToolHarness.folder().appendingPathComponent("earlier.guarddogbackup")
        try backup.encoded().write(to: url)
        return (url.path, backup)
    }

    /// A pcap file's packets.
    static func packets(_ path: String) throws -> [PcapPacket] {
        try PcapFile.read(Data(contentsOf: URL(fileURLWithPath: path))).packets
    }

    /// A filter that has seen nothing, answering a capture's requests with ok (and asking to stop with `stop`).
    static func captureFilter(stop: FilterResponse = .ok) -> ScriptedChannel {
        ScriptedChannel { request in
            switch request {
            case .snapshot: .snapshot([])
            case .log: .log([])
            case .stopCapture: stop
            default: .ok
            }
        }
    }

    /// Settings with Settings ▸ Security locking changes to rules.
    static func lockingRules() -> FilterSettings {
        var settings = FilterSettings()
        settings.security.locksRules = true
        return settings
    }
}

/// Set once, read from anywhere.
final class ToolSystemFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// A command left running, as a person leaves `capture` running at a terminal, with Ctrl-C pressed when the test says.
final class ToolSystemRunning: Sendable {
    let console: MemoryConsole
    private let press: AsyncStream<Void>.Continuation
    private let ended: ToolSystemFlag
    private let task: Task<ToolRun, Never>

    init(_ line: String, channel: any FilterChannel, now: Date = ToolHarness.now, console: MemoryConsole = MemoryConsole(),
         apps: [ProcessIdentity] = []) {
        let (interrupts, press) = AsyncStream.makeStream(of: Void.self)
        let ended = ToolSystemFlag()
        self.console = console
        self.press = press
        self.ended = ended
        task = Task {
            let run = await ToolHarness.run(line, channel: channel, console: console, now: now, apps: apps, interrupts: { interrupts })
            ended.set()
            return run
        }
    }

    /// Ctrl-C.
    func ctrlC() { press.yield() }

    /// Waits until `condition` holds, or the command has ended (the test's checks then say what went wrong): ten
    /// seconds at most.
    func wait(until condition: (MemoryConsole) -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while !condition(console), !ended.isSet, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// What the command did, once it ends.
    var run: ToolRun {
        get async { await task.value }
    }
}

/// The calls a command made to macOS's log tool.
final class ToolSystemLogCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []

    var all: [[String]] { lock.withLock { calls } }
    func record(_ arguments: [String]) { lock.withLock { calls.append(arguments) } }
}

// What the commands write with --json, read back.

private struct Contents: Decodable, Equatable {
    var rules: Int
    var groups: Int
    var blocklists: Int
    var profiles: Int
    var networks: Int
}

private struct BackupReport: Decodable {
    var file: String
    var created: Date
    var appVersion: String
    var contents: Contents
}

private struct BackupItem: Decodable {
    var name: String
    var file: String
    var created: Date
    var size: Int
    var beforeRestore: Bool
}

private struct RestoreReport: Decodable {
    struct Described: Decodable {
        var source: String
        var file: String?
        var name: String?
        var created: Date
        var appVersion: String?
        var size: Int?
        var contents: Contents?
        var mode: String?
    }

    var restored: Bool
    var backup: Described
    var replaced: Contents
}

private struct RestoreDryRun: Decodable {
    var dryRun: Bool
    var wouldChange: RestoreReport
}

private struct LockState: Decodable {
    struct Locks: Decodable {
        var rules: Bool
        var rulesForEveryone: Bool
        var switching: Bool
        var settings: Bool
        var commandLine: Bool
    }

    var locks: Locks
    var isLocking: Bool
    var asRoot: Bool
}

private struct CaptureLine: Decodable {
    var event: String
    var app: String
    var file: String
    var connections: Int
    var bytes: UInt64
    var until: Date?
    var includesOthers: Bool?
    var complete: Bool?
}

private struct AboutReport: Decodable {
    struct Program: Decodable {
        struct Lately: Decodable {
            var connections: Int
            var open: Int
        }

        var source: String
        var name: String
        var note: String?
        var signer: String?
        var signedBy: String?
        var teamID: String?
        var signingID: String?
        var bundleID: String?
        var codeID: String?
        var kind: String?
        var path: String?
        var key: String?
        var lately: Lately?
    }

    struct Server: Decodable {
        struct Visit: Decodable {
            var app: String
            var connections: Int
        }

        var host: String
        var about: String?
        var ifDenied: String?
        var isAddress: Bool
        var lately: [Visit]
    }

    var query: String
    var programs: [Program]
    var server: Server?
}

// MARK: backup

struct ToolSystemBackupTests {
    @Test("backup saves everything to the file given, says what it holds, and the file reads back as a backup")
    func toFile() async throws {
        let sample = ToolSystem.shared
        let path = ToolHarness.folder().appendingPathComponent("mine.guarddogbackup").path
        let run = await ToolHarness.run("backup '\(path)'", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let backup = try FilterBackup.read(Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(backup.rules.count == ToolSystem.ownRules(sample))
        #expect(backup.library.profiles.count == sample.library.profiles.count)
        #expect(run.output == "Backed up \(CommandLineTool.backupSummary(backup)) to \(path).\n")
        #expect(run.error.isEmpty)
    }

    @Test("given a folder, the backup goes in it named for its day, as File ▸ Back Up… names it")
    func toFolder() async throws {
        let folder = ToolHarness.folder()
        let run = await ToolHarness.run("backup '\(folder.path)'", sample: ToolSystem.shared)
        #expect(run.status == 0, "\(run.error)")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let name = try #require(files.first)
        #expect(files.count == 1)
        let backup = try FilterBackup.read(Data(contentsOf: folder.appendingPathComponent(name)))
        #expect(name == ToolCommands.SystemBackup.defaultName(for: backup.created, timeZone: ToolHarness.utc))
        #expect(run.output.hasSuffix(" to \(folder.appendingPathComponent(name).path).\n"))
        #expect(ToolCommands.SystemBackup.defaultName(for: ToolHarness.now, timeZone: ToolHarness.utc) == "GuardDog Backup 2025-12-06.guarddogbackup")
    }

    @Test("- writes the backup itself to the output, and what it holds beside it on standard error")
    func toOutput() async throws {
        let sample = ToolSystem.shared
        let run = await ToolHarness.run("backup -", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let backup = try FilterBackup.read(run.data)
        #expect(backup.rules.count == ToolSystem.ownRules(sample))
        #expect(run.output.isEmpty)
        #expect(run.error == "Backed up \(CommandLineTool.backupSummary(backup)) to the output.\n")
        let json = await ToolHarness.run("--json backup -", sample: sample)
        #expect(json.status == 0 && json.output.isEmpty && json.error.isEmpty)
        #expect((try? FilterBackup.read(json.data)) != nil)
    }

    @Test("--json says where the backup went and what it holds; --dry-run is refused, as nothing changes; a file that can't be written says so")
    func jsonAndErrors() async throws {
        let sample = ToolSystem.shared
        let path = ToolHarness.folder().appendingPathComponent("b.guarddogbackup").path
        let report = try await ToolHarness.run("backup '\(path)' --json", sample: sample).decoded(BackupReport.self)
        #expect(report.file == path)
        #expect(report.appVersion == "1.0.0 (1)")
        let backup = try #require(ToolSystem.backup(sample))
        #expect(report.contents == Contents(rules: backup.rules.count, groups: backup.library.groups.count,
                                            blocklists: backup.library.blocklists.count, profiles: backup.library.profiles.count,
                                            networks: backup.library.networks.count))
        #expect(report.contents.rules > 0 && report.contents.profiles > 0)
        let dryRun = await ToolHarness.run("backup --dry-run", sample: sample)
        #expect(dryRun.status == 2 && dryRun.error.contains("doesn’t change anything"))
        let unwritable = await ToolHarness.run("backup /no/such/folder/b.guarddogbackup", sample: sample)
        #expect(unwritable.status == 1 && unwritable.error.hasPrefix("/no/such/folder/b.guarddogbackup can’t be written"))
    }
}

// MARK: backups

struct ToolSystemBackupsTests {
    @Test("backups lists GuardDog's own, newest first, by the names restore takes")
    func list() async throws {
        let sample = ToolSystem.shared
        let kept = ToolSystem.kept(sample)
        #expect(kept.count == 3)
        let run = await ToolHarness.run("backups", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let lines = run.output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        try #require(lines.count > kept.count)
        #expect(lines[0].hasPrefix("Name") && lines[0].contains("Made") && lines[0].contains("Size"))
        for (index, info) in kept.enumerated() {
            let line = lines[index + 1]
            #expect(line.hasPrefix(SystemBackupNames.name(of: info) + " "))
            #expect(line.contains(CommandLineTool.timestamp(info.created, seconds: false, timeZone: ToolHarness.utc)))
            #expect(line.hasSuffix("48 KB"))
        }
        #expect(run.output.hasSuffix("GuardDog backs itself up once a day and keeps the last 7. “guarddog restore <name>” puts one back.\n"))
        let alias = await ToolHarness.run("backups list", sample: sample)
        #expect(alias.output == run.output)

        let items = try await ToolHarness.run("backups --json", sample: sample).decoded([BackupItem].self)
        #expect(items.map(\.file) == kept.map(\.name))
        #expect(items.map(\.name) == kept.map { SystemBackupNames.name(of: $0) })
        #expect(items.map(\.created) == kept.map(\.created))
        #expect(items.allSatisfy { !$0.beforeRestore && $0.size > 48_000 })
    }

    @Test("no backups yet says so; what was in place before the last restore is marked, as before-restore")
    func emptyAndBeforeRestore() async throws {
        let empty = ScriptedChannel { _ in .backups([]) }
        let none = await ToolHarness.run("backups", channel: empty)
        #expect(none.status == 0)
        #expect(none.output == "There are no backups yet: GuardDog makes its first one a while after its network filter starts.\n")
        #expect(try await ToolHarness.run("backups --json", channel: empty).decoded([BackupItem].self).isEmpty)

        let before = BackupInfo(name: BackupStore.beforeRestoreName, created: ToolHarness.now.addingTimeInterval(-600), size: 47_000)
        let daily = BackupInfo(name: "GuardDog 2025-12-05.guarddogbackup", created: ToolHarness.now.addingTimeInterval(-86_400), size: 48_000)
        let channel = ScriptedChannel { _ in .backups([daily, before]) }
        let run = await ToolHarness.run("backups", channel: channel)
        let lines = run.output.split(separator: "\n").map(String.init)
        try #require(lines.count >= 3)
        #expect(lines[1].hasPrefix("before-restore ") && lines[1].contains("What was in place before the last restore"))
        #expect(lines[2].hasPrefix("2025-12-05 ") && !lines[2].contains("What was in place"))
        let items = try await ToolHarness.run("backups --json", channel: channel).decoded([BackupItem].self)
        #expect(items.map(\.name) == ["before-restore", "2025-12-05"])
        #expect(items.map(\.beforeRestore) == [true, false])
    }

    @Test("a backup is found by its name, its file's name with or without the extension, apart from capitals and spaces")
    func names() {
        let daily = BackupInfo(name: "GuardDog 2025-12-05.guarddogbackup", created: ToolHarness.now, size: 1)
        let before = BackupInfo(name: BackupStore.beforeRestoreName, created: ToolHarness.now, size: 1)
        let backups = [daily, before]
        #expect(SystemBackupNames.name(of: daily) == "2025-12-05")
        #expect(SystemBackupNames.name(of: before) == "before-restore")
        for text in ["2025-12-05", "GuardDog 2025-12-05", "guarddog-2025-12-05", "GuardDog 2025-12-05.guarddogbackup", " 2025-12-05 "] {
            #expect(SystemBackupNames.find(text, in: backups) == daily, "\(text)")
        }
        for text in ["before-restore", "Before Restore", "GuardDog Before Restore", BackupStore.beforeRestoreName] {
            #expect(SystemBackupNames.find(text, in: backups) == before, "\(text)")
        }
        #expect(SystemBackupNames.find("2025-12-04", in: backups) == nil)
    }
}

// MARK: restore

// One test at a time: most make a sample of their own (see `ToolSystem.sample`).
@Suite(.serialized) struct ToolSystemRestoreTests {
    @Test("restore puts a backup file in place, with --yes and an administrator's say-so, and says how to undo it")
    func fromFile() async throws {
        let sample = ToolSystem.sample()
        let (path, backup) = try ToolSystem.backupFile(sample, rules: 2)
        let run = await ToolHarness.run("restore '\(path)' --yes", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output == "Restored \(CommandLineTool.backupSummary(backup)) from \(path).\n"
            + "What was in place is kept as before-restore: “guarddog restore before-restore” puts it back.\n")
        #expect(sample.administratorAsked == 1)
        #expect(ToolSystem.ownRules(sample) == 2)
        let restores = ToolSystem.restores(sample.requests)
        #expect(restores.count == 1)
        guard case let .restore(sent, authorization)? = restores.first else {
            Issue.record("no restore was asked for")
            return
        }
        #expect(sent.rules.count == 2 && sent.appVersion == "1.0.0 (2)")
        #expect(authorization == Data("administrator".utf8))
    }

    @Test("restore by name puts back one of GuardDog's own backups, which the filter keeps; --json says which")
    func byName() async throws {
        let sample = ToolSystem.sample()
        let newest = try #require(ToolSystem.kept(sample).first)
        let name = SystemBackupNames.name(of: newest)
        let run = await ToolHarness.run("restore \(name) --yes", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let made = CommandLineTool.timestamp(newest.created, seconds: false, timeZone: ToolHarness.utc)
        #expect(run.output.hasPrefix("Restored the backup GuardDog made \(made).\n"))
        #expect(ToolSystem.restores(sample.requests) == [.restoreBackup(newest.name, authorization: Data("administrator".utf8))])

        let rules = ToolSystem.ownRules(sample)
        let report = try await ToolHarness.run("restore '\(newest.name)' --yes --json", sample: sample).decoded(RestoreReport.self)
        #expect(report.restored)
        #expect(report.backup.source == "kept" && report.backup.name == name && report.backup.size == newest.size)
        #expect(report.backup.created == newest.created && report.backup.contents == nil && report.backup.file == nil)
        #expect(report.replaced.rules == rules)
    }

    @Test("--dry-run says what the backup holds and what it would replace, and changes nothing")
    func dryRun() async throws {
        let sample = ToolSystem.sample()
        let (path, _) = try ToolSystem.backupFile(sample, rules: 2)
        let rules = ToolSystem.ownRules(sample)
        let run = await ToolHarness.run("restore '\(path)' --dry-run", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let lines = run.output.split(separator: "\n").map(String.init)
        try #require(lines.count == 4)
        #expect(lines[0] == "\(path): a backup made 2025-12-06 04:46 by GuardDog 1.0.0 (2).")
        #expect(lines[1].hasPrefix("It holds 2 rules, ") && lines[1].contains("and its settings (the mode: "))
        #expect(lines[2].hasPrefix("In place now: \(rules) rules, "))
        #expect(lines[3] == "Would replace them all with the backup’s. Nothing changed: this was a dry run.")
        #expect(sample.administratorAsked == 0 && ToolSystem.restores(sample.requests).isEmpty && ToolSystem.ownRules(sample) == rules)

        let kept = try #require(ToolSystem.kept(sample).first)
        let keptRun = await ToolHarness.run("restore \(SystemBackupNames.name(of: kept)) --dry-run", sample: sample)
        #expect(keptRun.output.hasPrefix("The backup GuardDog made by itself, "
            + "\(CommandLineTool.timestamp(kept.created, seconds: false, timeZone: ToolHarness.utc)) (48 KB)."))
        let json = try await ToolHarness.run("restore \(SystemBackupNames.name(of: kept)) --dry-run --json", sample: sample)
            .decoded(RestoreDryRun.self)
        #expect(json.dryRun && !json.wouldChange.restored && json.wouldChange.backup.source == "kept")
        #expect(json.wouldChange.replaced.rules == rules)
        let file = try await ToolHarness.run("restore '\(path)' --dry-run --json", sample: sample).decoded(RestoreDryRun.self)
        #expect(file.wouldChange.backup.source == "file" && file.wouldChange.backup.file == path)
        #expect(file.wouldChange.backup.contents?.rules == 2 && file.wouldChange.backup.appVersion == "1.0.0 (2)")
        #expect(ToolSystem.restores(sample.requests).isEmpty && sample.administratorAsked == 0)
    }

    @Test("restore asks first: --yes goes ahead, a person at a terminal answers, and otherwise nothing changes")
    func asksFirst() async throws {
        let sample = ToolSystem.sample()
        let (path, _) = try ToolSystem.backupFile(sample, rules: 2)
        let rules = ToolSystem.ownRules(sample)
        let unasked = await ToolHarness.run("restore '\(path)'", sample: sample)
        #expect(unasked.status == 2 && unasked.error.contains("run the command again with --yes"))
        let no = await ToolHarness.run("restore '\(path)'", sample: sample, console: MemoryConsole(terminal: true, lines: ["n"]))
        #expect(no.status == 1)
        #expect(no.error.hasPrefix("Replace every rule, group, blocklist, profile and setting with the backup’s? [y/N] "))
        #expect(no.error.hasSuffix("Nothing changed.\n"))
        #expect(ToolSystem.ownRules(sample) == rules && sample.administratorAsked == 0 && ToolSystem.restores(sample.requests).isEmpty)
        let yes = await ToolHarness.run("restore '\(path)'", sample: sample, console: MemoryConsole(terminal: true, lines: ["y"]))
        #expect(yes.status == 0, "\(yes.error)")
        #expect(ToolSystem.ownRules(sample) == 2)
    }

    @Test("an administrator who says no leaves everything as it was")
    func refused() async throws {
        let sample = ToolSystem.sample(administratorSaysYes: false)
        let (path, _) = try ToolSystem.backupFile(sample, rules: 2)
        let rules = ToolSystem.ownRules(sample)
        let run = await ToolHarness.run("restore '\(path)' --yes", sample: sample)
        #expect(run.status == 2 && run.error.contains("No administrator’s authorization was given"))
        #expect(sample.administratorAsked == 1 && ToolSystem.restores(sample.requests).isEmpty && ToolSystem.ownRules(sample) == rules)
    }

    @Test("- reads the backup from the input")
    func fromInput() async throws {
        let sample = ToolSystem.sample()
        let (path, backup) = try ToolSystem.backupFile(sample, rules: 3)
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let run = await ToolHarness.run("restore - --yes", sample: sample, console: MemoryConsole(input: data))
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.hasPrefix("Restored \(CommandLineTool.backupSummary(backup)) from the input.\n"))
        #expect(ToolSystem.ownRules(sample) == 3)
        let report = try await ToolHarness.run("restore - --yes --json", sample: sample, console: MemoryConsole(input: data)).decoded(RestoreReport.self)
        #expect(report.backup.source == "input" && report.backup.file == nil && report.backup.contents?.rules == 3)
        let garbage = await ToolHarness.run("restore - --yes", sample: sample, console: MemoryConsole(input: Data("not a backup".utf8)))
        #expect(garbage.status == 1 && garbage.error.hasPrefix("The input can’t be restored."))
    }

    @Test("what can't be restored says why: not a backup, a folder, no such file, no such backup")
    func cantRestore() async throws {
        let sample = ToolSystem.sample()
        let folder = ToolHarness.folder()
        let junk = folder.appendingPathComponent("junk.guarddogbackup")
        try Data("not a backup".utf8).write(to: junk)
        let notBackup = await ToolHarness.run("restore '\(junk.path)' --yes", sample: sample)
        #expect(notBackup.status == 1 && notBackup.error.hasPrefix("\(junk.path) can’t be restored."))
        let isFolder = await ToolHarness.run("restore '\(folder.path)' --yes", sample: sample)
        #expect(isFolder.status == 1 && isFolder.error.hasPrefix("\(folder.path) is a folder"))
        let gone = folder.appendingPathComponent("gone.guarddogbackup").path
        let missing = await ToolHarness.run("restore '\(gone)' --yes", sample: sample)
        #expect(missing.status == 1 && missing.error.hasPrefix("There’s no file \(gone). "))
        let unknown = await ToolHarness.run("restore 1999-01-01 --yes", sample: sample)
        let names = ToolSystem.kept(sample).map { "“\(SystemBackupNames.name(of: $0))”" }
        #expect(unknown.status == 1)
        #expect(unknown.error == "There’s no backup “1999-01-01”, and no file by that name. GuardDog keeps \(CommandLineTool.list(names)).\n")
        let nothingKept = await ToolHarness.run("restore 1999-01-01 --yes", channel: ScriptedChannel { _ in .backups([]) })
        #expect(nothingKept.error.hasSuffix("GuardDog hasn’t made one yet.\n"))
        #expect(ToolSystem.restores(sample.requests).isEmpty && sample.administratorAsked == 0)
    }

    @Test("before-restore undoes the last restore")
    func beforeRestore() async throws {
        let before = BackupInfo(name: BackupStore.beforeRestoreName, created: ToolHarness.now.addingTimeInterval(-600), size: 47_000)
        let current = FilterBackup(created: ToolHarness.now, appVersion: "1.0.0 (3)", rules: [], library: RuleLibrary(), settings: FilterSettings())
        let channel = ScriptedChannel { request in
            switch request {
            case .backups: .backups([before])
            case .backup: .backup(current)
            default: .ok
            }
        }
        let run = await ToolHarness.run("restore before-restore --yes", channel: channel)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.hasPrefix("Restored what was in place before the last restore.\n"))
        #expect(ToolSystem.restores(channel.requests) == [.restoreBackup(BackupStore.beforeRestoreName, authorization: Data("administrator".utf8))])
        let dryRun = await ToolHarness.run("restore 'Before Restore' --dry-run", channel: channel)
        #expect(dryRun.output.hasPrefix("What was in place before the last restore, 2025-12-06 05:36 (47 KB)."))
        #expect(dryRun.output.contains("In place now: 0 rules, 0 groups, 0 blocklists, 0 profiles and 0 networks"))
    }
}

// MARK: capture

// One test at a time: most make a sample of their own (see `ToolSystem.sample`).
@Suite(.serialized) struct ToolSystemCaptureTests {
    @Test("capture records an app's new connections into a pcap file until Ctrl-C, then says what it captured")
    func untilCtrlC() async throws {
        let sample = ToolSystem.sample()
        let file = ToolHarness.folder().appendingPathComponent("safari.pcap").path
        let running = ToolSystemRunning("capture Safari --file '\(file)'", channel: sample, now: sample.now)
        try await running.wait { $0.error.contains("Capturing") }
        #expect(running.console.error == "Capturing the traffic of Safari’s new connections into \(file), until Ctrl-C.\n")
        sample.run(seconds: 60)
        running.ctrlC()
        let run = await running.run
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.hasPrefix("Captured ") && run.output.hasSuffix(" of Safari’s traffic into \(file).\n"))
        #expect(!(try ToolSystem.packets(file)).isEmpty)
        #expect(ToolSystem.stops(sample.requests) == 1)
        let request = try #require(ToolSystem.captures(sample.requests).first)
        #expect(request.target == CaptureTarget(SampleTraffic.safari) && !request.includesOthers)
        #expect(sample.administratorAsked == 0)
    }

    @Test("--for ends the capture by itself; given a folder, the file in it is named for the app and the time")
    func forATime() async throws {
        let sample = ToolSystem.sample()
        let folder = ToolHarness.folder()
        let run = await ToolHarness.run("capture Safari '\(folder.path)' --for 0.2s", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let name = ToolCommands.SystemCapture.defaultName(for: SampleTraffic.safari, at: sample.now, timeZone: ToolHarness.utc)
        #expect(name == "Safari Traffic 2025-12-06 at 05.46.40.pcap")
        let file = folder.appendingPathComponent(name).path
        #expect(run.error == "Capturing the traffic of Safari’s new connections into \(file), for less than a minute, or until Ctrl-C.\n")
        #expect(run.output == "Safari made no new connections the rules let through, so \(file) has none.\n")
        #expect(try ToolSystem.packets(file).isEmpty)
        #expect(ToolSystem.stops(sample.requests) == 1)
    }

    @Test("--file - writes the pcap to the output for a program that reads it: not to a terminal, and not with --json")
    func toOutput() async throws {
        let refusing = ToolSystem.captureFilter()
        let terminal = await ToolHarness.run("capture Safari --file -", channel: refusing, console: MemoryConsole(terminal: true))
        #expect(terminal.status == 2 && terminal.error.contains("a terminal can’t show"))
        let json = await ToolHarness.run("--json capture Safari --file -", channel: refusing)
        #expect(json.status == 2 && json.error.contains("no room for --json"))
        #expect(refusing.requests.isEmpty)

        let sample = ToolSystem.sample()
        let running = ToolSystemRunning("capture Safari -", channel: sample, now: sample.now)
        try await running.wait { $0.error.contains("Capturing") }
        sample.run(seconds: 60)
        running.ctrlC()
        let run = await running.run
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.isEmpty)
        #expect(run.error.hasPrefix("Capturing the traffic of Safari’s new connections to the output, until Ctrl-C.\n"))
        #expect(run.error.hasSuffix(" of Safari’s traffic.\n"))
        #expect(!(try PcapFile.read(run.data).packets.isEmpty))
    }

    @Test("capturing macOS's own programs, or everyone's, asks an administrator first; refused, nothing starts and no file is left")
    func administrator() async throws {
        let sample = ToolSystem.sample()
        let file = ToolHarness.folder().appendingPathComponent("dns.pcap").path
        let run = await ToolHarness.run("capture mDNSResponder --file '\(file)' --for 0.2s", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.error.hasPrefix("Capturing the traffic of mDNSResponder’s new connections (whoever runs it) into \(file)"))
        #expect(sample.administratorAsked == 1)
        #expect(ToolSystem.captures(sample.requests).last?.includesOthers == true)

        let refusing = ToolSystem.sample(administratorSaysYes: false)
        let refusedFile = ToolHarness.folder().appendingPathComponent("safari.pcap").path
        let refused = await ToolHarness.run("capture Safari --all-users --file '\(refusedFile)'", sample: refusing)
        #expect(refused.status == 2 && refused.error.contains("No administrator’s authorization was given"))
        #expect(refusing.administratorAsked == 1)
        #expect(!FileManager.default.fileExists(atPath: refusedFile))
        #expect(ToolSystem.stops(refusing.requests) == 0)
    }

    @Test("--via captures only what one process does for the app; the file can follow the app, as it used to")
    func via() async throws {
        let sample = ToolSystem.sample()
        let file = ToolHarness.folder().appendingPathComponent("curl.pcap").path
        let run = await ToolHarness.run("capture Terminal '\(file)' --via curl --for 0.2s", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.error.hasPrefix("Capturing the traffic of Terminal via curl’s new connections into \(file)"))
        let request = try #require(ToolSystem.captures(sample.requests).first)
        #expect(request.target == CaptureTarget(SampleTraffic.terminal, via: SampleTraffic.curl))
        #expect(!request.includesOthers && sample.administratorAsked == 0)
    }

    @Test("--json writes a line of JSON as the capture starts and as it ends")
    func json() async throws {
        let sample = ToolSystem.sample()
        let file = ToolHarness.folder().appendingPathComponent("safari.pcap").path
        let run = await ToolHarness.run("--json capture Safari --file '\(file)' --for 0.2s", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let lines = try run.output.split(separator: "\n").map { try ToolJSON.decoder().decode(CaptureLine.self, from: Data($0.utf8)) }
        try #require(lines.count >= 2)
        #expect(lines[0].event == "started" && lines[0].includesOthers == false && lines[0].until != nil && lines[0].complete == nil)
        #expect(lines[lines.count - 1].event == "finished" && lines[lines.count - 1].complete == true)
        #expect(lines.allSatisfy { $0.app == "Safari" && $0.file == file })
        #expect(run.error.isEmpty)
    }

    @Test("an app is needed, the file is given once, --for is a time of a day at most; an app that can't be found is named")
    func misuse() async throws {
        let channel = ToolSystem.captureFilter()
        let folder = ToolHarness.folder()
        for line in ["capture", "capture Safari a.pcap --file b.pcap", "capture Safari --for 2d", "capture Safari --for soon", "capture Safari --via ''"] {
            let run = await ToolHarness.run(line, channel: channel, apps: [SampleTraffic.safari])
            #expect(run.status == 2, "\(line): \(run.error)")
        }
        let unknown = await ToolHarness.run("capture NoSuchApp42 --file '\(folder.path)'", channel: channel, apps: [SampleTraffic.safari])
        #expect(unknown.status == 1)
        #expect(unknown.error.hasPrefix("GuardDog hasn’t seen a program named “NoSuchApp42” connect lately, and there’s no app or command by that name."))
        let nowhere = await ToolHarness.run("capture Safari --file /no/such/folder/x.pcap", channel: channel, apps: [SampleTraffic.safari])
        #expect(nowhere.status == 1 && nowhere.error.hasPrefix("/no/such/folder/x.pcap can’t be written."))
        #expect(ToolSystem.captures(channel.requests).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("two apps by the same name: their paths are listed, to give the one meant, and nothing starts")
    func twoByName() async {
        let copy = ProcessIdentity(signingID: "com.example.Safari", teamID: "ABCDE12345", signer: .developerID,
                                   path: "/Users/Shared/Safari.app/Contents/MacOS/Safari", cdhash: "5afa22", bundleID: "com.example.Safari")
        let channel = ToolSystem.captureFilter()
        let run = await ToolHarness.run("capture Safari --file -", channel: channel, apps: [SampleTraffic.safari, copy])
        #expect(run.status == 1)
        #expect(run.error == "More than one app installed goes by “Safari”: /Applications/Safari.app and /Users/Shared/Safari.app. "
            + "Give the path of the one to capture.\n")
        #expect(ToolSystem.captures(channel.requests).isEmpty && run.data.isEmpty)
    }

    @Test("an app installed is found when GuardDog hasn't seen it; only this capture's batches are written, and the filter's last one ends the file")
    func batches() async throws {
        let channel = ToolSystem.captureFilter()
        let file = ToolHarness.folder().appendingPathComponent("safari.pcap").path
        let running = ToolSystemRunning("capture Safari --file '\(file)'", channel: channel, apps: [SampleTraffic.safari])
        try await running.wait { $0.error.contains("Capturing") }
        let id = try #require(ToolSystem.captures(channel.requests).first?.id)
        #expect(channel.requests.contains(.subscribe(true)))
        let facts = FlowFacts(id: UUID(), started: ToolHarness.now, direction: .outgoing, transport: .tcp,
                              remote: NetworkEndpoint(address: "192.0.2.10", port: 443), local: NetworkEndpoint(address: "192.168.1.5", port: 50_000),
                              remoteHostname: "www.example.com", app: SampleTraffic.safari, via: nil, pid: 400)
        let chunk = CaptureChunk(flowID: facts.id, direction: .sent, bytes: Data("hello".utf8), time: ToolHarness.now, flow: CapturedFlow(facts))
        channel.deliver([.capture(CaptureBatch(captureID: UUID(), chunks: [chunk]))])
        channel.deliver([.capture(CaptureBatch(captureID: id, chunks: [chunk]))])
        running.ctrlC()
        try await running.wait { _ in ToolSystem.stops(channel.requests) > 0 }
        channel.deliver([.capture(CaptureBatch(captureID: id, chunks: [], ended: true))])
        let run = await running.run
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output == "Captured 1 connection, 5 bytes of Safari’s traffic into \(file).\n")
        let packets = try ToolSystem.packets(file)
        // The handshake, the five bytes, and the end the capture wrote.
        #expect(packets.count > 3)
    }

    @Test("Ctrl-C again while waiting for the filter's last batch finishes at once; a filter that says the capture isn't running ends it too")
    func ctrlCTwice() async throws {
        let channel = ToolSystem.captureFilter()
        let file = ToolHarness.folder().appendingPathComponent("safari.pcap").path
        let running = ToolSystemRunning("capture Safari --file '\(file)'", channel: channel, apps: [SampleTraffic.safari])
        try await running.wait { $0.error.contains("Capturing") }
        let clock = ContinuousClock()
        let pressed = clock.now
        running.ctrlC()
        try await running.wait { _ in ToolSystem.stops(channel.requests) > 0 }
        running.ctrlC()
        let run = await running.run
        #expect(run.status == 0, "\(run.error)")
        #expect(clock.now - pressed < .seconds(2))
        #expect(run.output == "Safari made no new connections the rules let through, so \(file) has none.\n")
        #expect(try ToolSystem.packets(file).isEmpty)

        let stopped = ToolSystem.captureFilter(stop: .failure("That capture isn’t running."))
        let other = ToolSystemRunning("capture Safari --file '\(file)'", channel: stopped, apps: [SampleTraffic.safari])
        try await other.wait { $0.error.contains("Capturing") }
        other.ctrlC()
        let ended = await other.run
        #expect(ended.status == 0, "\(ended.error)")
    }

    @Test("a filter that never sends the last batch doesn't keep the capture running: it ends a few seconds after Ctrl-C")
    func lastBatchNeverComes() async throws {
        let channel = ToolSystem.captureFilter()
        let file = ToolHarness.folder().appendingPathComponent("safari.pcap").path
        let running = ToolSystemRunning("capture Safari --file '\(file)'", channel: channel, apps: [SampleTraffic.safari])
        try await running.wait { $0.error.contains("Capturing") }
        running.ctrlC()
        let run = await running.run
        #expect(run.status == 0, "\(run.error)")
        #expect(ToolSystem.stops(channel.requests) == 1)
        #expect(try ToolSystem.packets(file).isEmpty)
    }

    @Test("the connection to the filter ending ends the capture as a failure, keeping what came before")
    func connectionEnds() async throws {
        let channel = ToolSystem.captureFilter()
        let file = ToolHarness.folder().appendingPathComponent("safari.pcap").path
        let running = ToolSystemRunning("--json capture Safari --file '\(file)'", channel: channel, apps: [SampleTraffic.safari])
        try await running.wait { $0.output.contains("started") }
        channel.end()
        let run = await running.run
        #expect(run.status == 1)
        #expect(run.error.contains("The connection to GuardDog’s network filter ended. \(file) has what came before."))
        let last = try ToolJSON.decoder().decode(CaptureLine.self, from: Data((run.output.split(separator: "\n").last ?? "").utf8))
        #expect(last.event == "finished" && last.complete == false)
        #expect(try ToolSystem.packets(file).isEmpty)
    }
}

// MARK: syslog

struct ToolSystemLogTests {
    /// Runs `syslog` as typed: what it ran macOS's log tool with, and what it did.
    static func run(_ line: String, failing: CommandLineError? = nil) async -> (run: ToolRun, arguments: [String]?, filterAsked: Bool) {
        let calls = ToolSystemLogCalls()
        let channel = ScriptedChannel { _ in .ok }
        let run = await ToolHarness.run(line, channel: channel, systemLog: { arguments in
            calls.record(arguments)
            if let failing { throw failing }
        })
        return (run, calls.all.first, !channel.requests.isEmpty)
    }

    static let predicate = CommandLineTool.systemLogPredicate
    static let tail = ["--info", "--debug", "--style", "compact", "--predicate", predicate]

    @Test("syslog shows the last 10 minutes as it always did, and --follow (or the old --stream) each new message; the filter isn't asked")
    func asBefore() async {
        let plain = await Self.run("syslog")
        #expect(plain.run.status == 0 && plain.arguments == ["show", "--last", "10m"] + Self.tail)
        #expect(!plain.filterAsked)
        for line in ["syslog --follow", "syslog -f", "syslog --stream"] {
            #expect(await Self.run(line).arguments == ["stream", "--level", "debug", "--style", "compact", "--predicate", Self.predicate], "\(line)")
        }
        #expect(await Self.run("syslog --last 1h").arguments == ["show", "--last", "1h"] + Self.tail)
    }

    @Test("--since takes a time ago as the log tool does, or a moment; --until ends it")
    func times() async {
        #expect(await Self.run("syslog --since 2h").arguments == ["show", "--last", "2h"] + Self.tail)
        #expect(await Self.run("syslog --since boot").arguments == ["show", "--last", "boot"] + Self.tail)
        #expect(await Self.run("syslog --since today").arguments == ["show", "--start", "2025-12-06 00:00:00+0000"] + Self.tail)
        #expect(await Self.run("syslog --since 2025-12-06T05:00 --until 2025-12-06T05:30").arguments
            == ["show", "--start", "2025-12-06 05:00:00+0000", "--end", "2025-12-06 05:30:00+0000"] + Self.tail)
        #expect(await Self.run("syslog --since 2h --until 1h").arguments
            == ["show", "--start", "2025-12-06 03:46:40+0000", "--end", "2025-12-06 04:46:40+0000"] + Self.tail)
        // --until alone: the 10 minutes before it.
        #expect(await Self.run("syslog --until 1h").arguments
            == ["show", "--start", "2025-12-06 04:36:40+0000", "--end", "2025-12-06 04:46:40+0000"] + Self.tail)
    }

    @Test("--json has the log tool write JSON: a list, or with --follow a JSON object a line")
    func json() async {
        #expect(await Self.run("syslog --json").arguments == ["show", "--last", "10m", "--info", "--debug", "--style", "json", "--predicate", Self.predicate])
        #expect(await Self.run("--json syslog --follow").arguments
            == ["stream", "--level", "debug", "--style", "ndjson", "--predicate", Self.predicate])
    }

    @Test("what doesn't go together is misuse, and the log tool isn't run; the log tool's own failure is the command's")
    func misuse() async {
        for line in ["syslog --follow --since 1h", "syslog -f --until 1h", "syslog --since 1h --last 1h", "syslog --last soon",
                     "syslog --since 1h --until 2h", "syslog --since boot --until 1h", "syslog --since whenever", "syslog everything"] {
            let result = await Self.run(line)
            #expect(result.run.status == 2, "\(line)")
            #expect(result.arguments == nil, "\(line)")
        }
        let failing = await Self.run("syslog", failing: CommandLineError(.failure, "macOS’s log tool couldn’t be run."))
        #expect(failing.run.status == 1 && failing.run.error == "macOS’s log tool couldn’t be run.\n")
    }
}

// MARK: The administrator lock

// One test at a time: most make a sample of their own (see `ToolSystem.sample`).
@Suite(.serialized) struct ToolSystemLockTests {
    @Test("security shows what Settings ▸ Security locks, and whether this guarddog may make those changes now")
    func status() async throws {
        let sample = ToolSystem.sample()
        let open = await ToolHarness.run("security", sample: sample)
        #expect(open.status == 0, "\(open.error)")
        #expect(open.output.hasPrefix("Settings ▸ Security requires an administrator for:\n"))
        #expect(open.output.contains("Changing Settings ▸ Security"))
        #expect(open.output.hasSuffix("\n\nNothing else is locked, so only changing Settings ▸ Security asks for an administrator.\n"))
        #expect(!open.output.contains("Needs an administrator"))

        sample.change {
            $0.security.locksRules = true
            $0.security.locksSwitching = true
        }
        let locked = await ToolHarness.run("security status", sample: sample)
        #expect(locked.status == 0, "\(locked.error)")
        let lines = locked.output.split(separator: "\n").map(String.init)
        #expect(lines.first { $0.hasPrefix("  Changing rules  ") }?.hasSuffix("Needs an administrator") == true)
        #expect(lines.first { $0.hasPrefix("  Changing rules for everyone") }?.hasSuffix("No") == true)
        #expect(locked.output.hasSuffix("\n\nA locked change asks for an administrator’s name and password, once for each guarddog command. "
            + "With sudo, guarddog makes it as one.\n"))

        let state = try await ToolHarness.run("security status --json", sample: sample).decoded(LockState.self)
        #expect(state.locks.rules && state.locks.switching && !state.locks.settings && !state.locks.rulesForEveryone)
        #expect(state.isLocking && !state.asRoot && !state.locks.commandLine)

        // As GuardDog starts: every change from guarddog asks.
        sample.allowsCommandLine = false
        let asking = await ToolHarness.run("security", sample: sample)
        #expect(asking.output.split(separator: "\n").first { $0.hasPrefix("  Any change from guarddog") }?.hasSuffix("Needs an administrator") == true)
        #expect(asking.output.hasSuffix("\n\nAny change from guarddog asks for an administrator’s name and password, once for each guarddog "
            + "command. With sudo, guarddog makes it as one. GuardDog’s Settings ▸ Security can let guarddog make changes without asking.\n"))
        #expect(try await ToolHarness.run("security --json", sample: sample).decoded(LockState.self).locks.commandLine)
    }

    @Test("as root, guarddog is never locked: the status says so, and nothing is asked")
    func root() async throws {
        let settings = ToolSystem.lockingRules()
        let channel = ScriptedChannel { request in
            switch request {
            case .settings: .settings(settings)
            case .access: .access(unlockedUntil: .distantFuture)
            default: .failure("Not asked for.")
            }
        }
        let status = await ToolHarness.run("security", channel: channel)
        #expect(status.output.hasSuffix("\n\nguarddog runs as root, so it makes changes as an administrator, without asking.\n"))
        let state = try await ToolHarness.run("security --json", channel: channel).decoded(LockState.self)
        #expect(state.asRoot)
        #expect(channel.administratorAsked == 0)
    }
}

// MARK: about

struct ToolSystemAboutTests {
    @Test("a program GuardDog has seen: its note, who signed it, its identifier, path and connections lately")
    func seenProgram() async throws {
        let sample = ToolSystem.shared
        let note = try #require(ProcessNotes.note(for: SampleTraffic.mDNSResponder))
        let run = await ToolHarness.run("about mDNSResponder", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let lines = run.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "mDNSResponder")
        #expect(lines.contains { $0.hasPrefix("  What it is") && $0.hasSuffix(note) })
        #expect(lines.contains { $0.hasPrefix("  Signed by") && $0.hasSuffix("Apple") })
        #expect(lines.contains { $0.hasPrefix("  Identifier") && $0.hasSuffix("com.apple.mDNSResponder") })
        #expect(lines.contains { $0.hasPrefix("  Path") && $0.hasSuffix("/usr/sbin/mDNSResponder") })
        #expect(lines.contains { $0.hasPrefix("  Lately") && $0.contains("connection") })

        let report = try await ToolHarness.run("about mDNSResponder --json", sample: sample).decoded(AboutReport.self)
        #expect(report.query == "mDNSResponder" && report.server == nil)
        let program = try #require(report.programs.first)
        #expect(report.programs.count == 1)
        #expect(program.source == "connections" && program.name == "mDNSResponder" && program.note == note)
        #expect(program.signer == SignerKind.apple.rawValue && program.signingID == "com.apple.mDNSResponder")
        #expect(program.path == "/usr/sbin/mDNSResponder" && program.key == SampleTraffic.mDNSResponder.key)
        #expect((program.lately?.connections ?? 0) > 0)
    }

    @Test("a program's name of several words, as GuardDog shows it")
    func severalWords() async throws {
        let report = try await ToolHarness.run("about WebKit Networking --json", sample: ToolSystem.shared).decoded(AboutReport.self)
        #expect(report.query == "WebKit Networking")
        #expect(report.programs.map(\.signingID) == ["com.apple.WebKit.Networking"])
        #expect(report.programs.first?.note == ProcessNotes.note(for: SampleTraffic.webKitNetworking))
    }

    @Test("a server: GuardDog's note on it, what denying it breaks, and the apps that reached it lately; a web address is its server")
    func server() async throws {
        let sample = ToolSystem.shared
        let note = try #require(ServerNotes.note(for: "swscan.apple.com"))
        let run = await ToolHarness.run("about swscan.apple.com", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        let lines = run.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "swscan.apple.com")
        #expect(lines.contains { $0.hasPrefix("  The server") && $0.hasSuffix(note.about) })
        if let ifDenied = note.ifDenied { #expect(lines.contains { $0.hasPrefix("  If denied") && $0.hasSuffix(ifDenied) }) }
        #expect(lines.contains { $0.hasPrefix("  Lately") && $0.contains("softwareupdated (") })

        let report = try await ToolHarness.run("about https://swscan.apple.com/content/catalogs/index.sucatalog --json", sample: sample)
            .decoded(AboutReport.self)
        let server = try #require(report.server)
        #expect(report.programs.isEmpty)
        #expect(server.host == "swscan.apple.com" && server.about == note.about && server.ifDenied == note.ifDenied && !server.isAddress)
        #expect(server.lately.map(\.app) == ["softwareupdated"])
    }

    @Test("an address: GuardDog's notes are by name, but the apps that reached it lately are listed")
    func address() async throws {
        let sample = ToolSystem.shared
        let run = await ToolHarness.run("about 192.0.2.10", sample: sample)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.contains("GuardDog’s notes are about servers by name, not by address."))
        let report = try await ToolHarness.run("about 192.0.2.10 --json", sample: sample).decoded(AboutReport.self)
        #expect(report.server?.isAddress == true && report.server?.about == nil)
        #expect(report.server?.lately.map(\.app) == ["Safari"])
    }

    @Test("a server GuardDog has no note on says so")
    func unknownServer() async throws {
        let report = try await ToolHarness.run("about unknown.example --json", sample: ToolSystem.shared).decoded(AboutReport.self)
        #expect(report.server?.host == "unknown.example" && report.server?.about == nil && report.server?.lately.isEmpty == true)
        let run = await ToolHarness.run("about unknown.example", sample: ToolSystem.shared)
        #expect(run.output.contains("GuardDog has no note on it."))
    }

    @Test("a program known only from GuardDog's notes, and one on the disk by its path or its note's")
    func fromNotesAndDisk() async throws {
        let sample = ToolSystem.shared
        let cloudd = try await ToolHarness.run("about cloudd --json", sample: sample).decoded(AboutReport.self)
        let noted = try #require(cloudd.programs.first)
        #expect(cloudd.programs.count == 1)
        #expect(noted.source == "notes" && noted.name == "cloudd" && noted.signingID == "com.apple.cloudd" && noted.note != nil)
        let text = await ToolHarness.run("about cloudd", sample: sample)
        #expect(text.output.contains("The program Apple signs with this identifier. GuardDog hasn’t seen it connect lately."))

        let curl = try await ToolHarness.run("about /usr/bin/curl --json", sample: sample).decoded(AboutReport.self)
        let onDisk = try #require(curl.programs.first)
        #expect(onDisk.source == "disk" && onDisk.path == "/usr/bin/curl" && onDisk.signer == SignerKind.apple.rawValue)
        #expect(onDisk.note == ProcessNotes.note(for: SampleTraffic.curl))

        let session = try await ToolHarness.run("about nsurlsessiond --json", sample: sample).decoded(AboutReport.self)
        #expect(session.programs.map(\.path) == ["/usr/libexec/nsurlsessiond"])
        #expect(session.programs.first?.source == "disk" && session.programs.first?.note != nil)

        let missing = await ToolHarness.run("about /no/such/program", sample: sample)
        #expect(missing.status == 1 && missing.error == "There’s no program at /no/such/program.\n")
    }

    @Test("apps installed are found by name; without the filter, commands on the PATH still are")
    func withoutTheFilter() async throws {
        let empty = ScriptedChannel { request in
            switch request {
            case .snapshot: .snapshot([])
            case .log: .log([])
            default: .ok
            }
        }
        let installed = try await ToolHarness.run("about Safari --json", channel: empty, apps: [SampleTraffic.safari]).decoded(AboutReport.self)
        #expect(installed.programs.map(\.source) == ["installed"])
        #expect(installed.programs.first?.bundleID == "com.apple.Safari")

        let off = ScriptedChannel { _ in .failure("GuardDog’s network filter isn’t turned on.") }
        let report = try await ToolHarness.run("about mDNSResponder --json", channel: off).decoded(AboutReport.self)
        #expect(report.programs.map(\.source) == ["disk"])
        #expect(report.programs.first?.path == "/usr/sbin/mDNSResponder")
        let unknown = await ToolHarness.run("about NoSuchThing42", channel: off)
        #expect(unknown.status == 1)
        #expect(unknown.error.hasPrefix("GuardDog knows nothing about “NoSuchThing42”"))
        #expect(unknown.error.contains("(GuardDog’s network filter couldn’t be asked what it has seen: GuardDog’s network filter isn’t turned on."))
    }

    @Test("a name GuardDog knows nothing about is a failure that says what to give; no name is misuse")
    func unknown() async {
        let run = await ToolHarness.run("about NoSuchThing42", sample: ToolSystem.shared)
        #expect(run.status == 1)
        #expect(run.error.hasPrefix("GuardDog knows nothing about “NoSuchThing42”: it hasn’t seen a program by that name connect lately"))
        #expect(!run.error.contains("couldn’t be asked"))
        let none = await ToolHarness.run("about", sample: ToolSystem.shared)
        #expect(none.status == 2)
    }
}

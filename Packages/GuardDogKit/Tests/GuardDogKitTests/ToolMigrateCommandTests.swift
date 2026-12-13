import Foundation
import Testing
@testable import GuardDogKit

// `guarddog migrate`: another firewall's backup (the made-up Fixtures/backup.lsbackup) brought into the sample filter.

// One test at a time: each makes a sample of its own (see `ToolSystem.sample`).
@Suite(.serialized) struct ToolMigrateCommandTests {
    static let path = TestFiles.folder.appendingPathComponent("backup.lsbackup").path

    struct Report: Decodable {
        struct Counts: Decodable {
            var added: Int
            var changed: Int
            var alreadyThere: Int
            var removed: Int
            var toReview: Int
        }

        struct Setting: Decodable {
            var key: String
            var title: String
        }

        struct LeftOut: Decodable {
            var part: String
            var what: String
            var why: String
        }

        var imported: Bool
        var file: String
        var parts: [String]
        var merge: String
        var changes: [String]
        var rules: Counts
        var blocklistsAdded: [String]
        var subscriptionsAdded: [String]
        var profilesAdded: [String]
        var disabledEntriesAdded: Int
        var settings: [Setting]
        var personalSettings: [Setting]
        var leftOut: [LeftOut]
    }

    struct DryRun: Decodable {
        var dryRun: Bool
        var wouldChange: Report
    }

    @Test("--dry-run says what it would bring in and what it leaves out, and changes nothing")
    func dryRun() async throws {
        let sample = ToolSystem.sample()
        let rules = ToolSystem.ownRules(sample)
        let preferences = MemoryPreferences()
        preferences.set(Data(#"{"showsIcon": false}"#.utf8), forKey: HelperPreferences.key)
        let run = await ToolHarness.run("migrate '\(Self.path)' --dry-run", sample: sample, preferences: preferences)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.hasPrefix("\(Self.path), as GuardDog would take it:\n  Adds 9 rules (1 to review)\n"))
        // The sample subscribes to the same rule group already.
        #expect(run.output.contains("\n  Keeps Example Team Rules, which GuardDog has already\n"))
        #expect(run.output.contains("\n  Sets your own “Show GuardDog in the menu bar” to On\n"))
        #expect(run.output.contains("\nLeft out:\n  Plain Text List: ") && run.output.contains("\n  1 rule that came with the other firewall: "))
        #expect(run.output.hasSuffix("Would bring this in. Nothing changed: this was a dry run.\n"))
        #expect(sample.administratorAsked == 0 && ToolSystem.restores(sample.requests).isEmpty && ToolSystem.ownRules(sample) == rules)

        let json = try await ToolHarness.run("migrate '\(Self.path)' --dry-run --json", sample: sample).decoded(DryRun.self)
        #expect(json.dryRun && !json.wouldChange.imported && json.wouldChange.parts == ["rules", "lists", "settings"])
        #expect(json.wouldChange.merge == "keep" && json.wouldChange.rules.added == 9 && json.wouldChange.disabledEntriesAdded == 4)
        // Without the person's preferences, their own settings aren't counted.
        #expect(json.wouldChange.personalSettings.isEmpty && json.wouldChange.leftOut.count == 11)
    }

    @Test("with --yes it's put in place as a restore, with an administrator's say-so; the person's own settings go to their preferences")
    func imports() async throws {
        let sample = ToolSystem.sample()
        let rules = ToolSystem.ownRules(sample)
        let preferences = MemoryPreferences()
        // GuardDog's own preferences, with one an earlier GuardDog kept that this one doesn't read: it stays.
        preferences.set(Data(#"{"showsLocalNetwork": false, "keptEarlier": 1}"#.utf8), forKey: AppPreferences.key)
        preferences.set(Data(#"{"showsIcon": false}"#.utf8), forKey: HelperPreferences.key)
        let run = await ToolHarness.run("migrate '\(Self.path)' --yes", sample: sample, preferences: preferences)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.hasPrefix("Imported from \(Self.path):\n  Adds 9 rules (1 to review)\n"))
        #expect(run.output.hasSuffix("What was in place is kept as before-restore: “guarddog restore before-restore” puts it back.\n"))
        #expect(sample.administratorAsked == 1 && ToolSystem.restores(sample.requests).count == 1)
        let backup = try #require(ToolSystem.backup(sample))
        #expect(backup.rules.count >= rules + 9 && backup.settings.mode == .denySilently && backup.settings.security.locksGlobalRules)
        #expect(backup.rules.contains { $0.remote == .hosts(["api.example.net"]) && $0.direction == .both && $0.origin == .imported })
        #expect(backup.library.blocklists.contains { $0.name == "Example Ads" } && backup.library.profiles.contains { $0.name == "Travel" })
        let helper = try JSONDecoder().decode(HelperPreferences.self, from: try #require(preferences.data(forKey: HelperPreferences.key)))
        #expect(helper.showsIcon)
        let app = try JSONDecoder().decode([String: JSONValue].self, from: try #require(preferences.data(forKey: AppPreferences.key)))
        #expect(app == ["showsLocalNetwork": .bool(true), "keptEarlier": .number(1)])
        #expect(Set(preferences.announcements) == [HelperPreferences.changedNotification.rawValue, AppPreferences.changedNotification.rawValue])

        // Again, everything is there: nothing to import, and nothing asked.
        let again = await ToolHarness.run("migrate '\(Self.path)' --yes", sample: sample, preferences: preferences)
        #expect(again.status == 0 && again.output.hasPrefix("Nothing to import: GuardDog has everything in \(Self.path) it can take."))
        #expect(sample.administratorAsked == 1)
    }

    @Test("--only brings in some parts, and --merge says what happens to the rules there; --json says what was done")
    func partsAndMerge() async throws {
        let sample = ToolSystem.sample()
        let rules = ToolSystem.ownRules(sample)
        let lists = try await ToolHarness.run("migrate '\(Self.path)' --only lists --yes --json", sample: sample).decoded(Report.self)
        #expect(lists.imported && lists.parts == ["lists"] && lists.rules.added == 0 && lists.settings.isEmpty)
        #expect(lists.blocklistsAdded == ["Example Ads", "Light Mirror", "Moved List"] && lists.subscriptionsAdded.isEmpty && lists.profilesAdded.isEmpty)
        #expect(lists.leftOut.allSatisfy { $0.part == "lists" } && ToolSystem.ownRules(sample) == rules)

        let replace = try await ToolHarness.run("migrate '\(Self.path)' --only rules --merge replace --yes --json", sample: sample)
            .decoded(Report.self)
        #expect(replace.merge == "replace" && replace.rules.added == 9 && replace.rules.removed > 0)
        let backup = try #require(ToolSystem.backup(sample))
        #expect(backup.rules.filter { $0.origin != .factory }.count == 9)
    }

    @Test("it asks first; a file that isn't a backup says what it is")
    func refusals() async throws {
        let sample = ToolSystem.sample()
        let unasked = await ToolHarness.run("migrate '\(Self.path)'", sample: sample)
        #expect(unasked.status == 2 && unasked.error.contains("Bring this into GuardDog? Nothing changed: run the command again with --yes"))
        let no = await ToolHarness.run("migrate '\(Self.path)'", sample: sample, console: MemoryConsole(terminal: true, lines: ["n"]))
        #expect(no.status == 1 && no.error.contains("as GuardDog would take it:") && no.error.hasSuffix("Nothing changed.\n"))
        #expect(sample.administratorAsked == 0 && ToolSystem.restores(sample.requests).isEmpty)

        let ruleFile = TestFiles.folder.appendingPathComponent("team.lsrules").path
        let wrong = await ToolHarness.run("migrate '\(ruleFile)'", sample: sample)
        #expect(wrong.status == 1 && wrong.error == "\(ruleFile) can’t be imported. \(MigrationError.ruleFile.localizedDescription)\n")
        let missing = await ToolHarness.run("migrate /nowhere/backup.lsbackup", sample: sample)
        #expect(missing.status == 1 && missing.error.hasPrefix("/nowhere/backup.lsbackup can’t be read"))
        let bad = await ToolHarness.run("migrate '\(Self.path)' --only everything", sample: sample)
        #expect(bad.status == 2)
    }
}

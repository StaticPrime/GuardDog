import Foundation
import Testing
@testable import GuardDogKit

/// Blocklists kept on this Mac, from files; blocklists exported to a file and imported from one; a list's entries in a
/// text or JSON file.
struct BlocklistFilesTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let environment = FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")])

    func core(_ rules: [Rule] = [], library: RuleLibrary = RuleLibrary()) -> FilterCore {
        let clock = clock
        return FilterCore(rules: rules, settings: FilterSettings(mode: .ask, hasChosenMode: true), library: library, environment: environment,
                          clock: { clock.now })
    }

    let hostsFile = Data("# Mine\n0.0.0.0 ads.example.net\n0.0.0.0 tracker.example.org\n".utf8)
    let address = URL(string: "https://lists.example.net/hosts.txt")!

    func local(_ name: String = "Mine", id: UUID = UUID(), format: BlocklistFormat = .automatic) -> Blocklist {
        Blocklist(id: id, name: name, format: format, subscription: nil, created: F.t0)
    }

    // MARK: Lists kept on this Mac

    @Test("a list from a file denies what it lists, is never downloaded, and its file is kept to be saved once")
    func localList() throws {
        let core = core()
        let id = UUID()
        try core.saveBlocklistFile(local(id: id), file: hostsFile)
        core.rebuildBlocklistIndex()
        #expect(core.decide(F.flow(host: "ads.example.net"), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "ads.example.net")))
        let list = try #require(core.currentLibrary.blocklist(id))
        #expect(list.isLocal && list.entryCount == 2 && list.imported == clock.now)
        #expect(core.dueSubscriptions().isEmpty)
        core.requestUpdate([])
        #expect(core.dueSubscriptions().isEmpty, "Update All leaves it be")
        #expect(core.takeChanges().listFiles == [id: hostsFile])
        #expect(core.takeChanges().listFiles == nil, "saved once")
        #expect(core.blocklistFile(id) == BlocklistFile(content: BlocklistContent(hosts: ["ads.example.net", "tracker.example.org"]), file: hostsFile))
    }

    @Test("renaming or turning off a list from a file keeps its entries; a new form reads its file again; a new file replaces them")
    func localListChanges() throws {
        let core = core()
        let id = UUID()
        try core.saveBlocklistFile(local(id: id), file: hostsFile)
        _ = core.takeChanges()
        var list = try #require(core.currentLibrary.blocklist(id))
        list.name = "Renamed"
        list.isEnabled = false
        try core.saveBlocklist(list)
        #expect(core.currentLibrary.blocklist(id)?.entryCount == 2 && core.takeChanges().listFiles == nil)
        list.format = .domains
        try core.saveBlocklist(list)
        #expect(core.blocklistFile(id)?.content.domains == ["ads.example.net", "tracker.example.org"])
        clock.advance(60)
        try core.saveBlocklistFile(list, file: Data("ads.example.net\n".utf8))
        #expect(core.currentLibrary.blocklist(id)?.entryCount == 1 && core.currentLibrary.blocklist(id)?.imported == clock.now)
        #expect(core.currentLibrary.blocklist(id)?.name == "Renamed")
    }

    @Test("a file with nothing to read, or too large, is turned down; a downloaded list can't take a file, nor a list from a file an address")
    func localListRefusals() throws {
        let core = core()
        #expect(throws: FilterCoreError.invalid(BlocklistError.empty.localizedDescription)) {
            try core.saveBlocklistFile(local(), file: Data("# only a comment\n".utf8))
        }
        #expect(throws: FilterCoreError.self) { try core.saveBlocklistFile(local(), file: Data(count: Blocklist.sizeLimit + 1)) }
        #expect(throws: FilterCoreError.self) { try core.saveBlocklist(local()) }
        let downloaded = Blocklist(name: "Downloaded", subscription: Subscription(url: address))
        try core.saveBlocklist(downloaded)
        #expect(throws: FilterCoreError.self) { try core.saveBlocklistFile(downloaded, file: hostsFile) }
        let id = UUID()
        try core.saveBlocklistFile(local(id: id), file: hostsFile)
        var changed = try #require(core.currentLibrary.blocklist(id))
        changed.subscription = Subscription(url: address)
        #expect(throws: FilterCoreError.self) { try core.saveBlocklist(changed) }
        #expect(core.currentLibrary.blocklists.count == 2)
    }

    @Test("deleting a list from a file forgets its file and entries")
    func deleteLocalList() throws {
        let core = core()
        let id = UUID()
        try core.saveBlocklistFile(local(id: id), file: hostsFile)
        core.deleteBlocklist(id)
        core.rebuildBlocklistIndex()
        #expect(core.blocklistFile(id) == nil && core.takeChanges().listFiles == nil)
        guard case .pause = core.decide(F.flow(host: "ads.example.net"), presenter: .helper) else { Issue.record("still denied"); return }
    }

    @Test("the filter reads a list's file again when it starts")
    func loadedAgain() throws {
        let id = UUID()
        var list = local(id: id)
        list.entryCount = 2
        let core = core(library: RuleLibrary(blocklists: [list]))
        try core.blocklistFileLoaded(id, file: hostsFile)
        core.rebuildBlocklistIndex()
        #expect(core.decide(F.flow(host: "tracker.example.org"), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "tracker.example.org")))
        #expect(core.takeChanges().listFiles == nil, "nothing to save again")
    }

    @Test("a backup holds the files of the lists kept on this Mac, and restoring it puts them back; one without its file lists nothing")
    func backupKeepsFiles() throws {
        let core = core()
        let id = UUID(), other = UUID()
        try core.saveBlocklistFile(local(id: id), file: hostsFile)
        try core.saveBlocklistFile(local("Other", id: other), file: Data("example.org\n".utf8))
        let backup = try FilterBackup.read(core.backup(appVersion: "1.0.7 (8)").encoded())
        #expect(backup.listFiles?[id.uuidString] == hostsFile)

        let restored = self.core()
        var missing = backup
        missing.listFiles?.removeValue(forKey: other.uuidString)
        restored.restore(missing)
        restored.rebuildBlocklistIndex()
        #expect(restored.decide(F.flow(host: "ads.example.net"), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "ads.example.net")))
        #expect(restored.currentLibrary.blocklist(id)?.entryCount == 2 && restored.currentLibrary.blocklist(other)?.entryCount == 0)
        #expect(restored.takeChanges().listFiles == [id: hostsFile])
        #expect(restored.dueSubscriptions().isEmpty, "nothing to download for them")
    }

    @Test("a backup from before lists were kept on a Mac still reads")
    func oldBackup() throws {
        let old = """
        {"format":"guarddog-backup","version":1,"created":"2026-12-01T10:00:00Z","appVersion":"1.0.5 (6)","rules":[],
         "library":{"profiles":[],"groups":[],"networks":[],"disabledEntries":[],"blocklists":[{"id":"6E3C2A2B-6B1F-4B0B-9A55-2C3C7F0E6D11",
         "name":"Old","format":"hosts","isEnabled":true,"entryCount":3,"created":"2026-11-01T10:00:00Z",
         "subscription":{"url":"https://lists.example.net/hosts.txt","interval":"daily"}}]},
         "settings":\(String(decoding: try RuleStore.encoder.encode(FilterSettings()), as: UTF8.self))}
        """
        let backup = try FilterBackup.read(Data(old.utf8))
        #expect(backup.listFiles == nil && backup.library.blocklists.first?.subscription?.url == address)
        #expect(backup.library.blocklists.first?.isLocal == false)
    }

    // MARK: Exporting and importing

    @Test("an export holds each list by its address or its file, and the entries turned off; it reads back the same")
    func exportRoundTrip() throws {
        let downloaded = Blocklist(name: "Ads", catalogID: "ads-list", format: .hosts, subscription: Subscription(url: address, interval: .weekly))
        let mine = local()
        let missing = local("No file")
        let export = BlocklistExport([downloaded, mine, missing], files: [mine.id: hostsFile], turnedOff: ["b.example.net", "a.example.net"],
                                     exported: F.t0)
        #expect(export.lists.map(\.name) == ["Ads", "Mine"])
        #expect(export.lists[0].address == address && export.lists[0].interval == .weekly && export.lists[0].file == nil)
        #expect(export.lists[1].file == hostsFile && export.lists[1].address == nil)
        #expect(export.turnedOff == ["a.example.net", "b.example.net"])
        let data = try export.encoded()
        #expect(BlocklistExport.isExport(data) && !BlocklistExport.isExport(hostsFile))
        #expect(try BlocklistExport.read(data) == export)
        #expect(throws: BlocklistFileError.notABlocklistsFile) { try BlocklistExport.read(hostsFile) }
    }

    @Test("importing: a new list is added; one from the same address or catalog entry is there already; a list from a file replaces one by its name")
    func importPlan() throws {
        let existing = Blocklist(name: "Ads", catalogID: "ads-list", subscription: Subscription(url: address))
        let mine = local()
        let library = RuleLibrary(blocklists: [existing, mine], disabledEntries: ["a.example.net"])
        let export = BlocklistExport(lists: [
            .init(name: "Ads", format: .hosts, catalogID: "ads-list", address: URL(string: "https://mirror.example.org/other.txt")!),
            .init(name: "Same file", format: .automatic, address: URL(string: "https://lists.example.net/hosts.txt")!),
            .init(name: "Ads", format: .domains, address: URL(string: "https://new.example.com/list.txt")!, interval: .hourly),
            .init(name: "mine", format: .hosts, file: hostsFile),
            .init(name: "Fresh", format: .automatic, isEnabled: false, file: hostsFile),
            .init(name: "Plain", format: .automatic, address: URL(string: "http://insecure.example.com/list.txt")!),
            .init(name: "Empty", format: .automatic, file: Data("# nothing\n".utf8)),
            .init(name: "Nothing", format: .automatic),
            .init(name: "New twice", format: .automatic, address: URL(string: "https://twice.example.com/a.txt")!),
            .init(name: "New twice", format: .automatic, address: URL(string: "https://twice.example.com/a.txt")!),
        ], turnedOff: ["a.example.net", "b.example.net"])
        let plan = BlocklistImportPlan(export, library: library, now: F.t0)
        let statuses = plan.entries.map(\.status)
        #expect(statuses[0] == .alreadyAdded("Ads"), "the same catalog entry")
        #expect(statuses[1] == .alreadyAdded("Ads"), "the same address")
        #expect(statuses[2] == .new && plan.entries[2].list?.name == "Ads 2" && plan.entries[2].list?.subscription?.interval == .hourly)
        #expect(statuses[3] == .replaces("Mine") && plan.entries[3].list?.id == mine.id && plan.entries[3].list?.format == .hosts)
        #expect(plan.entries[3].entryCount == 2 && !plan.entries[3].isChosenFirst && plan.entries[3].canImport)
        #expect(statuses[4] == .new && plan.entries[4].list?.isLocal == true && plan.entries[4].list?.isEnabled == false && plan.entries[4].isChosenFirst)
        #expect(statuses[5] == .unreadable("GuardDog downloads only from https addresses."))
        #expect(statuses[6] == .unreadable(BlocklistError.empty.localizedDescription))
        #expect(statuses[7] == .unreadable("It has neither an address nor a file."))
        #expect(statuses[8] == .new && statuses[9] == .alreadyAdded("New twice"), "the same list twice in the file is added once")
        #expect(plan.turnedOff == ["b.example.net"])
    }

    // MARK: A list's entries

    @Test("a list's entries as JSON read back exactly; as text, every name read back blocks the names under it")
    func entriesFiles() throws {
        let content = BlocklistContent(hosts: ["exact.example.net"], domains: ["example.org"], addresses: ["203.0.113.0/24"])
        let json = try BlocklistEntriesFile.json(content, name: "Mine")
        #expect(try BlocklistParser.parse(json, format: .automatic) == content)
        #expect(try RuleFile.read(json).name == "Mine")
        let text = BlocklistEntriesFile.text(content, name: "Mine", exported: F.t0)
        let lines = String(decoding: text, as: UTF8.self).split(separator: "\n")
        #expect(lines.first == "# Mine" && lines.dropFirst(2) == ["exact.example.net", "example.org", "203.0.113.0/24"])
        #expect(try BlocklistParser.parse(text, format: .automatic)
            == BlocklistContent(domains: ["exact.example.net", "example.org"], addresses: ["203.0.113.0/24"]))
    }
}

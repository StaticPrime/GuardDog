#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of blocklists kept on this Mac, made from a file of one's own, and of blocklists and their
/// entries saved to files and read back, against the sample filter (which keeps them with the real filter core).
extension SelfTest {
    static func checkBlocklistFiles(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let fileMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "File" }?.submenu
        check("File has Import Blocklists and Export Blocklists",
              ["Import Blocklists…", "Export Blocklists…"].allSatisfy { title in fileMenu?.items.contains { $0.title == title } == true })
        check("and both are offered", controller.canPerform(#selector(MainWindowController.importBlocklists(_:)))
            && controller.canPerform(#selector(MainWindowController.exportBlocklists(_:))))

        // A list of one's own.
        let file = Data("""
        # The self-test's own list
        0.0.0.0 own-list.example.com
        0.0.0.0 tracker.own-list.example.org
        """.utf8)
        let list = Blocklist(name: "Self-Test Own List", format: .automatic, subscription: nil)
        do {
            try await state.saveFile(list, file)
        } catch {
            check("a list made from a file is added", false, error.localizedDescription)
            return
        }
        let added = { state.library.blocklist(list.id) }
        check("a list made from a file is added, kept on this Mac, its entries counted", await waitFor {
            added().map { $0.isLocal && $0.entryCount == 2 && $0.imported != nil } == true
        }, added().map { "\($0.entryCount ?? -1) \($0.isLocal)" } ?? "missing")
        let texts = { (try? await state.entries(BlocklistEntryQuery(source: list.id)))?.entries.map(\.text).sorted() }
        check("its entries are listed", await texts() == ["own-list.example.com", "tracker.own-list.example.org"])
        let kept = try? await state.blocklistFile(list.id)
        check("the file is kept as it was read", kept?.file == file && kept?.content.hosts.count == 2)
        check("it says it's kept on this Mac", added().map { SubscriptionText.status($0).text.hasPrefix("Kept on this Mac") } == true,
              added().map { SubscriptionText.status($0).text } ?? "")

        if var renamed = added() {
            renamed.name = "Self-Test Own List, Renamed"
            try? await state.save(renamed)
            check("renaming it keeps its entries", await waitFor { added().map { $0.name == renamed.name && $0.entryCount == 2 } == true })
        }
        if var subscribed = added(), let address = URL(string: "https://lists.example.com/own.txt") {
            subscribed.subscription = Subscription(url: address)
            let refused = (try? await state.save(subscribed)) == nil
            check("a list kept on this Mac can't become a subscription", refused && added()?.isLocal == true)
        }

        // Its entries in files of their own.
        if let content = kept?.content {
            let text = BlocklistEntriesFile.text(content, name: list.name)
            let readText = try? BlocklistParser.parse(text, format: .automatic)
            check("Export Entries as text reads back, every entry", readText.map { Set($0.hosts + $0.domains) } == Set(content.hosts + content.domains),
                  String(decoding: text, as: UTF8.self))
            let json = try? BlocklistEntriesFile.json(content, name: list.name)
            let readJSON = json.flatMap { try? BlocklistParser.parse($0, format: .json) }
            check("Export Entries as JSON reads back, every entry exactly", readJSON?.hosts.sorted() == content.hosts.sorted() && readJSON?.domains.isEmpty == true)
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Own List.txt"
        let chooser = EntriesFormatChooser(panel: panel)
        chooser.choose(.json)
        check("choosing JSON under Export Entries names the file .json", chooser.format == .json && panel.nameFieldStringValue == "Own List.json",
              panel.nameFieldStringValue)

        // Replacing its entries.
        if let current = added() { try? await state.saveFile(current, Data("own-list.example.net\n".utf8)) }
        let entriesReplaced = await waitForEntries(texts, ["own-list.example.net"])
        let countReplaced = await waitFor { added()?.entryCount == 1 }
        let replaced = entriesReplaced && countReplaced
        let nowListed = await texts() ?? []
        check("Replace Entries From File puts the new file's entries in place of the old", replaced && added()?.entryCount == 1,
              "\(nowListed) \(added()?.entryCount ?? -1)")

        // A blocklists file.
        do {
            let lists = state.library.blocklists
            let newest = try await state.blocklistFile(list.id)
            var files: [UUID: Data] = [:]
            if let newestFile = newest?.file { files[list.id] = newestFile }
            let data = try BlocklistExport(lists, files: files, turnedOff: state.library.disabledEntries).encoded()
            check("a blocklists file is told from a list", BlocklistExport.isExport(data) && !BlocklistExport.isExport(file))
            let read = try BlocklistExport.read(data)
            let keptItem: BlocklistExport.Item? = read.lists.first { $0.address == nil }
            let keepsFile = keptItem?.file != nil && keptItem?.file == newest?.file
            check("a blocklists file keeps every list, and the file of the one kept on this Mac",
                  read.lists.count == lists.count && keepsFile, "\(read.lists.count) of \(lists.count)")

            let plan = BlocklistImportPlan(read, library: state.library)
            let local: BlocklistImportPlan.Entry? = plan.entries.first { $0.item.address == nil }
            let subscribed = plan.entries.filter { $0.item.address != nil }
            let allAdded = subscribed.allSatisfy { entry in
                if case .alreadyAdded = entry.status { return true }
                return false
            }
            check("read back here, the subscriptions are added already", allAdded)
            let replaces = local?.status == BlocklistImportPlan.Status.replaces("Self-Test Own List, Renamed")
            check("and the list kept on this Mac would take the file's entries, once chosen",
                  replaces && local?.list?.id == list.id && local?.isChosenFirst == false)
            check("entries turned off here already aren't turned off again", plan.turnedOff.isEmpty, plan.turnedOff.joined(separator: ", "))

            try await state.deleteBlocklist(list.id)
            let gone = await waitFor { added() == nil }
            let fileGone = (try? await state.blocklistFile(list.id)) == nil
            check("deleting the list deletes its file", gone && fileGone)
            let fresh = BlocklistImportPlan(read, library: state.library)
            let again: BlocklistImportPlan.Entry? = fresh.entries.first { $0.item.address == nil }
            let isNew = again?.status == BlocklistImportPlan.Status.new
            check("on a Mac without it, the list kept on this Mac is new, and chosen", isNew && again?.isChosenFirst == true && again?.entryCount == 1)
            if let again, let made = again.list, let madeFile = again.item.file {
                try await state.saveFile(made, madeFile)
                let back = { state.library.blocklist(made.id) }
                check("imported, it's kept on this Mac with its entries", await waitFor { back().map { $0.isLocal && $0.entryCount == 1 } == true })
                try await state.deleteBlocklist(made.id)
            }

            // The sheets File ▸ Import Blocklists opens.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GuardDog Self-Test Blocklists", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let exportURL = folder.appendingPathComponent("Lists." + BlocklistExport.fileExtension)
            let ownURL = folder.appendingPathComponent("Own.txt")
            try data.write(to: exportURL)
            try file.write(to: ownURL)
            for (url, id, what) in [(exportURL, "GuardDogBlocklistImport", "a blocklists file shows its lists to choose from"),
                                    (ownURL, "GuardDogBlocklistFromFile", "a list of one's own is named and added")] {
                app.actions.importBlocklists(from: url)
                let shown = await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == id }
                check("importing \(what)", shown, controller.window?.attachedSheet?.identifier?.rawValue ?? "no sheet")
                if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
                _ = await waitFor { controller.window?.attachedSheet == nil }
            }
        } catch {
            check("blocklists are saved to a file and read back", false, error.localizedDescription)
        }
        if added() != nil { try? await state.deleteBlocklist(list.id) }
        app.monitor.sidebar = .allConnections
    }

    private static func waitForEntries(_ texts: () async -> [String]?, _ expected: [String]) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if await texts() == expected { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await texts() == expected
    }
}
#endif

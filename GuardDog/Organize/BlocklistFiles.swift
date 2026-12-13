import AppKit
import GuardDogKit
import SwiftUI
import UniformTypeIdentifiers

/// File ▸ Import Blocklists and Export Blocklists, and a list's own Export Entries and Replace Entries From File.
extension RuleActions {
    static let blocklistsFileType = UTType(filenameExtension: BlocklistExport.fileExtension) ?? .json

    // MARK: Export

    /// The lists given (none: every list) in a blocklists file, to bring them to another Mac or share them: those
    /// subscribed to by their addresses, those kept on this Mac with their files, and the entries turned off.
    func exportBlocklists(_ ids: [UUID] = []) {
        let wanted = Set(ids)
        let lists = ids.isEmpty ? state.library.blocklists : state.library.blocklists.filter { wanted.contains($0.id) }
        guard !lists.isEmpty else { return }
        run("The blocklists couldn’t be exported.") {
            var files: [UUID: Data] = [:]
            for list in lists where list.isLocal {
                if let file = try await self.state.blocklistFile(list.id)?.file { files[list.id] = file }
            }
            let data = try BlocklistExport(lists, files: files, turnedOff: self.state.library.disabledEntries).encoded()
            let panel = NSSavePanel()
            panel.title = "Export Blocklists"
            panel.message = lists.count == 1 ? "Save “\(lists[0].name)” to a file, to add it on another Mac."
                : "Save \(lists.count) blocklists to a file, to add them on another Mac."
            panel.nameFieldStringValue = (lists.count == 1 ? lists[0].name : "GuardDog Blocklists") + "." + BlocklistExport.fileExtension
            panel.allowedContentTypes = [Self.blocklistsFileType]
            self.save(panel, failure: "The blocklists couldn’t be saved.") { url in try OwnerOnlyFile.write(data, to: url) }
        }
    }

    /// A list's entries in a file of their own: text, one entry per line, or JSON that keeps every entry as it is.
    func exportEntries(of list: Blocklist) {
        run("The entries couldn’t be exported.") {
            guard let file = try await self.state.blocklistFile(list.id) else {
                throw FilterLinkError("“\(list.name)” has no entries yet: GuardDog’s network filter downloads it in a moment.")
            }
            let panel = NSSavePanel()
            panel.title = "Export Entries"
            panel.message = "Save the \(file.content.count.formatted()) entries of “\(list.name)”."
            panel.nameFieldStringValue = list.name + ".txt"
            panel.allowedContentTypes = [.plainText]
            let chooser = EntriesFormatChooser(panel: panel)
            panel.accessoryView = chooser.view
            self.save(panel) { url in
                let data = chooser.format == .json ? try BlocklistEntriesFile.json(file.content, name: list.name)
                    : BlocklistEntriesFile.text(file.content, name: list.name)
                try OwnerOnlyFile.write(data, to: url)
            }
        }
    }

    // MARK: Import

    /// File ▸ Import Blocklists: a blocklists file, whose lists are shown to choose from; or a list of one's own, which
    /// becomes a list kept on this Mac.
    func importBlocklists() {
        let panel = NSOpenPanel()
        panel.title = "Import Blocklists"
        panel.message = "Choose a GuardDog blocklists file, or a list of your own: a hosts file, a list of domains or addresses, ad-blocking filter lines, or a JSON rule group."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        open(panel) { [weak self] url in self?.importBlocklists(from: url) }
    }

    func importBlocklists(from url: URL) {
        do {
            let data = try Self.readListFile(url)
            if BlocklistExport.isExport(data) {
                let plan = BlocklistImportPlan(try BlocklistExport.read(data), library: state.library)
                // The open panel's sheet has to finish closing before another sheet opens.
                DispatchQueue.main.async { [self] in
                    SheetPresenter.show("Import Blocklists", id: "GuardDogBlocklistImport", over: window) { closer in
                        BlocklistImportView(actions: self, plan: plan, closer: closer)
                    }
                }
            } else {
                let name = url.deletingPathExtension().lastPathComponent
                DispatchQueue.main.async { [self] in
                    SheetPresenter.show("Add a Blocklist from a File", id: "GuardDogBlocklistFromFile", over: window) { closer in
                        BlocklistFromFileView(actions: self, file: data, name: name, closer: closer)
                    }
                }
            }
        } catch {
            run("The file couldn’t be imported.") { throw error }
        }
    }

    /// Replace Entries From File: another file's entries in place of a list kept on this Mac's, read as the list's form.
    func replaceEntries(of list: Blocklist) {
        let panel = NSOpenPanel()
        panel.title = "Replace Entries"
        panel.message = "Choose a file whose entries take the place of “\(list.name)”’s."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        open(panel) { [weak self] url in
            self?.run("The entries couldn’t be replaced.") {
                let data = try Self.readListFile(url)
                guard let current = self?.state.library.blocklist(list.id) else { return }
                try await self?.state.saveFile(current, data)
            }
        }
    }

    /// A file's bytes, once its size is known to be one GuardDog reads.
    static func readListFile(_ url: URL) throws -> Data {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Blocklist.sizeLimit {
            throw FilterLinkError("The file is larger than GuardDog reads (64 MB).")
        }
        let data = try Data(contentsOf: url)
        guard data.count <= Blocklist.sizeLimit else { throw FilterLinkError("The file is larger than GuardDog reads (64 MB).") }
        return data
    }
}

/// A list of one's own, from a file: named, its form chosen (Automatic tells it from what it holds), and kept on this
/// Mac, never downloaded.
struct BlocklistFromFileView: View {
    let actions: RuleActions
    let file: Data
    let closer: SheetCloser
    @State private var name: String
    @State private var format = BlocklistFormat.automatic
    @State private var isEnabled = true
    @State private var read: Result<BlocklistContent, Error>?
    @State private var isBusy = false
    @State private var failure: String?

    init(actions: RuleActions, file: Data, name: String, closer: SheetCloser) {
        self.actions = actions
        self.file = file
        self.closer = closer
        _name = State(initialValue: name)
    }

    private var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the list a name." }
        if case let .failure(error) = read { return error.localizedDescription }
        return read == nil ? "Reading the file…" : nil
    }

    var body: some View {
        SheetFrame(title: "Add a Blocklist from a File", symbol: OrganizeTiles.blocklistSymbol, palette: OrganizeTiles.blocklist) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("My Blocklist"))
                    Picker("Format", selection: $format) {
                        ForEach(BlocklistFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    LabeledContent("Entries") { Text(summary).foregroundStyle(Theme.textSecondary).monospacedDigit() }
                    Toggle("Turn the list on", isOn: $isEnabled)
                } footer: {
                    Text("The list is kept on this Mac and never downloaded. Every entry denies connections from every app, unless a rule allows them.")
                        .sheetNote()
                }
            }
            .sheetForm()
            .frame(height: 230)
        } foot: {
            SheetFooter(problem: problem, failure: failure, saveTitle: "Add List", isBusy: isBusy, closer: closer, save: save)
        }
        .frame(width: 500)
        .task(id: format) {
            read = nil
            let file = file, format = format
            let result = await Task.detached { Result { try BlocklistParser.parse(file, format: format) } }.value
            read = result
        }
    }

    private var summary: String {
        switch read {
        case nil: "Reading…"
        case let .success(content):
            "\(content.count.formatted())" + (format == .automatic ? ", read as \(BlocklistParser.detect(file).title.lowercased())" : "")
                + (content.skipped == 1 ? " (1 line skipped)" : content.skipped > 1 ? " (\(content.skipped.formatted()) lines skipped)" : "")
        case .failure: "None"
        }
    }

    private func save() {
        let list = Blocklist(name: name.trimmingCharacters(in: .whitespaces), format: format, isEnabled: isEnabled, subscription: nil)
        let actions = actions, file = file
        saveFromSheet(closer, busy: $isBusy, failure: $failure) {
            try await actions.state.saveFile(list, file)
            actions.app.monitor.sidebar = .blocklist(list.id)
        }
    }
}

/// A blocklists file's lists, to choose which to add: those here already are shown as such, and one kept on this Mac by
/// the same name can take the file's entries.
struct BlocklistImportView: View {
    let actions: RuleActions
    let plan: BlocklistImportPlan
    let closer: SheetCloser
    @State private var chosen: Set<Int>
    @State private var turnsOff = true
    @State private var isBusy = false
    @State private var failure: String?

    init(actions: RuleActions, plan: BlocklistImportPlan, closer: SheetCloser) {
        self.actions = actions
        self.plan = plan
        self.closer = closer
        _chosen = State(initialValue: Set(plan.entries.filter(\.isChosenFirst).map(\.id)))
    }

    private var problem: String? {
        if chosen.isEmpty, !(turnsOff && !plan.turnedOff.isEmpty) {
            return plan.entries.contains(where: \.canImport) ? "Choose the lists to import." : "There’s nothing in the file to import."
        }
        return nil
    }

    var body: some View {
        SheetFrame(title: "Import Blocklists", symbol: "square.and.arrow.down", palette: OrganizeTiles.blocklist) {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(plan.entries) { entry in
                            row(entry)
                            if entry.id != plan.entries.last?.id {
                                Rectangle().fill(Theme.divider).frame(height: 1).padding(.leading, 76)
                            }
                        }
                    }
                }
                .frame(height: min(340, max(150, CGFloat(plan.entries.count) * 72)))
                .background(SheetLook.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.divider))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Blocklists in the file")
                if !plan.turnedOff.isEmpty {
                    Toggle(plan.turnedOff.count == 1 ? "Turn off the entry the file turned off" : "Turn off the \(plan.turnedOff.count.formatted()) entries the file turned off",
                           isOn: $turnsOff)
                        .toggleStyle(.checkbox)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        } foot: {
            SheetFooter(problem: problem, failure: failure, saveTitle: "Import", isBusy: isBusy, closer: closer, save: save)
        }
        .frame(width: 520)
    }

    private func row(_ entry: BlocklistImportPlan.Entry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle(entry.item.name, isOn: Binding(get: { chosen.contains(entry.id) }, set: { on in
                if on { chosen.insert(entry.id) } else { chosen.remove(entry.id) }
            }))
            .labelsHidden()
            .toggleStyle(TickBoxStyle())
            .disabled(!entry.canImport)
            .padding(.top, 7)
            IconTile(symbol: OrganizeTiles.blocklistSymbol, palette: entry.canImport ? OrganizeTiles.blocklist : .slate, size: 32)
            // What can't be imported is told by its slate tile and its words, in the quieter grey rather than faded.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.list?.name ?? entry.item.name).font(.gd(13, .semibold))
                        .foregroundStyle(entry.canImport ? Theme.textPrimary : Theme.textSecondary).lineLimit(1)
                    if !entry.item.isEnabled { Text("off").font(.gd(11)).foregroundStyle(Theme.textSecondary) }
                }
                Text(detail(entry)).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                if let note = note(entry) {
                    Text(note.text).font(.gd(11.5)).foregroundStyle(note.isProblem ? Theme.danger : Theme.textSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ entry: BlocklistImportPlan.Entry) -> String {
        let item = entry.item
        if let address = item.address {
            // A form told from the list once it's downloaded isn't named.
            let parts = [item.format == .automatic ? nil : item.format.title, address.host() ?? address.absoluteString,
                         (item.interval ?? .daily).title.lowercased()]
            return parts.compactMap { $0 }.joined(separator: " · ")
        }
        let format = item.format == .automatic ? item.file.map { BlocklistParser.detect($0).title } ?? item.format.title : item.format.title
        let count = entry.entryCount.map { $0 == 1 ? " · 1 entry" : " · \($0.formatted()) entries" } ?? ""
        return "\(format) · from a file" + count
    }

    private func note(_ entry: BlocklistImportPlan.Entry) -> (text: String, isProblem: Bool)? {
        switch entry.status {
        case .new:
            guard let name = entry.list?.name, name != entry.item.name.trimmingCharacters(in: .whitespaces) else { return nil }
            return ("Added as “\(name)”: the name is taken.", false)
        case let .alreadyAdded(name): return ("Added already, as “\(name)”.", false)
        case let .replaces(name): return ("Its entries take the place of “\(name)”’s, which is kept on this Mac too.", false)
        case let .unreadable(reason): return (reason, true)
        }
    }

    private func save() {
        let entries = plan.entries.filter { chosen.contains($0.id) }
        let turnedOff = turnsOff ? plan.turnedOff : []
        let actions = actions
        saveFromSheet(closer, busy: $isBusy, failure: $failure) {
            for entry in entries {
                guard let list = entry.list else { continue }
                if let file = entry.item.file {
                    try await actions.state.saveFile(list, file)
                } else {
                    try await actions.state.save(list)
                }
            }
            if !turnedOff.isEmpty { try await actions.state.setEntries(turnedOff, enabled: false) }
            actions.app.monitor.sidebar = .blocklists
        }
    }
}

/// The Format menu under Export Entries' save panel: text, one entry per line, or the JSON rule-group format.
@MainActor
final class EntriesFormatChooser: NSObject {
    enum Format { case text, json }

    private(set) var format = Format.text
    let view: NSView
    private weak var panel: NSSavePanel?

    init(panel: NSSavePanel) {
        self.panel = panel
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.addItems(withTitles: ["Text, One Entry per Line (.txt)", "JSON Rule Group (.json)"])
        popUp.toolTip = "Most tools read text. Read back as a list, each name in it blocks the names under it too; JSON keeps the names blocked exactly as they are."
        popUp.setAccessibilityLabel("Format")
        let label = NSTextField(labelWithString: "Format:")
        let stack = NSStackView(views: [label, popUp])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        stack.setFrameSize(stack.fittingSize)
        view = stack
        super.init()
        popUp.target = self
        popUp.action = #selector(changed(_:))
    }

    /// Chooses a format, as the menu does.
    func choose(_ format: Format) {
        self.format = format
        guard let panel else { return }
        panel.allowedContentTypes = [format == .json ? .json : .plainText]
        panel.nameFieldStringValue = (panel.nameFieldStringValue as NSString).deletingPathExtension + (format == .json ? ".json" : ".txt")
    }

    @objc private func changed(_ sender: NSPopUpButton) {
        choose(sender.indexOfSelectedItem == 1 ? .json : .text)
    }
}

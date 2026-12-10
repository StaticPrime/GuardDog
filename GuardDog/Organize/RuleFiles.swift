import AppKit
import GuardDogKit
import SwiftUI
import UniformTypeIdentifiers

/// File ▸ Import Rules, Export Rules, Back Up and Restore.
extension RuleActions {
    static let ruleFileType = UTType(filenameExtension: RuleFile.fileExtension) ?? .json
    static let sharedRuleFileType = UTType(filenameExtension: RuleFile.sharedFileExtension) ?? .json
    static let backupType = UTType(filenameExtension: FilterBackup.fileExtension) ?? .json

    // MARK: Export

    /// Export: the rules given (none: every rule of the person's own) in GuardDog's rule file, or in the shared JSON
    /// rule-group format other tools read (programs by path only, and only what the format can hold).
    func exportRules(_ ids: [UUID] = [], name: String? = nil) {
        let wanted = Set(ids)
        let rules = ids.isEmpty
            ? state.rules.filter { $0.origin != .factory && !state.isSubscribed($0) }
            : state.rules.filter { wanted.contains($0.id) }
        guard !rules.isEmpty else { return }
        let title = name ?? (rules.count == 1 ? (rules[0].process.program?.identity.displayName ?? "Rule") : "GuardDog Rules")
        let panel = NSSavePanel()
        panel.title = "Export Rules"
        panel.message = rules.count == 1 ? "Export the rule to a file." : "Export \(rules.count) rules to a file."
        panel.nameFieldStringValue = title + "." + RuleFile.fileExtension
        panel.allowedContentTypes = [Self.ruleFileType]
        let chooser = ExportFormatChooser(panel: panel)
        panel.accessoryView = chooser.view
        save(panel) { [weak self] url in
            switch chooser.format {
            case .own:
                try OwnerOnlyFile.write(RuleFile.export(rules, name: title), to: url)
            case .shared:
                let (data, skipped) = try RuleFile.exportShared(rules, name: title)
                try OwnerOnlyFile.write(data, to: url)
                if !skipped.isEmpty { self?.tellLeftOut(skipped, of: rules.count) }
            }
        }
    }

    /// The rules the shared format couldn't hold.
    private func tellLeftOut(_ skipped: [String], of total: Int) {
        let alert = NSAlert()
        alert.messageText = skipped.count == total ? "None of the rules could be exported in the shared format"
            : "\(skipped.count) of \(total) rules were left out"
        let shown = skipped.prefix(6).map { "• " + $0 }.joined(separator: "\n")
        alert.informativeText = "The shared format has no place for them:\n\n" + shown
            + (skipped.count > 6 ? "\n…and \(skipped.count - 6) more." : "")
            + "\n\nGuardDog’s own format keeps every rule as it is."
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    /// Saves where the panel says. Rule files and backups describe people's programs and where they connect, so each is
    /// written for its owner alone (`OwnerOnlyFile`).
    private func save(_ panel: NSSavePanel, failure: String = "The file couldn’t be saved.", _ write: @escaping (URL) throws -> Void) {
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.run(failure) { try write(url) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    private func open(_ panel: NSOpenPanel, _ read: @escaping (URL) -> Void) {
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            read(url)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    // MARK: Import

    /// File ▸ Import Rules: a rule file, read, then shown so its rules can be put where they belong.
    func importRules() {
        let panel = NSOpenPanel()
        panel.title = "Import Rules"
        panel.message = "Choose a GuardDog rule file, or a JSON rule-group file."
        panel.allowedContentTypes = [Self.ruleFileType, Self.sharedRuleFileType, .json]
        panel.allowsMultipleSelection = false
        open(panel) { [weak self] url in self?.importRules(from: url) }
    }

    func importRules(from url: URL) {
        do {
            let file = try RuleFile.read(try Data(contentsOf: url))
            let name = file.name.isEmpty ? url.deletingPathExtension().lastPathComponent : file.name
            // The open panel's sheet has to finish closing before another sheet opens.
            DispatchQueue.main.async { [self] in
                SheetPresenter.show("Import Rules", id: "GuardDogImport", over: window) { closer in
                    ImportView(actions: self, file: file, name: name, closer: closer)
                }
            }
        } catch {
            run("The file couldn’t be imported.") { throw error }
        }
    }

    // MARK: Back up and restore

    /// File ▸ Back Up: every rule, group, blocklist, profile and setting, saved to a file.
    func backUp() {
        run("The backup couldn’t be made.") {
            guard case let .backup(backup) = try await self.state.ask(.backup) else { throw FilterLinkError("GuardDog’s network filter answered something unexpected.") }
            let data = try backup.encoded()
            let panel = NSSavePanel()
            panel.title = "Back Up"
            panel.message = "Save GuardDog’s rules, groups, blocklists, profiles and settings."
            panel.nameFieldStringValue = "GuardDog Backup \(backup.created.formatted(.iso8601.year().month().day())).\(FilterBackup.fileExtension)"
            panel.allowedContentTypes = [Self.backupType]
            self.save(panel, failure: "The backup couldn’t be saved.") { url in try OwnerOnlyFile.write(data, to: url) }
        }
    }

    /// File ▸ Restore: a backup GuardDog made by itself, or one from a file.
    func restore() {
        run("The backups couldn’t be listed.") {
            guard case let .backups(backups) = try await self.state.ask(.backups) else {
                throw FilterLinkError("GuardDog’s network filter answered something unexpected.")
            }
            SheetPresenter.show("Restore", id: "GuardDogRestore", over: self.window) { closer in
                RestoreView(actions: self, backups: backups, closer: closer)
            }
        }
    }

    /// Restores a backup, with an administrator's authorization (none is asked for with sample data).
    func restore(_ source: RestoreView.Source) async throws {
        let prompt = "GuardDog wants to replace its rules and settings with a backup."
        let send: (Data) async throws -> Void = { authorization in
            switch source {
            case let .automatic(info): try await self.state.perform(.restoreBackup(info.name, authorization: authorization))
            case let .file(backup, _): try await self.state.perform(.restore(backup, authorization: authorization))
            }
        }
        if app.isSample {
            try await send(Data())
        } else {
            try await AdminAuthorization.run(right: "com.pugglesoft.GuardDog.restore", prompt: prompt, send)
        }
        await state.refreshRules()
    }
}

/// What to do with an imported rule file: where its rules go, in which profiles, and what happens to rules already there.
struct ImportView: View {
    let actions: RuleActions
    let file: RuleFile
    let closer: SheetCloser

    enum Destination: Hashable {
        case newGroup, noGroup
        case group(UUID)
    }

    @State private var destination: Destination = .newGroup
    @State private var groupName: String
    @State private var profile: UUID?
    @State private var policy = MergePolicy.preferExisting
    @State private var deniesListed = true
    @State private var isBusy = false
    @State private var failure: String?

    init(actions: RuleActions, file: RuleFile, name: String, closer: SheetCloser) {
        self.actions = actions
        self.file = file
        self.closer = closer
        _groupName = State(initialValue: name)
    }

    private var state: FilterState { actions.state }
    private var listed: Int { file.deniedHosts.count + file.deniedDomains.count + file.deniedAddresses.count }

    private var problem: String? {
        if destination == .newGroup, groupName.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the new group a name." }
        if file.rules.isEmpty, !deniesListed { return "There’s nothing left to import." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(groupName.isEmpty ? "Rules" : groupName).font(.gd(14, .semibold)).foregroundStyle(Theme.textPrimary)
                Text(summary).font(.gd(12)).foregroundStyle(Theme.textSecondary)
                if !file.description.isEmpty {
                    Text(file.description).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(3)
                }
            }
            .padding(16)
            Divider()
            Form {
                Section {
                    Picker("Put the rules in", selection: $destination) {
                        Text("A new group").tag(Destination.newGroup)
                        Text("No group").tag(Destination.noGroup)
                        let groups = state.library.groups.filter { $0.kind == .local }
                        if !groups.isEmpty {
                            Divider()
                            ForEach(groups) { Text($0.name).tag(Destination.group($0.id)) }
                        }
                    }
                    if destination == .newGroup {
                        TextField("Group name", text: $groupName)
                    }
                    if !state.library.profiles.isEmpty {
                        Picker("Applies", selection: $profile) {
                            Text("In every profile").tag(UUID?.none)
                            ForEach(state.library.profiles) { Text("In \($0.name)").tag(UUID?.some($0.id)) }
                        }
                    }
                    if destination != .newGroup {
                        Picker("Rules already there", selection: $policy) {
                            ForEach(policies, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    if listed > 0 {
                        Toggle(listed == 1 ? "Deny the host, domain or address it lists, for every app"
                                   : "Deny the \(listed.formatted()) hosts, domains and addresses it lists, for every app", isOn: $deniesListed)
                    }
                } footer: {
                    Text(footer).font(.gd(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !file.skipped.isEmpty {
                    Section("Left out (\(file.skipped.count))") {
                        ForEach(Array(file.skipped.prefix(50).enumerated()), id: \.offset) { _, line in
                            Text(line).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: file.skipped.isEmpty ? 300 : 420)
            Divider()
            SheetFooter(problem: problem, failure: failure, saveTitle: "Import", isBusy: isBusy, closer: closer, save: importRules)
        }
        .frame(width: 540)
    }

    /// Replacing is offered only for a group: the rules in no group are every rule not filed.
    private var policies: [MergePolicy] {
        if case .group = destination { return MergePolicy.allCases }
        return [.preferExisting, .preferImported]
    }

    private var summary: String {
        var parts = ["\(file.rules.count) \(file.rules.count == 1 ? "rule" : "rules")"]
        if listed == 1 { parts.append("1 listed host, domain or address") }
        if listed > 1 { parts.append("\(listed.formatted()) listed hosts, domains and addresses") }
        return parts.joined(separator: " and ")
    }

    private var footer: String {
        switch policy {
        case .replace where destination != .newGroup && destination != .noGroup:
            "The group’s rules are deleted and the imported ones take their place."
        case .preferImported:
            "A rule already there for the same app and connections takes the imported rule’s action, priority and state."
        default:
            "A rule already there for the same app and connections is kept as it is; the imported one is left out."
        }
    }

    private func importRules() {
        let made = Self.changes(file: file, destination: destination, groupName: groupName, profile: profile,
                                policy: policies.contains(policy) ? policy : .preferExisting, deniesListed: deniesListed, state: state)
        let actions = actions
        let target: SidebarItem = made.groupID.map(SidebarItem.group) ?? .rules(.all)
        saveFromSheet(closer, busy: $isBusy, failure: $failure) {
            try await actions.state.change(made.changes)
            actions.app.monitor.sidebar = target
        }
    }

    /// What importing a file asks of the filter: a new group if one is wanted, and the rules (with deny rules for the
    /// hosts, domains and addresses it lists, if wanted) merged with those already where they're put.
    static func changes(file: RuleFile, destination: Destination, groupName: String, profile: UUID?, policy: MergePolicy,
                        deniesListed: Bool, state: FilterState, now: Date = Date()) -> (changes: RuleChanges, groupID: UUID?) {
        var rules = file.rules
        if deniesListed {
            let lists: [RemoteMatch] = [
                file.deniedHosts.isEmpty ? nil : .hosts(file.deniedHosts),
                file.deniedDomains.isEmpty ? nil : .domains(file.deniedDomains),
                file.deniedAddresses.isEmpty ? nil : .addresses(file.deniedAddresses),
            ].compactMap { $0 }
            rules += lists.map { Rule(process: .any, direction: .outgoing, remote: $0, action: .deny, origin: .imported, created: now) }
        }
        var changes = RuleChanges()
        let groupID: UUID?
        switch destination {
        case .newGroup:
            let group = RuleGroup(name: groupName.trimmingCharacters(in: .whitespaces), notes: file.description, created: now)
            changes.groups = [group]
            groupID = group.id
        case .noGroup: groupID = nil
        case let .group(id): groupID = id
        }
        rules = rules.map { rule in
            var rule = rule
            rule.groupID = groupID
            rule.profileID = profile
            return rule
        }
        let existing = destination == .newGroup ? [] : state.rules.filter { $0.groupID == groupID && $0.profileID == profile && !state.isSubscribed($0) }
        let merged = RuleMerge.merge(existing: existing, imported: rules, policy: policy)
        changes.add = merged.add
        changes.update = merged.update
        changes.delete = merged.delete
        return (changes, groupID)
    }
}

/// File ▸ Restore: one of the backups GuardDog makes each day, or a backup file; restoring needs an administrator.
struct RestoreView: View {
    let actions: RuleActions
    let backups: [BackupInfo]
    let closer: SheetCloser

    enum Source: Equatable {
        case automatic(BackupInfo)
        case file(FilterBackup, name: String)
    }

    @State private var chosen: String?
    @State private var fromFile: Source?
    @State private var isBusy = false
    @State private var failure: String?

    private var source: Source? {
        if let fromFile { return fromFile }
        return backups.first { $0.name == chosen }.map(Source.automatic)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Restoring replaces every rule, group, blocklist, profile and setting with the backup’s. GuardDog backs itself up once a day, keeps the last \(BackupStore.kept) backups, and keeps what was in place before the last restore.")
                .font(.gd(12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(16)
            Divider()
            if case let .file(backup, name) = fromFile {
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.gd(13, .semibold))
                    Text("Made \(backup.created.formatted(date: .abbreviated, time: .shortened)) by GuardDog \(backup.appVersion)")
                        .font(.gd(12)).foregroundStyle(Theme.textSecondary)
                    Text("\(backup.rules.count) rules · \(backup.library.groups.count) groups · \(backup.library.blocklists.count) blocklists · \(backup.library.profiles.count) profiles")
                        .font(.gd(12)).foregroundStyle(Theme.textSecondary)
                    Button("Choose Another…") { chooseFile() }
                }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
            } else if backups.isEmpty {
                EmptyStateView(symbol: "clock.arrow.circlepath", title: "No backups yet", message: "GuardDog makes its first one a while after its network filter starts.")
                    .frame(height: 200)
            } else {
                List(backups, selection: $chosen) { info in
                    HStack {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.accent)
                        Text(info.isBeforeRestore ? "Before the last restore, \(info.created.formatted(date: .abbreviated, time: .shortened))" : info.created.formatted(date: .complete, time: .shortened))
                        Spacer()
                        Text(ByteText.string(UInt64(info.size))).foregroundStyle(Theme.textSecondary).monospacedDigit()
                    }
                    .tag(info.name)
                }
                .frame(height: 200)
                .accessibilityLabel("Backups")
            }
            Divider()
            HStack {
                if fromFile == nil { Button("Choose a File…") { chooseFile() } }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").font(.gd(11.5)).foregroundStyle(Theme.danger).lineLimit(2)
                }
                Spacer()
                Button("Cancel") { closer.close() }
                    .keyboardShortcut(.cancelAction)
                Button("Restore…") { restore() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(source == nil || isBusy)
            }
            .padding(12)
        }
        .frame(width: 500)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Restore"
        panel.message = "Choose a GuardDog backup."
        panel.allowedContentTypes = [RuleActions.backupType, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            fromFile = .file(try FilterBackup.read(try Data(contentsOf: url)), name: url.lastPathComponent)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    private func restore() {
        guard let source else { return }
        isBusy = true
        failure = nil
        Task {
            do {
                try await actions.restore(source)
                closer.close()
            } catch is AdminAuthorization.Canceled {
                // Nothing changes.
            } catch {
                failure = error.localizedDescription
            }
            isBusy = false
        }
    }
}

/// The Format menu under Export's save panel: GuardDog's own rule file, or the shared JSON rule-group format.
@MainActor
final class ExportFormatChooser: NSObject {
    enum Format { case own, shared }

    private(set) var format = Format.own
    let view: NSView
    private weak var panel: NSSavePanel?

    init(panel: NSSavePanel) {
        self.panel = panel
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.addItems(withTitles: ["GuardDog Rules (.\(RuleFile.fileExtension))", "Shared Rule Group (.\(RuleFile.sharedFileExtension))"])
        popUp.toolTip = "The shared format is read by other tools. It knows programs by path only, and holds only lasting Allow, Deny and Ask rules."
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

    @objc private func changed(_ sender: NSPopUpButton) {
        format = sender.indexOfSelectedItem == 1 ? .shared : .own
        guard let panel else { return }
        let fileExtension = format == .shared ? RuleFile.sharedFileExtension : RuleFile.fileExtension
        panel.allowedContentTypes = [format == .shared ? RuleActions.sharedRuleFileType : RuleActions.ruleFileType]
        panel.nameFieldStringValue = (panel.nameFieldStringValue as NSString).deletingPathExtension + "." + fileExtension
    }
}

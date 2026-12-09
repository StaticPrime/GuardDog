import AppKit
import GuardDogKit
import SwiftUI
import UniformTypeIdentifiers

/// File ▸ Import from Another Firewall: the backup another firewall writes of everything it has, read, shown with what
/// importing it would change and what GuardDog can't take, and put in place as a restore is (an administrator is
/// asked, and File ▸ Restore ▸ "Before the last restore" undoes it).
extension RuleActions {
    static let migrationType = UTType(filenameExtension: Migration.fileExtension) ?? .json

    /// Chooses a backup and shows what importing it would do. `finished` is told whether it was imported: the first
    /// run's setup asks how GuardDog should start again when it wasn't.
    func importFromAnotherFirewall(finished: ((Bool) -> Void)? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Import from Another Firewall"
        panel.message = "Choose the backup another firewall made of its rules, blocklists and settings."
        panel.allowedContentTypes = [Self.migrationType, .json]
        panel.allowsMultipleSelection = false
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else {
                finished?(false)
                return
            }
            importFromAnotherFirewall(url, finished: finished)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    /// Reads a backup another firewall made (off the main thread: it can be large, and the apps on the Mac are looked
    /// for) and shows what importing it would do.
    func importFromAnotherFirewall(_ url: URL, finished: ((Bool) -> Void)? = nil) {
        let apps = app.isSample ? ModeChoiceSheet.sampleApps : nil
        let catalog = Self.catalog
        Task {
            do {
                let migration = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: url)
                    return try Migration.read(data, context: .person(getuid(), apps: apps ?? InstalledApps.scan(), catalog: catalog))
                }.value
                let current = try await currentBackup()
                SheetPresenter.show("Import from Another Firewall", id: "GuardDogMigration", over: window) { closer in
                    MigrationView(actions: self, migration: migration, current: current, name: url.lastPathComponent, closer: closer,
                                  finished: finished)
                }
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "“\(url.lastPathComponent)” can’t be imported."
                alert.informativeText = error.localizedDescription
                if let window {
                    alert.beginSheetModal(for: window) { _ in finished?(false) }
                } else {
                    alert.runModal()
                    finished?(false)
                }
            }
        }
    }

    /// Brings in the parts chosen: GuardDog's backup with them merged in, restored (an administrator is asked; with
    /// sample data, no one), then the person's own settings. They're merged into what GuardDog has now rather than
    /// when the sheet opened, so nothing changed meanwhile is lost.
    @discardableResult
    func importMigration(_ migration: Migration, parts: Set<Migration.Part>, policy: MergePolicy) async throws -> MigrationPlan {
        let plan = migration.plan(into: try await currentBackup(), parts: parts, policy: policy)
        if !plan.changesNothing {
            let send: (Data) async throws -> Void = { authorization in
                try await self.state.perform(.restore(plan.backup, authorization: authorization))
            }
            if app.isSample {
                try await send(Data())
            } else {
                try await AdminAuthorization.run(right: CommandLineTool.restoreRight,
                                                 prompt: "GuardDog wants to bring in another firewall’s rules and settings.", send)
            }
        }
        for setting in plan.personalSettings {
            var helper = app.settings.helper
            setting.apply(to: &helper)
            if helper != app.settings.helper { app.settings.helper = helper }
            var preferences = app.settings.preferences
            setting.apply(to: &preferences)
            if preferences != app.settings.preferences { app.settings.preferences = preferences }
        }
        await state.refreshRules()
        return plan
    }

    /// What GuardDog has now, as a backup.
    private func currentBackup() async throws -> FilterBackup {
        guard case let .backup(backup) = try await state.ask(.backup) else {
            throw FilterLinkError("GuardDog’s network filter answered something unexpected.")
        }
        return backup
    }
}

/// What importing another firewall's backup would do: the parts to bring in, what becomes of what GuardDog has about
/// the same connections, each change, and what GuardDog can't take and why.
struct MigrationView: View {
    let actions: RuleActions
    let migration: Migration
    /// What GuardDog had as the sheet opened, for saying what changes.
    let current: FilterBackup
    let name: String
    let closer: SheetCloser
    let finished: ((Bool) -> Void)?

    @State private var parts: Set<Migration.Part>
    @State private var policy = MergePolicy.preferExisting
    @State private var isBusy = false
    @State private var failure: String?

    init(actions: RuleActions, migration: Migration, current: FilterBackup, name: String, closer: SheetCloser, finished: ((Bool) -> Void)? = nil) {
        self.actions = actions
        self.migration = migration
        self.current = current
        self.name = name
        self.closer = closer
        self.finished = finished
        _parts = State(initialValue: Set(Migration.Part.allCases.filter(migration.has)))
    }

    /// The parts the backup has anything in.
    private var available: [Migration.Part] { Migration.Part.allCases.filter(migration.has) }

    var body: some View {
        let plan = migration.plan(into: current, parts: parts, policy: policy)
        let personal = Migration.Setting.changing(plan.personalSettings, helper: actions.app.settings.helper, app: actions.app.settings.preferences)
        let changes = plan.lines + personal.map { "Sets “\($0.title)” to \($0.valueText)" }
        let leftOut = migration.leftOut.filter { parts.contains($0.part) || !available.contains($0.part) }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.gd(14, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                Text(summary).font(.gd(12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            Divider()
            Form {
                if !available.isEmpty {
                    Section {
                        ForEach(available, id: \.self) { part in
                            Toggle(part.title, isOn: chosen(part))
                        }
                        if parts.contains(.rules) || parts.contains(.lists) {
                            Picker("What GuardDog has", selection: $policy) {
                                ForEach(MergePolicy.allCases.reversed(), id: \.self) { Text(Self.title($0)).tag($0) }
                            }
                        }
                    } header: {
                        Text("Bring in")
                    } footer: {
                        if !policyText.isEmpty {
                            Text(policyText).font(.gd(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Section {
                        if changes.isEmpty {
                            Text("Nothing: GuardDog has everything chosen already.").font(.gd(12)).foregroundStyle(Theme.textSecondary)
                        }
                        ForEach(Array(changes.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.gd(12)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                        }
                    } header: {
                        Text("What changes")
                    } footer: {
                        if !plan.changesNothing {
                            Text("Importing asks for an administrator’s name and password. What GuardDog has now is kept: File ▸ Restore ▸ “Before the last restore” puts it back.")
                                .font(.gd(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !leftOut.isEmpty {
                    Section("Left out (\(leftOut.count))") {
                        ForEach(Array(leftOut.enumerated()), id: \.offset) { _, item in
                            Text(item.sentence).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 460)
            Divider()
            SheetFooter(problem: problem(plan, personal: personal), failure: failure, saveTitle: plan.changesNothing ? "Import" : "Import…",
                        isBusy: isBusy, closer: closer, canceled: { finished?(false) }, save: importChosen)
        }
        .frame(width: 560)
    }

    private func chosen(_ part: Migration.Part) -> Binding<Bool> {
        Binding(get: { parts.contains(part) }, set: { on in
            if on { parts.insert(part) } else { parts.remove(part) }
        })
    }

    /// "Holds 40 rules, 9 blocklists and subscriptions and 12 settings".
    private var summary: String {
        func count(_ number: Int, _ one: String, _ many: String) -> String? {
            number == 0 ? nil : "\(number.formatted()) \(number == 1 ? one : many)"
        }
        let held = [
            count(migration.rules.count, "rule", "rules"),
            count(migration.localGroups.count, "group", "groups"),
            count(migration.profiles.count, "profile", "profiles"),
            count(migration.blocklists.count, "blocklist", "blocklists"),
            count(migration.remoteGroups.count, "rule group subscription", "rule group subscriptions"),
            count(migration.settings.count, "setting", "settings"),
        ].compactMap { $0 }
        guard let last = held.last else { return "A backup from another firewall, with nothing in it GuardDog can take." }
        let list = held.count == 1 ? last : held.dropLast().joined(separator: ", ") + " and " + last
        return "A backup from another firewall: \(list)."
    }

    static func title(_ policy: MergePolicy) -> String {
        switch policy {
        case .preferExisting: "Keep it as it is"
        case .preferImported: "Change it to the backup’s"
        case .replace: "Replace your own with the backup’s"
        }
    }

    /// What the merge choice does, for the parts chosen.
    private var policyText: String {
        var sentences: [String] = []
        if parts.contains(.rules) {
            let rules = switch policy {
            case .preferExisting: "Where GuardDog has a rule about the same connections as one in the backup, GuardDog’s stays as it is and the backup’s is left out."
            case .preferImported: "Where GuardDog has a rule about the same connections as one in the backup, GuardDog’s takes the backup’s action, priority and state."
            case .replace: "Your own rules and groups go, and the backup’s take their place. The rules that come with GuardDog stay."
            }
            sentences.append(rules)
        }
        if parts.contains(.lists) {
            sentences.append(policy == .preferExisting ? "Blocklists GuardDog has stay on or off as they are."
                             : "Blocklists GuardDog has are turned on or off as they were in the backup.")
        }
        return sentences.joined(separator: " ")
    }

    private func problem(_ plan: MigrationPlan, personal: [Migration.Setting]) -> String? {
        if available.isEmpty { return "Nothing in the backup is something GuardDog can take." }
        if parts.isEmpty { return "Choose what to bring in." }
        if plan.changesNothing, personal.isEmpty { return "GuardDog has everything chosen already." }
        return nil
    }

    private func importChosen() {
        let actions = actions
        let migration = migration
        let parts = parts
        let policy = policy
        let finished = finished
        isBusy = true
        failure = nil
        Task {
            do {
                let plan = try await actions.importMigration(migration, parts: parts, policy: policy)
                closer.close()
                if plan.rulesAdded > 0 { actions.app.monitor.sidebar = .rules(.all) }
                finished?(true)
            } catch is AdminAuthorization.Canceled {
                // Nothing changes: the sheet stays, to try again or cancel.
            } catch {
                failure = error.localizedDescription
            }
            isBusy = false
        }
    }
}

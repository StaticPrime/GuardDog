import AppKit
import GuardDogKit

/// What can be done to rules from the window: the editor, approving, turning rules on and off, deleting, and allowing
/// or denying what's chosen in the Monitor. Anything the filter refuses is said in an alert.
@MainActor
final class RuleActions {
    unowned let app: AppModel

    init(app: AppModel) {
        self.app = app
    }

    private var window: NSWindow? { app.mainWindow?.window }
    private var state: FilterState { app.state }

    /// Runs a change, and says what went wrong if it did.
    func run(_ failure: String, _ body: @escaping () async throws -> Void) {
        Task {
            do {
                try await body()
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = failure
                alert.informativeText = error.localizedDescription
                if let window { alert.beginSheetModal(for: window) { _ in } } else { alert.runModal() }
            }
        }
    }

    // MARK: The editor

    /// The programs the Monitor has seen, and the processes seen connecting for each.
    private var known: (programs: [ProcessIdentity], vias: [String: [ProcessIdentity]]) {
        let programs = app.monitor.allApps.map(\.identity).filter { !$0.isUnknown }
        var vias: [String: [ProcessIdentity]] = [:]
        for summary in app.monitor.allApps {
            let seen = app.monitor.flows(for: .app(summary.id)).compactMap(\.facts.via)
            var unique: [ProcessIdentity] = []
            for via in seen where !unique.contains(where: { $0.key == via.key }) { unique.append(via) }
            if !unique.isEmpty { vias[summary.id] = unique }
        }
        return (programs, vias)
    }

    /// A draft for a new rule, shaped like what's chosen in the Monitor when something is.
    func newDraft() -> RuleDraft {
        let known = known
        let template = app.monitor.sidebar.isRules ? nil : app.monitor.selection.flatMap { rule(for: $0, action: .allow, duration: nil) }
        return RuleDraft(rule: nil, template: template, programs: known.programs, vias: known.vias)
    }

    func draft(editing rule: Rule) -> RuleDraft {
        let known = known
        return RuleDraft(rule: rule, programs: known.programs, vias: known.vias)
    }

    /// File ▸ New Rule (⌘N).
    func newRule() {
        RuleEditorSheet.show(newDraft(), over: window, actions: self)
    }

    func edit(_ rule: Rule) {
        RuleEditorSheet.show(draft(editing: rule), over: window, actions: self)
    }

    /// Saves a draft: adds the new rule, or changes the one it was made from. Throws what the filter refused.
    func save(_ draft: RuleDraft) async throws {
        let rule = try draft.makeRule()
        if draft.isNew { try await state.add([rule]) } else { try await state.update([rule]) }
    }

    // MARK: Changing rules

    func approve(_ ids: [UUID]) {
        run("The rules couldn’t be approved.") { try await self.state.approve(ids) }
    }

    func setEnabled(_ ids: [UUID], _ enabled: Bool) {
        run(enabled ? "The rules couldn’t be turned on." : "The rules couldn’t be turned off.") { try await self.state.setEnabled(ids, enabled) }
    }

    /// Deletes rules, after asking.
    func delete(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let rules = state.rules.filter { ids.contains($0.id) }
        let alert = NSAlert()
        alert.messageText = rules.count == 1 ? "Delete this rule?" : "Delete \(rules.count) rules?"
        alert.informativeText = rules.count == 1 ? rules[0].sentence + "." : "The connections they decided will be decided by the other rules, or asked about."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let delete = { [weak self] in
            guard let self else { return }
            app.monitor.ruleSelection.subtract(ids)
            run("The rules couldn’t be deleted.") { try await self.state.delete(ids) }
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { delete() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            delete()
        }
    }

    // MARK: The Monitor

    /// A rule that covers exactly what a Monitor row shows: an app's connections (both ways, anywhere), or its
    /// connections to one host (by name, or by address when its name isn't known).
    func rule(for selection: MonitorSelection, action: RuleAction, duration: TimeInterval?) -> Rule? {
        guard let summary = app.monitor.app(selection.appID), !summary.identity.isUnknown else { return nil }
        let lifetime: RuleLifetime = duration.map { .until(Date().addingTimeInterval($0)) } ?? .forever
        let process = ProcessMatch.program(ProgramMatch(identity: summary.identity))
        switch selection {
        case .app:
            return Rule(process: process, direction: .both, action: action, lifetime: lifetime, origin: .monitor)
        case let .host(_, hostID):
            guard let host = app.monitor.host(app: selection.appID, host: hostID) else { return nil }
            let remote: RemoteMatch = IPAddress(host.name) == nil ? .hosts([host.name]) : .addresses(host.addresses)
            return Rule(process: process, direction: DirectionMatch(host.direction), remote: remote, action: action, lifetime: lifetime,
                        origin: .monitor)
        }
    }

    /// Allow or Deny on what's chosen in the Monitor: forever, or for a while.
    func decide(_ selection: MonitorSelection?, _ action: RuleAction, duration: TimeInterval? = nil) {
        guard let selection, let rule = rule(for: selection, action: action, duration: duration) else { return }
        run("The rule couldn’t be made.") { try await self.state.add([rule]) }
    }
}

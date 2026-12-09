import AppKit
import GuardDogKit
import SwiftUI

/// Rules to tidy up: ones that change nothing, ones unused for months, temporary ones that ended, ones for apps whose
/// code changed, and ones that don't check the app's code signature.
struct CleanUpView: View {
    let app: AppModel
    @State private var kind = Kind.redundant

    enum Kind: String, CaseIterable, Hashable {
        case redundant, unused, ended, codeChanged, noIdentityCheck

        var title: String {
            switch self {
            case .redundant: "Redundant"
            case .unused: "Unused"
            case .ended: "Ended"
            case .codeChanged: "Code Changed"
            case .noIdentityCheck: "Not Checked"
            }
        }

        var explanation: String {
            switch self {
            case .redundant:
                "Each of these rules does nothing another rule doesn’t already do: deleting it changes no decision."
            case .unused:
                "These rules haven’t decided a connection for three months or more. Rules that come with GuardDog or from a subscription aren’t listed."
            case .ended:
                "Temporary rules that ended lately. Keep one to make it last forever."
            case .codeChanged:
                "The app at the rule’s path is now signed differently, so the rule no longer applies to it. If you trust the change (an update from the same developer, say), accept it."
            case .noIdentityCheck:
                "These rules apply to whatever program is at the path, however it’s signed. Checking the signature keeps another program from taking the rule over."
            }
        }
    }

    private var state: FilterState { app.state }
    private var monitor: MonitorModel { app.monitor }

    /// Every rule, and what's found among them.
    struct Findings {
        var redundant: [(rule: Rule, coveredBy: Rule)] = []
        var unused: [Rule] = []
        var codeChanged: [(rule: Rule, current: ProcessIdentity)] = []
        var noIdentityCheck: [Rule] = []
    }

    private var findings: Findings { Self.findings(state, seen: monitor.allApps.map(\.identity)) }

    /// What Clean Up finds among the rules, given the apps seen lately.
    static func findings(_ state: FilterState, seen: [ProcessIdentity], now: Date = Date()) -> Findings {
        let rules = state.rules
        var findings = Findings()
        // A list entry could come between an allow rule and a broader one: with lists on, only allow rules that one of
        // higher priority covers count as redundant. Lists only deny, so they never come between deny rules.
        let hasLists = state.library.blocklists.contains(where: \.isEnabled)
        let loose = RuleMaintenance.redundant(rules, library: state.library)
        let strict = hasLists ? RuleMaintenance.redundant(rules, library: state.library, isBlocklisted: { _ in true }) : loose
        findings.redundant = rules.compactMap { rule in
            (rule.action == .deny ? loose[rule.id] : strict[rule.id]).flatMap(state.rule).map { (rule, $0) }
        }
        findings.unused = RuleMaintenance.unused(rules, now: now)
        findings.codeChanged = RuleMaintenance.identityMismatches(rules, seen: seen)
        findings.noIdentityCheck = RuleMaintenance.withoutIdentityCheck(rules).filter { !state.isSubscribed($0) }
        return findings
    }

    private func count(_ kind: Kind, _ findings: Findings) -> Int {
        switch kind {
        case .redundant: findings.redundant.count
        case .unused: findings.unused.count
        case .ended: state.ended.count
        case .codeChanged: findings.codeChanged.count
        case .noIdentityCheck: findings.noIdentityCheck.count
        }
    }

    var body: some View {
        let findings = findings
        VStack(spacing: 0) {
            PageHeader(title: "Clean Up", symbol: SidebarSymbols.cleanUp) {
                bulkButtons(findings)
            }
            VStack(alignment: .leading, spacing: 7) {
                Picker("Show", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { kind in
                        let count = count(kind, findings)
                        Text(count > 0 ? "\(kind.title) \(count)" : kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Text(kind.explanation).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Theme.canvas)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
            content(findings)
        }
        .background(Theme.surface)
        .task(id: kind) { await state.refreshEnded() }
    }

    @ViewBuilder private func bulkButtons(_ findings: Findings) -> some View {
        let chosen = Array(monitor.ruleSelection)
        switch kind {
        case .redundant where !findings.redundant.isEmpty:
            BarButton(title: "Delete All Redundant…", symbol: "trash", help: "Delete every rule listed") {
                app.actions.delete(findings.redundant.map(\.rule.id))
            }
        case .unused where !findings.unused.isEmpty:
            BarButton(title: "Turn Off", help: "Turn the chosen rules off (or all of them, with none chosen)") {
                app.actions.setEnabled(chosen.isEmpty ? findings.unused.map(\.id) : chosen, false)
            }
            BarButton(title: chosen.isEmpty ? "Delete All…" : "Delete…", symbol: "trash", help: "Delete the chosen rules (or all of them)") {
                app.actions.delete(chosen.isEmpty ? findings.unused.map(\.id) : chosen)
            }
        case .codeChanged where !findings.codeChanged.isEmpty:
            BarButton(title: chosen.isEmpty ? "Accept All Changes" : "Accept Change", symbol: "checkmark.seal",
                      help: "The rules apply to the app as it’s signed now") {
                acceptChanges(chosen.isEmpty ? findings.codeChanged : findings.codeChanged.filter { chosen.contains($0.rule.id) })
            }
        case .noIdentityCheck where !findings.noIdentityCheck.isEmpty:
            BarButton(title: chosen.isEmpty ? "Check All" : "Check Signature", symbol: "checkmark.seal",
                      help: "The rules apply only while the app is signed as it is now") {
                checkIdentity(chosen.isEmpty ? findings.noIdentityCheck : findings.noIdentityCheck.filter { chosen.contains($0.id) })
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func content(_ findings: Findings) -> some View {
        switch kind {
        case .redundant:
            if findings.redundant.isEmpty {
                empty("No redundant rules", "Every rule makes a difference.")
            } else {
                RuleFindingTable(app: app, items: findings.redundant.map { ($0.rule, "Covered by: " + $0.coveredBy.sentence) })
            }
        case .unused:
            if findings.unused.isEmpty {
                empty("No unused rules", "Every rule has decided a connection in the last three months.")
            } else {
                RuleFindingTable(app: app, items: findings.unused.map { ($0, "Last used " + RuleText.lastUsed($0)) })
            }
        case .ended:
            EndedRulesTable(app: app)
        case .codeChanged:
            if findings.codeChanged.isEmpty {
                empty("No changed code", "Every app’s rules match the app as it’s signed now.")
            } else {
                RuleFindingTable(app: app, items: findings.codeChanged.map { ($0.rule, "Now signed by " + $0.current.signer.title) })
            }
        case .noIdentityCheck:
            if findings.noIdentityCheck.isEmpty {
                empty("Every rule checks the signature", "Rules for apps apply only while the app is signed as it was.")
            } else {
                RuleFindingTable(app: app, items: findings.noIdentityCheck.map { ($0, $0.process.program?.identity.path ?? "") })
            }
        }
    }

    private func empty(_ title: String, _ message: String) -> some View {
        EmptyStateView(symbol: "checkmark.circle", title: title, message: message)
    }

    /// Accept Change: the rules apply to the apps as they're signed now.
    private func acceptChanges(_ items: [(rule: Rule, current: ProcessIdentity)]) {
        let rules = items.compactMap { item -> Rule? in
            guard case let .program(program) = item.rule.process else { return nil }
            var rule = item.rule
            rule.process = .program(ProgramMatch(identity: item.current, via: program.via, checksIdentity: true))
            return rule
        }
        app.actions.run("The changes couldn’t be accepted.") { try await self.state.update(rules) }
    }

    private func checkIdentity(_ rules: [Rule]) {
        let changed = rules.compactMap { rule -> Rule? in
            guard case let .program(program) = rule.process else { return nil }
            var rule = rule
            rule.process = .program(ProgramMatch(identity: program.identity, via: program.via, checksIdentity: true))
            return rule
        }
        app.actions.run("The rules couldn’t be changed.") { try await self.state.update(changed) }
    }
}

/// Rules found by Clean Up, each with why it's listed; chosen ones show in the inspector.
private struct RuleFindingTable: View {
    let app: AppModel
    let items: [(Rule, String)]

    nonisolated struct Row: Identifiable, Sendable {
        let rule: Rule
        let reason: String
        var id: UUID { rule.id }
    }

    var body: some View {
        let rows = items.map { Row(rule: $0.0, reason: $0.1) }
        Table(rows, selection: Binding(get: { app.monitor.ruleSelection }, set: { app.monitor.ruleSelection = $0 })) {
            TableColumn("Action") { row in ActionCapsule(action: row.rule.action, needsReview: row.rule.needsReview) }
                .width(min: 56, ideal: 64, max: 80)
            TableColumn("Rule") { row in
                HStack(spacing: 6) {
                    ProcessIcon(match: row.rule.process)
                    Text(row.rule.sentence).lineLimit(1).truncationMode(.tail)
                }
                .opacity(row.rule.isEnabled ? 1 : 0.5)
            }
            .width(min: 200, ideal: 300)
            TableColumn("Why") { row in
                Text(row.reason).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.tail).help(row.reason)
            }
            .width(min: 120, ideal: 340)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            RuleMenu(app: app, ids: Array(ids))
        } primaryAction: { ids in
            if let id = ids.first, let rule = app.state.rule(id) { app.actions.edit(rule) }
        }
        .onDeleteCommand { app.actions.delete(app.actions.changeable(Array(app.monitor.ruleSelection)).map(\.id)) }
        .accessibilityLabel("Rules to clean up")
    }
}

/// Temporary rules that ended lately: kept (made to last forever) or forgotten.
private struct EndedRulesTable: View {
    let app: AppModel
    @State private var selection: Set<UUID> = []

    private var state: FilterState { app.state }

    var body: some View {
        let ended = state.ended.sorted { $0.ended > $1.ended }
        if ended.isEmpty {
            EmptyStateView(symbol: "checkmark.circle", title: "No ended rules", message: "Temporary rules that end are listed here for a while.")
        } else {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    BarButton(title: selection.isEmpty ? "Keep All" : "Keep", symbol: "pin", help: "Make the rules last forever") {
                        keep(selection.isEmpty ? ended.map(\.id) : Array(selection))
                    }
                    BarButton(title: selection.isEmpty ? "Forget All" : "Forget", symbol: "trash", help: "Take the rules off this list") {
                        forget(selection.isEmpty ? ended.map(\.id) : Array(selection))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(Theme.bar)
                Table(ended, selection: $selection) {
                    TableColumn("Action") { item in ActionCapsule(action: item.rule.action) }
                        .width(min: 56, ideal: 64, max: 80)
                    TableColumn("Rule") { item in
                        HStack(spacing: 6) {
                            ProcessIcon(match: item.rule.process)
                            Text(item.rule.sentence).lineLimit(1)
                        }
                    }
                    .width(min: 200, ideal: 380)
                    TableColumn("Ended") { item in
                        Text(item.ended.formatted(.relative(presentation: .named))).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    .width(min: 70, ideal: 110)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    Button("Keep Forever") { keep(Array(ids)) }
                    Button("Forget") { forget(Array(ids)) }
                }
                .accessibilityLabel("Ended rules")
            }
        }
    }

    private func keep(_ ids: [UUID]) {
        selection = []
        app.actions.run("The rules couldn’t be kept.") { try await self.state.restoreEnded(ids) }
    }

    private func forget(_ ids: [UUID]) {
        selection = []
        app.actions.run("The rules couldn’t be forgotten.") { try await self.state.forgetEnded(ids) }
    }
}

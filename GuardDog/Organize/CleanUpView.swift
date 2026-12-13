import AppKit
import GuardDogKit
import SwiftUI

/// Rules to tidy up: ones that change nothing, ones another rule always beats, priorities that change nothing, ones
/// unused for a while, temporary ones that ended, ones for programs that are gone, ones for apps whose code changed, and
/// ones that don't check the app's code signature. The kinds are down the left, each on its tile; the chosen kind's
/// rules are on the right, with what can be done with them along the foot.
struct CleanUpView: View {
    let app: AppModel
    @State private var kind = Kind.redundant
    @State private var unusedAge = UnusedAge.threeMonths
    /// The ended rules chosen, which Keep and Forget act on (all of them, with none chosen).
    @State private var endedChosen: Set<UUID> = []

    enum Kind: String, CaseIterable, Hashable {
        case redundant, neverDecides, priority, unused, ended, gone, codeChanged, noIdentityCheck

        var title: String {
            switch self {
            case .redundant: "Redundant"
            case .neverDecides: "Never Decide"
            case .priority: "Priority"
            case .unused: "Unused"
            case .ended: "Ended"
            case .gone: "Gone"
            case .codeChanged: "Code Changed"
            case .noIdentityCheck: "Not Checked"
            }
        }

        /// What the kind is, in a line: what Clean Up found, not how it looked.
        func explanation(unused age: UnusedAge) -> String {
            switch self {
            case .redundant:
                "Another rule already does what each of these does: deleting them changes no decision."
            case .neverDecides:
                "Another rule always comes first for these, with another action: they never decide anything."
            case .priority:
                "These would decide the same at normal priority."
            case .unused:
                "These haven’t decided a connection for \(age.phrase) or more."
            case .gone:
                "The programs these rules are about have been deleted or moved."
            case .ended:
                "Temporary rules that ended lately. Keep one to make it last forever."
            case .codeChanged:
                "These apps are signed differently now, so their rules no longer apply. If you trust the change, accept it."
            case .noIdentityCheck:
                "These rules apply to whatever program is at the path, however it’s signed."
            }
        }

        /// The kind's symbol, on its tile.
        var symbol: String {
            switch self {
            case .redundant: "square.on.square"
            case .neverDecides: "nosign"
            case .priority: "arrow.up.to.line"
            case .unused: "moon.zzz"
            case .ended: "hourglass"
            case .gone: "questionmark.folder"
            case .codeChanged: "signature"
            case .noIdentityCheck: "lock.open"
            }
        }

        /// The kind's tile, while it has something to look at; slate while it has nothing.
        var palette: TilePalette {
            switch self {
            case .redundant: .blue
            case .neverDecides: .violet
            case .priority: .green
            case .unused: .teal
            case .ended: .orange
            case .gone: .coral
            case .codeChanged: .amber
            case .noIdentityCheck: .violet
            }
        }
    }

    private var state: FilterState { app.state }
    private var monitor: MonitorModel { app.monitor }

    /// How long a rule goes without deciding a connection before it's listed as unused.
    enum UnusedAge: Double, CaseIterable, Hashable {
        case oneMonth = 30, threeMonths = 90, sixMonths = 182, oneYear = 365

        var seconds: TimeInterval { rawValue * 86_400 }

        var title: String {
            switch self {
            case .oneMonth: "1 Month"
            case .threeMonths: "3 Months"
            case .sixMonths: "6 Months"
            case .oneYear: "1 Year"
            }
        }

        var phrase: String {
            switch self {
            case .oneMonth: "a month"
            case .threeMonths: "three months"
            case .sixMonths: "six months"
            case .oneYear: "a year"
            }
        }
    }

    /// Every rule, and what's found among them.
    struct Findings {
        var redundant: [(rule: Rule, coveredBy: Rule)] = []
        var neverDecides: [(rule: Rule, beatenBy: Rule)] = []
        var priority: [Rule] = []
        var unused: [Rule] = []
        var gone: [Rule] = []
        var codeChanged: [(rule: Rule, current: ProcessIdentity)] = []
        var noIdentityCheck: [Rule] = []
    }

    private var findings: Findings { Self.findings(state, seen: monitor.allApps.map(\.identity), unusedAge: unusedAge) }

    /// Whether a program's place can be looked at from here: not in a home folder (GuardDog's sandbox can't see into
    /// them), on another disk that may not be connected, or where macOS runs apps from for a while.
    nonisolated static func canLook(_ path: String) -> Bool {
        !["/Users/", "/Volumes/", "/private/var/folders/", "/var/folders/"].contains { path.hasPrefix($0) }
    }

    /// What Clean Up finds among the rules, given the apps seen lately.
    static func findings(_ state: FilterState, seen: [ProcessIdentity], now: Date = Date(), unusedAge: UnusedAge = .threeMonths) -> Findings {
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
        findings.neverDecides = RuleMaintenance.neverDeciding(rules, library: state.library).compactMap { id, above in
            guard let rule = state.rule(id), let other = state.rule(above) else { return nil }
            return (rule, other)
        }.sorted { $0.rule.sentence < $1.rule.sentence }
        findings.priority = RuleMaintenance.unnecessaryPriority(rules, library: state.library, isBlocklisted: { _ in hasLists })
        findings.unused = RuleMaintenance.unused(rules, now: now, olderThan: unusedAge.seconds)
        findings.gone = RuleMaintenance.programsGone(rules, exists: { FileManager.default.fileExists(atPath: $0) }, canLook: canLook)
            .filter { !state.isSubscribed($0) }
        findings.codeChanged = RuleMaintenance.identityMismatches(rules, seen: seen)
        findings.noIdentityCheck = RuleMaintenance.withoutIdentityCheck(rules).filter { !state.isSubscribed($0) }
        return findings
    }

    private func count(_ kind: Kind, _ findings: Findings) -> Int {
        switch kind {
        case .redundant: findings.redundant.count
        case .neverDecides: findings.neverDecides.count
        case .priority: findings.priority.count
        case .unused: findings.unused.count
        case .ended: state.ended.count
        case .gone: findings.gone.count
        case .codeChanged: findings.codeChanged.count
        case .noIdentityCheck: findings.noIdentityCheck.count
        }
    }

    var body: some View {
        let findings = findings
        GeometryReader { proxy in
            // In a narrow panel the rules need the room more: the kinds go in a menu over them.
            let roomy = proxy.size.width >= 700
            HStack(spacing: 0) {
                if roomy {
                    kinds(findings)
                        .frame(width: 196)
                    Rectangle().fill(Theme.divider).frame(width: 1)
                }
                VStack(spacing: 0) {
                    heading(findings, menu: !roomy)
                    content(findings)
                    if count(kind, findings) > 0 {
                        PageFoot { bulkButtons(findings) }
                    }
                }
            }
        }
        .task(id: kind) { await state.refreshEnded() }
    }

    /// Down the left, each kind on its tile: coloured while there's something to look at, slate while there's nothing.
    private func kinds(_ findings: Findings) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Kind.allCases, id: \.self) { kind in
                    kindRow(kind, has: count(kind, findings) > 0)
                }
            }
            .padding(10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }

    private func kindRow(_ kind: Kind, has: Bool) -> some View {
        let isChosen = kind == self.kind
        return Button { self.kind = kind } label: {
            HStack(spacing: 10) {
                IconTile(symbol: kind.symbol, palette: has ? kind.palette : .slate, size: 28)
                Text(kind.title)
                    .font(.gd(13, has ? .semibold : .regular))
                    .foregroundStyle(has ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                if isChosen { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.16)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(has ? "" : "None")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// Over the rules: the kind (a menu of the kinds, in a narrow panel), what it is, and for Unused, how long.
    private func heading(_ findings: Findings, menu: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if menu {
                    Picker("Show", selection: $kind) {
                        ForEach(Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                } else {
                    Text(kind.title)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(kind.explanation(unused: unusedAge))
                    .font(.gd(12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if kind == .unused {
                Picker("Unused for", selection: $unusedAge) {
                    ForEach(UnusedAge.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .help("How long a rule goes without deciding a connection to be listed")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    /// What can be done with the kind's rules: the chosen ones, or all of them with none chosen. The thing to do is
    /// the orange paw button.
    @ViewBuilder private func bulkButtons(_ findings: Findings) -> some View {
        let chosen = Array(monitor.ruleSelection)
        switch kind {
        case .redundant:
            PawButton("Delete All Redundant…", look: .orange, compact: true) {
                app.actions.delete(findings.redundant.map(\.rule.id))
            }
            .help("Delete every rule listed")
        case .neverDecides:
            let listed = findings.neverDecides.map(\.rule.id)
            BarButton(title: "Turn Off", help: "Turn the chosen rules off (or all of them, with none chosen)") {
                app.actions.setEnabled(chosen.isEmpty ? listed : chosen.filter(listed.contains), false)
            }
            PawButton(chosen.isEmpty ? "Delete All…" : "Delete…", look: .orange, compact: true) {
                app.actions.delete(chosen.isEmpty ? listed : chosen.filter(listed.contains))
            }
            .help("Delete the chosen rules (or all of them)")
        case .priority:
            PawButton(chosen.isEmpty ? "Use Normal Priority for All" : "Use Normal Priority", look: .orange, compact: true) {
                normalPriority(chosen.isEmpty ? findings.priority : findings.priority.filter { chosen.contains($0.id) })
            }
            .help("The rules decide the same at normal priority")
        case .gone:
            PawButton(chosen.isEmpty ? "Delete All…" : "Delete…", look: .orange, compact: true) {
                app.actions.delete(chosen.isEmpty ? findings.gone.map(\.id) : chosen.filter { id in findings.gone.contains { $0.id == id } })
            }
            .help("Delete the chosen rules (or all of them)")
        case .unused:
            BarButton(title: "Turn Off", help: "Turn the chosen rules off (or all of them, with none chosen)") {
                app.actions.setEnabled(chosen.isEmpty ? findings.unused.map(\.id) : chosen, false)
            }
            PawButton(chosen.isEmpty ? "Delete All…" : "Delete…", look: .orange, compact: true) {
                app.actions.delete(chosen.isEmpty ? findings.unused.map(\.id) : chosen)
            }
            .help("Delete the chosen rules (or all of them)")
        case .codeChanged:
            PawButton(chosen.isEmpty ? "Accept All Changes" : "Accept Change", look: .orange, compact: true) {
                acceptChanges(chosen.isEmpty ? findings.codeChanged : findings.codeChanged.filter { chosen.contains($0.rule.id) })
            }
            .help("The rules apply to the app as it’s signed now")
        case .noIdentityCheck:
            PawButton(chosen.isEmpty ? "Check All" : "Check Signature", look: .orange, compact: true) {
                checkIdentity(chosen.isEmpty ? findings.noIdentityCheck : findings.noIdentityCheck.filter { chosen.contains($0.id) })
            }
            .help("The rules apply only while the app is signed as it is now")
        case .ended:
            let ended = state.ended.map(\.id)
            BarButton(title: endedChosen.isEmpty ? "Forget All" : "Forget", symbol: "trash", help: "Take the rules off this list") {
                forget(endedChosen.isEmpty ? ended : Array(endedChosen))
            }
            PawButton(endedChosen.isEmpty ? "Keep All" : "Keep", look: .orange, compact: true) {
                keep(endedChosen.isEmpty ? ended : Array(endedChosen))
            }
            .help("Make the rules last forever")
        }
    }

    private func keep(_ ids: [UUID]) {
        endedChosen = []
        app.actions.run("The rules couldn’t be kept.") { try await self.state.restoreEnded(ids) }
    }

    private func forget(_ ids: [UUID]) {
        endedChosen = []
        app.actions.run("The rules couldn’t be forgotten.") { try await self.state.forgetEnded(ids) }
    }

    /// The chosen kind's rules, each with why it's listed, and what to say when there are none. One table serves every
    /// kind: another kind then fills the rows it has, rather than building a table anew.
    private func listed(_ findings: Findings) -> (items: [(Rule, String)], none: String) {
        switch kind {
        case .redundant:
            (findings.redundant.map { ($0.rule, "Covered by: " + $0.coveredBy.sentence) }, "No redundant rules")
        case .neverDecides:
            (findings.neverDecides.map { ($0.rule, "Always beaten by: " + $0.beatenBy.sentence) }, "Every rule can decide")
        case .priority:
            (findings.priority.map { ($0, "Nothing of lower priority decides otherwise") }, "Every high priority counts")
        case .unused:
            (findings.unused.map { ($0, "Last used " + RuleText.lastUsed($0)) }, "No unused rules")
        case .gone:
            (findings.gone.map { ($0, "Not at " + ($0.process.program?.identity.path ?? "")) }, "Every program is there")
        case .codeChanged:
            (findings.codeChanged.map { ($0.rule, "Now signed by " + $0.current.signer.title) }, "No changed code")
        case .noIdentityCheck:
            (findings.noIdentityCheck.map { ($0, $0.process.program?.identity.path ?? "") }, "Every rule checks the signature")
        case .ended:
            ([], "")
        }
    }

    @ViewBuilder private func content(_ findings: Findings) -> some View {
        if kind == .ended {
            EndedRulesTable(app: app, selection: $endedChosen, keep: keep, forget: forget)
        } else {
            let (items, none) = listed(findings)
            if items.isEmpty {
                empty(none)
            } else {
                RuleFindingTable(app: app, items: items)
            }
        }
    }

    private func empty(_ title: String) -> some View {
        EmptyStateView(symbol: "checkmark.circle", title: title)
    }

    /// Accept Change: the rules apply to the apps as they're signed now.
    private func acceptChanges(_ items: [(rule: Rule, current: ProcessIdentity)]) {
        let rules = items.compactMap { item -> Rule? in
            guard case let .program(program) = item.rule.process else { return nil }
            var rule = item.rule
            rule.process = .program(ProgramMatch(identity: item.current, via: program.via, checksIdentity: true,
                                                  viaChecksIdentity: program.viaChecksIdentity))
            return rule
        }
        app.actions.run("The changes couldn’t be accepted.") { try await self.state.update(rules) }
    }

    /// Use Normal Priority: the rules decide the same without it.
    private func normalPriority(_ rules: [Rule]) {
        let changed = rules.map { rule -> Rule in
            var rule = rule
            rule.priority = .normal
            return rule
        }
        app.actions.run("The rules couldn’t be changed.") { try await self.state.update(changed) }
    }

    private func checkIdentity(_ rules: [Rule]) {
        let changed = rules.compactMap { rule -> Rule? in
            guard case let .program(program) = rule.process else { return nil }
            var rule = rule
            rule.process = .program(ProgramMatch(identity: program.identity, via: program.via, checksIdentity: true,
                                                  viaChecksIdentity: program.viaChecksIdentity))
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
        /// Its place in the list, which is what the table knows it by (as in the rules list).
        let id: Int
    }

    var body: some View {
        let rows = items.enumerated().map { Row(rule: $1.0, reason: $1.1, id: $0) }
        let chosen = Binding(get: { Set(rows.filter { app.monitor.ruleSelection.contains($0.rule.id) }.map(\.id)) },
                             set: { app.monitor.ruleSelection = Set(rules(at: $0, in: rows).map(\.id)) })
        Table(rows, selection: chosen) {
            TableColumn("Action") { row in ActionCapsule(action: row.rule.action, needsReview: row.rule.needsReview) }
                .width(min: 56, ideal: 64, max: 80)
            TableColumn("Rule") { row in
                HStack(spacing: 8) {
                    ProcessIcon(match: row.rule.process, size: 18)
                    // Off, in the quieter grey rather than faded, so it still reads at 4.5:1 or better.
                    Text(row.rule.sentence).foregroundStyle(row.rule.isEnabled ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                .padding(.vertical, 3)
            }
            .width(min: 200, ideal: 300)
            TableColumn("Why") { row in
                Text(row.reason).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.tail).help(row.reason)
            }
            .width(min: 120, ideal: 340)
        }
        .contextMenu(forSelectionType: Int.self) { places in
            RuleMenu(app: app, ids: rules(at: places, in: rows).map(\.id))
        } primaryAction: { places in
            if let rule = rules(at: places, in: rows).first { app.actions.edit(rule) }
        }
        .onDeleteCommand { app.actions.delete(app.actions.changeable(Array(app.monitor.ruleSelection)).map(\.id)) }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .accessibilityLabel("Rules to clean up")
    }

    private func rules(at places: Set<Int>, in rows: [Row]) -> [Rule] {
        places.sorted().filter(rows.indices.contains).map { rows[$0].rule }
    }
}

/// Temporary rules that ended lately: kept (made to last forever) or forgotten, from the context menu or the page's foot.
private struct EndedRulesTable: View {
    let app: AppModel
    @Binding var selection: Set<UUID>
    let keep: ([UUID]) -> Void
    let forget: ([UUID]) -> Void

    private var state: FilterState { app.state }

    var body: some View {
        let ended = state.ended.sorted { $0.ended > $1.ended }
        if ended.isEmpty {
            EmptyStateView(symbol: "checkmark.circle", title: "No ended rules")
        } else {
            Table(ended, selection: $selection) {
                TableColumn("Action") { item in ActionCapsule(action: item.rule.action) }
                    .width(min: 56, ideal: 64, max: 80)
                TableColumn("Rule") { item in
                    HStack(spacing: 8) {
                        ProcessIcon(match: item.rule.process, size: 18)
                        Text(item.rule.sentence).lineLimit(1)
                    }
                    .padding(.vertical, 3)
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
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
            .accessibilityLabel("Ended rules")
        }
    }
}

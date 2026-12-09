import AppKit
import GuardDogKit
import SwiftUI

/// The rules: all of them, the ones to review, or the temporary ones, as the sidebar chooses, narrowed by the search.
/// Double-click a rule to edit it; its context menu approves, turns off or deletes it.
struct RulesView: View {
    let app: AppModel
    @State private var sortOrder = [KeyPathComparator(\RuleRow.process)]

    private var state: FilterState { app.state }
    private var monitor: MonitorModel { app.monitor }

    private var scope: RulesScope {
        if case let .rules(scope) = monitor.sidebar { scope } else { .all }
    }

    /// A rule as the table lists it, with what it's ordered by.
    nonisolated struct RuleRow: Identifiable, Sendable {
        let rule: Rule
        let id: UUID
        let isOn: Int
        let action: String
        let process: String
        let connections: String
        let lasts: String
        let lastUsed: Date
        let uses: Int

        @MainActor init(_ rule: Rule) {
            self.rule = rule
            id = rule.id
            isOn = rule.isEnabled ? 1 : 0
            action = rule.action.title
            // The program alone: the process it connects through has its own words beside it.
            process = rule.name ?? rule.process.program?.identity.displayName ?? rule.process.title
            connections = RuleText.connections(rule)
            lasts = RuleText.lifetime(rule.lifetime)
            lastUsed = rule.lastUsed ?? .distantPast
            uses = rule.useCount
        }
    }

    private var rows: [RuleRow] {
        let term = monitor.search.trimmingCharacters(in: .whitespaces).lowercased()
        return state.rules.filter { scope.includes($0) }
            .filter { term.isEmpty || $0.sentence.lowercased().contains(term) || $0.notes.lowercased().contains(term)
                || ($0.process.program?.identity.path.lowercased().contains(term) ?? false) }
            .map { RuleRow($0) }
            .sorted(using: sortOrder)
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            header(count: rows.count)
            if rows.isEmpty {
                empty
            } else {
                table(rows)
            }
        }
        .background(Theme.surface)
        .task(id: monitor.sidebar) { await state.refreshRules() }
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 10) {
            Text(scope.title).font(.gd(13, .semibold)).foregroundStyle(Theme.textPrimary)
            Text("\(count)").font(.gd(12)).foregroundStyle(Theme.textSecondary).monospacedDigit()
            Spacer(minLength: 8)
            if scope == .toReview, count > 0 {
                BarButton(title: "Approve All", symbol: "checkmark.circle", help: "Approve every rule listed: they leave To Review") {
                    app.actions.approve(rows.map(\.id))
                }
            }
            BarButton(title: "New Rule", symbol: "plus", help: "New Rule (⌘N)", isProminent: true) { app.actions.newRule() }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    @ViewBuilder private var empty: some View {
        switch scope {
        case .all:
            EmptyStateView(symbol: "list.bullet.rectangle", title: monitor.search.isEmpty ? "No rules yet" : "No rules match",
                           message: "Rules decide which connections are allowed. They’re made when you answer an alert, or here.",
                           buttonTitle: "New Rule") { app.actions.newRule() }
        case .toReview:
            EmptyStateView(symbol: "checkmark.circle", title: "Nothing to review",
                           message: "Rules GuardDog makes without asking you (in a silent mode, or when no one could answer) wait here for you to look over.")
        case .temporary:
            EmptyStateView(symbol: "timer", title: "No temporary rules",
                           message: "Rules that last for a while, or until an app quits, you log out or the Mac restarts, are listed here.")
        }
    }

    private func table(_ rows: [RuleRow]) -> some View {
        Table(rows, selection: Binding(get: { monitor.ruleSelection }, set: { monitor.ruleSelection = $0 }), sortOrder: $sortOrder) {
            TableColumn("On", value: \.isOn) { row in
                Toggle("Rule is on", isOn: Binding(get: { row.rule.isEnabled }, set: { app.actions.setEnabled([row.id], $0) }))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
            }
            .width(30)
            TableColumn("Action", value: \.action) { row in
                ActionCapsule(action: row.rule.action, needsReview: row.rule.needsReview)
            }
            .width(min: 56, ideal: 64, max: 80)
            TableColumn("Process", value: \.process) { row in
                HStack(spacing: 6) {
                    ProcessIcon(match: row.rule.process)
                    Text(row.process).lineLimit(1)
                    if let via = row.rule.process.program?.via {
                        Text("via \(via.displayName)").font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                .opacity(row.rule.isEnabled ? 1 : 0.5)
            }
            .width(min: 140, ideal: 200)
            TableColumn("Connections", value: \.connections) { row in
                HStack(spacing: 5) {
                    Image(systemName: RuleText.direction(row.rule.direction)).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                        .help(row.rule.direction.title)
                    Text(row.connections).lineLimit(1).truncationMode(.middle)
                }
                .opacity(row.rule.isEnabled ? 1 : 0.5)
            }
            .width(min: 140, ideal: 240)
            TableColumn("Lasts", value: \.lasts) { row in
                Text(row.lasts).foregroundStyle(row.rule.lifetime.isTemporary ? Theme.accentText : Theme.textSecondary).lineLimit(1)
            }
            .width(min: 70, ideal: 110)
            TableColumn("Last Used", value: \.lastUsed) { row in
                Text(RuleText.lastUsed(row.rule)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Uses", value: \.uses) { row in
                Text("\(row.uses)").monospacedDigit().foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 40, ideal: 50)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            menu(Array(ids))
        } primaryAction: { ids in
            if let id = ids.first, let rule = state.rule(id) { app.actions.edit(rule) }
        }
        .onDeleteCommand { app.actions.delete(Array(monitor.ruleSelection)) }
        .accessibilityLabel("Rules")
    }

    @ViewBuilder private func menu(_ ids: [UUID]) -> some View {
        let rules = state.rules.filter { ids.contains($0.id) }
        if rules.count == 1, let rule = rules.first {
            Button("Edit Rule…") { app.actions.edit(rule) }
        }
        if rules.contains(where: \.needsReview) {
            Button("Approve") { app.actions.approve(ids) }
        }
        if rules.contains(where: { !$0.isEnabled }) {
            Button("Turn On") { app.actions.setEnabled(ids, true) }
        }
        if rules.contains(where: \.isEnabled) {
            Button("Turn Off") { app.actions.setEnabled(ids, false) }
        }
        if !rules.isEmpty {
            Divider()
            Button("Delete…") { app.actions.delete(ids) }
        }
    }
}

/// The icon for what a rule is about: the app's own, or a symbol for a kind of process.
struct ProcessIcon: View {
    let match: ProcessMatch
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let program = match.program {
                Image(nsImage: AppIcons.icon(for: program.identity)).resizable()
            } else {
                Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(Theme.accent).padding(1)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch match {
        case .any: "square.stack.3d.up"
        case .anySigned: "checkmark.seal"
        case .macOS, .macOSServices: "gearshape.2"
        case .program: "app"
        }
    }
}

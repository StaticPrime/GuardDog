import AppKit
import GuardDogKit
import SwiftUI

/// What the rules part of the window shows, as the sidebar chooses: a list of rules, or the groups, blocklists,
/// profiles, networks or rules to clean up.
struct RulesArea: View {
    let app: AppModel

    var body: some View {
        switch app.monitor.sidebar {
        case .groups: GroupsView(app: app)
        case .blocklists: BlocklistsView(app: app)
        case let .blocklist(id): BlocklistEntriesView(app: app, source: id)
        case .profiles: ProfilesView(app: app)
        case .networks: NetworksView(app: app)
        case .dns: DNSPage(app: app)
        case .cleanUp: CleanUpView(app: app)
        default: RulesView(app: app)
        }
    }
}

/// A bar across the top of a page with its buttons at the end. The page's title is in the window's header, so the bar
/// doesn't repeat it, nor count what's below; a page without buttons has no bar, nor does one whose buttons all wait on
/// something (a choice, a subscription). `title`, `count` and `symbol` stay for the pages that pass them, and for
/// VoiceOver.
struct PageHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    var symbol: String?
    @ViewBuilder var trailing: Trailing
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        if Trailing.self != EmptyView.self {
            PageBarRow(spacing: 10) { trailing }
                .padding(.horizontal, 14)
                .overlay(alignment: .bottom) {
                    if !isOnBackdrop { Rectangle().fill(Theme.divider).frame(height: 1) }
                }
                // With no buttons the bar has no height, and its line goes with it.
                .clipped()
                .accessibilityElement(children: .contain)
                .accessibilityLabel(title)
        }
    }
}

/// A page bar's buttons in a row at its end, 38 points tall; no height at all while none of them shows. A button that
/// doesn't fit is given less room, as an `HStack` would.
private struct PageBarRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        guard ideal.contains(where: { $0 > 0 }) else { return .zero }
        return CGSize(width: proposal.width ?? ideal.reduce(0, +) + gaps(subviews), height: 38)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        let wanted = ideal.reduce(0, +)
        let room = max(bounds.width - gaps(subviews), 0)
        let scale = wanted > room && wanted > 0 ? room / wanted : 1
        var x = bounds.maxX
        for index in subviews.indices.reversed() {
            let offer = ProposedViewSize(width: ideal[index] * scale, height: bounds.height)
            x -= subviews[index].sizeThatFits(offer).width
            subviews[index].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: offer)
            x -= spacing
        }
    }

    private func gaps(_ subviews: Subviews) -> CGFloat { spacing * CGFloat(max(subviews.count - 1, 0)) }
}

/// The rules: all of them, the ones to review, the temporary ones, a group's or a profile's, as the sidebar chooses,
/// narrowed by the search, or to one app's. Double-click a rule to edit it; its context menu approves, changes, files,
/// turns off or deletes it; rules can be dragged to a group or a profile in the sidebar (⌥ copies them). They fill the
/// page's solid panel: a group's or a profile's summary at the top, the filters as pills under it, then the list.
struct RulesView: View {
    let app: AppModel
    @State private var sortOrder = [KeyPathComparator(\RuleRow.process)]
    /// Recent Changes has an order of its own, the newest first: changing the one order as the list appeared worked the
    /// rows out, and filled the table, twice.
    @State private var recentOrder = RulesView.newestFirst
    private static let newestFirst = [KeyPathComparator(\RuleRow.modified, order: .reverse)]
    /// The columns shown and their order, kept between launches.
    @AppStorage("GDRulesColumns") private var columnData = Data()

    private var state: FilterState { app.state }
    private var monitor: MonitorModel { app.monitor }
    private var actions: RuleActions { app.actions }

    /// Which rules, as the sidebar chooses.
    private enum Scope: Equatable {
        case list(RulesScope)
        case group(RuleGroup)
        case profile(Profile)
    }

    private var scope: Scope {
        switch monitor.sidebar {
        case let .rules(scope): .list(scope)
        case let .group(id): state.library.group(id).map(Scope.group) ?? .list(.all)
        case let .profile(id): state.library.profile(id).map(Scope.profile) ?? .list(.all)
        default: .list(.all)
        }
    }

    /// A rule as the table lists it, with what it's ordered by.
    nonisolated struct RuleRow: Identifiable, Sendable {
        let rule: Rule
        /// Its place in the list, which is what the table knows it by: another list then fills the rows the table has,
        /// where rows known by their rules would be taken out and others built, which takes several times as long.
        var id = 0
        let isOn: Int
        let action: String
        let process: String
        let connections: String
        let place: String
        let owner: String
        let lasts: String
        let lastUsed: Date
        let uses: Int
        let modified: Date
        /// Where the rule comes in the order the rules are consulted: 1 first.
        let precedence: Int
        let isSubscribed: Bool
        /// Why the rule doesn't apply now, by itself; empty when it does.
        let inactive: [String]

        @MainActor init(_ rule: Rule, library: RuleLibrary, settings: FilterSettings, precedence: Int, now: Date) {
            self.rule = rule
            isOn = rule.isEnabled ? 1 : 0
            action = rule.action.title
            // The program alone: the process it connects through has its own words beside it.
            process = rule.name ?? rule.process.program?.identity.displayName ?? rule.process.title
            connections = RuleText.connections(rule)
            place = [library.group(rule.groupID)?.name, library.profile(rule.profileID)?.name].compactMap { $0 }.joined(separator: " · ")
            owner = rule.owner == .user(getuid()) ? "Me" : rule.owner.title
            lasts = RuleText.lifetime(rule.lifetime)
            lastUsed = rule.lastUsed ?? .distantPast
            uses = rule.useCount
            modified = rule.modified
            self.precedence = precedence
            isSubscribed = library.group(rule.groupID)?.isRemote == true
            inactive = RuleMaintenance.whyInactive(rule, library: library, settings: settings, now: now)
        }
    }

    private func includes(_ rule: Rule) -> Bool {
        switch scope {
        case let .list(list): list.includes(rule)
        case let .group(group): rule.groupID == group.id
        case let .profile(profile): rule.profileID == profile.id
        }
    }

    private var order: Binding<[KeyPathComparator<RuleRow>]> {
        monitor.sidebar == .rules(.recentChanges) ? $recentOrder : $sortOrder
    }

    /// The rules listed, as filtered, searched and sorted, and how many the sidebar's choice has in all.
    private var rows: (shown: [RuleRow], total: Int) {
        let term = monitor.search.trimmingCharacters(in: .whitespaces).lowercased()
        let focus = monitor.ruleFocus
        let library = state.library
        // Whether the network filter is on is said at the sidebar’s foot: here a rule is in effect if it would be with it on.
        var settings = state.settings
        settings.filterSwitch = .on
        let filter = app.ruleList.filter
        let now = Date()
        let listed = state.rules.filter(includes).filter { rule in focus.map { RuleText.isAbout(rule, $0) } ?? true }
        let precedence = Dictionary(RuleMaintenance.precedence(state.rules).enumerated().map { ($1.id, $0 + 1) }) { first, _ in first }
        var shown = listed.filter { filter.matches($0, term: term) && filter.includes($0, library: library, settings: settings, now: now) }
            .map { RuleRow($0, library: library, settings: settings, precedence: precedence[$0.id] ?? 0, now: now) }
            .sorted(using: self.order.wrappedValue)
        for index in shown.indices { shown[index].id = index }
        return (shown, listed.count)
    }

    var body: some View {
        let (rows, total) = rows
        VStack(spacing: 0) {
            switch scope {
            case let .group(group): GroupBanner(app: app, group: group)
            case let .profile(profile): ProfileBanner(app: app, profile: profile)
            case .list: EmptyView()
            }
            bar(rows, total: total)
            if rows.isEmpty, total > 0 {
                EmptyStateView(symbol: "line.3.horizontal.decrease.circle", title: "No rules match",
                               message: app.ruleList.filter.isNarrowed ? "None of the rules here passes the filters and the search."
                                   : "None of the rules here matches the search.",
                               buttonTitle: app.ruleList.filter.isNarrowed ? "Clear Filters" : nil) { app.ruleList.filter.clear() }
            } else if rows.isEmpty {
                empty
            } else {
                table(rows)
            }
        }
        .task(id: monitor.sidebar) { await state.refreshRules() }
        // Recent Changes lists the newest change first each time it's opened.
        .onChange(of: monitor.sidebar) { old, _ in
            if old == .rules(.recentChanges) { recentOrder = Self.newestFirst }
        }
    }

    /// Over the list, while there are rules to narrow or it's narrowed to one app: the filters, and on To Review,
    /// Approve All. New Rule is in the window's header.
    @ViewBuilder private func bar(_ rows: [RuleRow], total: Int) -> some View {
        let focus = monitor.ruleFocus
        if total > 0 || focus != nil {
            RuleFilterBar(options: app.ruleList, showsFilters: total > 0, focus: focus, unfocus: { monitor.ruleFocus = nil }) {
                if scope == .list(.toReview), !rows.isEmpty {
                    PawButton("Approve All", look: .orange, compact: true) { actions.approve(rows.map(\.rule.id)) }
                        .help("Approve every rule listed: they leave To Review")
                }
            }
        }
    }

    /// What an empty list says. New Rule is in the window's header, so it isn't offered again here.
    @ViewBuilder private var empty: some View {
        switch scope {
        case .list(.all):
            EmptyStateView(symbol: "list.bullet.rectangle", title: monitor.search.isEmpty && monitor.ruleFocus == nil ? "No rules yet" : "No rules match",
                           message: "Rules decide which connections are allowed. They’re made when you answer an alert, or here.")
        case .list(.toReview):
            EmptyStateView(symbol: "checkmark.circle", title: "Nothing to review",
                           message: "Rules GuardDog makes without asking you wait here for you to look over.")
        case .list(.temporary):
            EmptyStateView(symbol: "timer", title: "No temporary rules",
                           message: "Rules that last for a while, or until an app quits, you log out or the Mac restarts, are listed here.")
        case .list(.recentChanges):
            EmptyStateView(symbol: RulesScope.recentChanges.symbol, title: "No recent changes",
                           message: "Rules added or changed in the last seven days are listed here, the newest change first.")
        case .list(.denied):
            EmptyStateView(symbol: RulesScope.denied.symbol, title: "No deny rules",
                           message: "Rules that deny connections are listed here. Blocklists deny too: their entries are under Blocklists.")
        case let .group(group):
            if group.isRemote {
                EmptyStateView(symbol: SidebarSymbols.group(group), title: "No rules yet",
                               message: "The group’s rules appear once it’s downloaded.")
            } else {
                EmptyStateView(symbol: SidebarSymbols.group(group), title: "No rules in this group",
                               message: "Drag rules here from the other lists (⌥ copies them), or make a new one.")
            }
        case .profile:
            EmptyStateView(symbol: SidebarSymbols.profile, title: "No rules in this profile",
                           message: "Rules in a profile apply only while it’s on. Drag rules here from the other lists (⌥ copies them), or make a new one.")
        }
    }

    /// The columns shown and their order: the precedence column starts shown, who runs the program starts hidden.
    private var columns: Binding<TableColumnCustomization<RuleRow>> {
        Binding(get: { (try? JSONDecoder().decode(TableColumnCustomization<RuleRow>.self, from: columnData)) ?? TableColumnCustomization() },
                set: { columnData = (try? JSONEncoder().encode($0)) ?? Data() })
    }

    private func table(_ rows: [RuleRow]) -> some View {
        // The table chooses rows by their place in the list; the Monitor, rules by their ids.
        let chosen = Binding(get: { Set(rows.filter { monitor.ruleSelection.contains($0.rule.id) }.map(\.id)) },
                             set: { monitor.ruleSelection = Set(rules(at: $0, in: rows).map(\.id)) })
        return ScrollViewReader { scroller in
            Table(of: RuleRow.self, selection: chosen, sortOrder: order, columnCustomization: columns) {
                leadingColumns
                trailingColumns
            } rows: {
                ForEach(rows) { row in
                    TableRow(row)
                        .draggable(RuleDrag.text(monitor.ruleSelection.contains(row.rule.id) ? Array(monitor.ruleSelection) : [row.rule.id]))
                }
            }
            .contextMenu(forSelectionType: Int.self) { places in
                RuleMenu(app: app, ids: rules(at: places, in: rows).map(\.id))
            } primaryAction: { places in
                if let rule = rules(at: places, in: rows).first { actions.edit(rule) }
            }
            // Another list starts at its top, not where the last one had been scrolled to.
            .onChange(of: monitor.sidebar) { scroller.scrollTo(0, anchor: .top) }
        }
        .onDeleteCommand { actions.delete(actions.changeable(Array(monitor.ruleSelection)).map(\.id)) }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .accessibilityLabel("Rules")
    }

    private func rules(at places: Set<Int>, in rows: [RuleRow]) -> [Rule] {
        places.sorted().filter(rows.indices.contains).map { rows[$0].rule }
    }

    /// What the rule is: whether it's on, its action, its process and connections, and where it's filed.
    @TableColumnBuilder<RuleRow, KeyPathComparator<RuleRow>>
    private var leadingColumns: some TableColumnContent<RuleRow, KeyPathComparator<RuleRow>> {
        TableColumn("On", value: \.isOn) { row in
            Toggle("Rule is on", isOn: Binding(get: { row.rule.isEnabled }, set: { actions.setEnabled([row.rule.id], $0) }))
                .labelsHidden()
                .toggleStyle(TickBoxStyle())
        }
        .width(30)
        .customizationID("on")
        .disabledCustomizationBehavior(.visibility)
        TableColumn("Action", value: \.action) { row in
            ActionCapsule(action: row.rule.action, needsReview: row.rule.needsReview, isCompact: true)
        }
        .width(min: 56, ideal: 70, max: 90)
        .customizationID("action")
        TableColumn("Process", value: \.process) { row in
            HStack(spacing: 6) {
                ProcessIcon(match: row.rule.process)
                Text(row.process).lineLimit(1)
                if let via = row.rule.process.program?.via {
                    Text("via \(via.displayName)").font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                if row.rule.priority == .high {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 10)).foregroundStyle(Theme.accent).help("High priority")
                        .accessibilityLabel("High priority")
                }
                if !row.inactive.isEmpty {
                    Image(systemName: "pause.circle").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                        .help("Not in effect: " + row.inactive.joined(separator: " "))
                        .accessibilityLabel("Not in effect")
                }
            }
            .opacity(row.inactive.isEmpty ? 1 : 0.5)
        }
        .width(min: 140, ideal: 200)
        .customizationID("process")
        .disabledCustomizationBehavior(.visibility)
        TableColumn("Connections", value: \.connections) { row in
            HStack(spacing: 5) {
                Image(systemName: RuleText.direction(row.rule.direction)).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    .help(row.rule.direction.title)
                    .accessibilityLabel(row.rule.direction.title)
                Text(row.connections).lineLimit(1).truncationMode(.middle)
            }
            .opacity(row.inactive.isEmpty ? 1 : 0.5)
        }
        .width(min: 140, ideal: 240)
        .customizationID("connections")
        TableColumn("Group · Profile", value: \.place) { row in
            HStack(spacing: 4) {
                if row.isSubscribed {
                    Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Theme.textTertiary)
                        .accessibilityLabel("Subscribed, can’t be changed")
                }
                Text(row.place).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
        }
        .width(min: 60, ideal: 110)
        .customizationID("place")
    }

    /// Its record: who runs the program, how long it lasts, its use, when it changed and where it comes in precedence.
    @TableColumnBuilder<RuleRow, KeyPathComparator<RuleRow>>
    private var trailingColumns: some TableColumnContent<RuleRow, KeyPathComparator<RuleRow>> {
        TableColumn("Run By", value: \.owner) { row in
            Text(row.owner).foregroundStyle(Theme.textSecondary).lineLimit(1)
        }
        .width(min: 50, ideal: 80)
        .customizationID("owner")
        .defaultVisibility(.hidden)
        TableColumn("Lasts", value: \.lasts) { row in
            Text(row.lasts).foregroundStyle(row.rule.lifetime.isTemporary ? Theme.accentText : Theme.textSecondary).lineLimit(1)
        }
        .width(min: 70, ideal: 100)
        .customizationID("lasts")
        TableColumn("Last Used", value: \.lastUsed) { row in
            Text(RuleText.lastUsed(row.rule)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        }
        .width(min: 70, ideal: 90)
        .customizationID("lastUsed")
        TableColumn("Uses", value: \.uses) { row in
            Text("\(row.uses)").monospacedDigit().foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .width(min: 40, ideal: 50)
        .customizationID("uses")
        TableColumn("Changed", value: \.modified) { row in
            Text(row.modified.formatted(.relative(presentation: .named))).foregroundStyle(Theme.textSecondary).lineLimit(1)
                .help("Made or last changed \(row.modified.formatted(date: .abbreviated, time: .shortened))")
        }
        .width(min: 70, ideal: 100)
        .customizationID("changed")
        TableColumn("Precedence", value: \.precedence) { row in
            Text("\(row.precedence)").monospacedDigit().foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .trailing)
                .help("Where the rule comes in the order GuardDog consults the rules, 1 first: sort by this column to see that order")
        }
        .width(min: 44, ideal: 74)
        .customizationID("precedence")
    }
}

/// The context menu of chosen rules, wherever they're listed.
struct RuleMenu: View {
    let app: AppModel
    let ids: [UUID]

    private var actions: RuleActions { app.actions }

    var body: some View {
        let rules = app.state.rules.filter { ids.contains($0.id) }
        let changeable = actions.changeable(ids)
        let library = app.state.library
        if rules.count == 1, let rule = rules.first {
            Button(app.state.isSubscribed(rule) ? "About This Rule…" : "Edit Rule…") { actions.edit(rule) }
            if let program = rule.process.program, app.monitor.ruleFocus?.key != program.identity.key {
                Button("Focus on \(program.identity.displayName)") { actions.focus(on: program.identity) }
            }
        } else if changeable.count > 1 {
            Button("Edit \(changeable.count) Rules…") { actions.editSeveral(ids) }
        }
        HealthyPawsScanButton(programs: rules.compactMap(\.process.program).flatMap { [$0.identity, $0.via].compactMap { $0 } })
        if rules.contains(where: \.needsReview) {
            Button("Approve") { actions.approve(ids) }
        }
        if !changeable.isEmpty {
            Divider()
            if changeable.contains(where: { $0.action != .allow || $0.needsReview }) { Button("Allow") { actions.setAction(ids, .allow) } }
            if changeable.contains(where: { $0.action != .deny || $0.needsReview }) { Button("Deny") { actions.setAction(ids, .deny) } }
            if changeable.contains(where: { $0.priority == .normal }) { Button("Raise Priority") { actions.setPriority(ids, .high) } }
            if changeable.contains(where: { $0.priority == .high }) { Button("Lower Priority") { actions.setPriority(ids, .normal) } }
        }
        // Copy To does from the keyboard what dragging with ⌥ to the sidebar does.
        let canMove = actions.canFile(ids, copy: false)
        let canCopy = actions.canFile(ids, copy: true)
        if canMove { groupMenu("Move to Group", copy: false) }
        if canCopy { groupMenu("Copy to Group", copy: true) }
        if !library.profiles.isEmpty {
            if canMove { profileMenu("Move to Profile", copy: false) }
            if canCopy { profileMenu("Copy to Profile", copy: true) }
        }
        Divider()
        if rules.contains(where: { !$0.isEnabled }) {
            Button("Turn On") { actions.setEnabled(ids, true) }
        }
        if rules.contains(where: \.isEnabled) {
            Button("Turn Off") { actions.setEnabled(ids, false) }
        }
        Button("Export…") { actions.exportRules(ids) }
        if !changeable.isEmpty {
            Divider()
            Button("Delete…") { actions.delete(changeable.map(\.id)) }
        }
    }

    private func groupMenu(_ title: String, copy: Bool) -> some View {
        Menu(title) {
            Button("No Group") { actions.file(ids, in: .group(nil), copy: copy) }
            ForEach(app.state.library.groups.filter { $0.kind == .local }) { group in
                Button(group.name) { actions.file(ids, in: .group(group.id), copy: copy) }
            }
        }
    }

    private func profileMenu(_ title: String, copy: Bool) -> some View {
        Menu(title) {
            Button("Every Profile") { actions.file(ids, in: .profile(nil), copy: copy) }
            ForEach(app.state.library.profiles) { profile in
                Button(profile.name) { actions.file(ids, in: .profile(profile.id), copy: copy) }
            }
        }
    }
}

/// Over a group's rules: what the group is, whether it's on, and for a subscribed group, how its updates go.
private struct GroupBanner: View {
    let app: AppModel
    let group: RuleGroup

    /// Orange for the person's own groups, blue for subscribed ones, slate for those that come with GuardDog.
    private var palette: TilePalette {
        switch group.kind {
        case .local: .orange
        case .remote: .blue
        case .factory: .slate
        }
    }

    var body: some View {
        RulesSummary(symbol: SidebarSymbols.group(group), palette: palette, title: GroupText.kind(group)) {
            if let line = GroupText.status(group) {
                Text(line.text).foregroundStyle(line.isProblem ? Theme.danger : Theme.textSecondary).lineLimit(2)
                    .textSelection(.enabled)
            } else if !group.notes.isEmpty {
                Text(group.notes).lineLimit(2)
            }
        } controls: {
            Toggle("Group is on", isOn: Binding(get: { group.isEnabled }, set: { app.actions.setEnabled(group, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.tickFill)
                .help(group.isEnabled ? "Turn the group’s rules off" : "Turn the group’s rules on")
                .padding(.trailing, 4)
            if group.isRemote {
                PanelButton(title: "Update Now", symbol: "arrow.clockwise", help: "Download the group again now") { app.actions.updateNow([group.id]) }
            }
            PanelButton(title: "Edit…", symbol: "pencil", help: "Change the group") { app.actions.edit(group) }
            if group.kind != .factory {
                PanelButton(title: "Delete…", help: "Delete the group and its rules") { app.actions.delete(group) }
            }
        }
    }
}

/// Over a profile's rules: whether it's on, and the mode it sets.
private struct ProfileBanner: View {
    let app: AppModel
    let profile: Profile

    private var isOn: Bool { app.state.settings.activeProfileID == profile.id }

    var body: some View {
        RulesSummary(symbol: SidebarSymbols.profile, palette: .violet,
                     title: profile.mode.map { "Sets the mode to \($0.title)" } ?? "Keeps the mode as it is") {
            if !profile.notes.isEmpty {
                Text(profile.notes).lineLimit(2)
            }
        } controls: {
            StatusCapsule(title: isOn ? "On" : "Off", color: isOn ? Theme.allowed : Theme.textTertiary)
                .padding(.trailing, 4)
            PanelButton(title: isOn ? "Turn Off" : "Turn On", symbol: isOn ? "stop.circle" : "play.circle",
                        help: isOn ? "Go back to no profile" : "Make this the profile that’s on") {
                app.actions.activate(isOn ? nil : profile.id)
            }
            PanelButton(title: "Edit…", symbol: "pencil", help: "Change the profile") { app.actions.edit(profile) }
            PanelButton(title: "Delete…", help: "Delete the profile and its rules") { app.actions.delete(profile) }
        }
    }
}

/// The top of a group's or a profile's page, on its panel: its icon tile, a line saying what it is over a quieter
/// line or two, and its switch and buttons at the end.
private struct RulesSummary<Detail: View, Controls: View>: View {
    let symbol: String
    let palette: TilePalette
    let title: String
    @ViewBuilder var detail: Detail
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, palette: palette, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                detail
                    .font(.gd(12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) { controls }
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1).padding(.horizontal, 16) }
    }
}

/// Words about groups.
enum GroupText {
    static func kind(_ group: RuleGroup) -> String {
        switch group.kind {
        case .local: "Your group"
        case .factory: "Comes with GuardDog"
        case .remote: "Subscribed: " + (group.subscription.map { $0.url.host() ?? $0.url.absoluteString } ?? "")
        }
    }

    /// How a subscription's updates go: when it was last updated, or what went wrong.
    static func status(_ group: RuleGroup) -> (text: String, isProblem: Bool)? {
        group.subscription.map(SubscriptionText.status)
    }
}

/// Words about subscriptions.
enum SubscriptionText {
    static func status(_ subscription: Subscription) -> (text: String, isProblem: Bool) {
        if let error = subscription.lastError { return ("Couldn’t update: \(error)", true) }
        guard let updated = subscription.lastUpdated else { return ("Waiting to be downloaded", false) }
        return ("Updated \(updated.formatted(.relative(presentation: .named))) · \(subscription.interval.title.lowercased())", false)
    }

    /// When a subscription was last updated, briefly.
    static func updated(_ subscription: Subscription) -> String {
        if subscription.lastError != nil { return "Failed" }
        return subscription.lastUpdated.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet"
    }

    /// A blocklist's state: its subscription's, or, for one kept on this Mac, when its file was read.
    static func status(_ list: Blocklist) -> (text: String, isProblem: Bool) {
        guard let subscription = list.subscription else {
            let read = list.imported.map { " · read \($0.formatted(.relative(presentation: .named)))" } ?? ""
            return ("Kept on this Mac, from a file\(read)", false)
        }
        return status(subscription)
    }

    /// When a blocklist was last updated, briefly.
    static func updated(_ list: Blocklist) -> String {
        list.subscription.map(updated) ?? "From a file"
    }
}

/// The sidebar's and the pages' symbols.
enum SidebarSymbols {
    static let cleanUp = "sparkles"
    static let groups = "folder"
    static let blocklists = "hand.raised"
    static let blocklist = "hand.raised.square"
    static let profiles = "person.2.crop.square.stack"
    static let profile = "person.crop.square"
    static let networks = "wifi.router"
    static let dns = "network.badge.shield.half.filled"

    static func group(_ group: RuleGroup) -> String {
        switch group.kind {
        case .local: "folder"
        case .factory: "gearshape.2"
        case .remote: "globe"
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
        case .simulator: "iphone"
        case .program: "app"
        }
    }
}

// MARK: Pills on a page's panel

/// What buttons and menus on a page's solid panel are drawn as: soft pills, as the frosted ones are on the backdrop,
/// that follow the panel's light or dark. Their words are the panel's own: `Theme.textPrimary` reads at 9.9:1 or better
/// on a pill (8.3:1 pressed) and `Theme.textSecondary` at 5:1 or better, in light and dark. A lit pill, for a filter
/// that leaves rules out or a list narrowed to one app, is `Theme.selection` with `Theme.onSelection` words: 9.8:1 in
/// light, 10.8:1 in dark.
enum PanelPill {
    static let fill = Theme.hover
    static let pressed = Theme.pressed
    static let edge = Theme.dynamic(light: 0x1D1F21, dark: 0xFFFFFF, lightAlpha: 0.14, darkAlpha: 0.14)
    static let litEdge = Theme.dynamic(light: 0xE97502, dark: 0xFF9F43, lightAlpha: 0.45, darkAlpha: 0.45)
}

extension View {
    /// A pill's ground on a page's panel, lit or not: a rounded rectangle, or a capsule to sit beside a paw button.
    func panelPill(lit: Bool = false, pressed: Bool = false, capsule: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: capsule ? 100 : 8, style: .continuous)
        return background {
            shape.fill(lit ? Theme.selection : pressed ? PanelPill.pressed : PanelPill.fill)
            shape.strokeBorder(lit ? PanelPill.litEdge : PanelPill.edge)
        }
        .contentShape(shape)
    }
}

/// A button on a page's solid panel, such as Edit… or Clear Filters: a soft pill with an icon, a title or both.
struct PanelButton: View {
    var title: String?
    var symbol: String?
    var help: String
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold)) }
                // One line always: in a narrow bar a title is cut short rather than broken across lines.
                if let title { Text(title).font(.gd(12, .medium)).lineLimit(1) }
            }
        }
        .buttonStyle(PanelPillStyle(iconOnly: title == nil))
        .disabled(isDisabled)
        .help(help)
        .accessibilityLabel(title ?? help)
    }
}

/// A soft pill on a page's panel or in a sheet, for a button that isn't the one thing to do. `large` is as tall as a
/// compact paw button, to sit beside one.
struct PanelPillStyle: ButtonStyle {
    var iconOnly = false
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        PanelPillLabel(configuration: configuration, iconOnly: iconOnly, large: large)
    }
}

private struct PanelPillLabel: View {
    let configuration: ButtonStyleConfiguration
    let iconOnly: Bool
    let large: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(large ? .system(size: 13.5, weight: .semibold, design: .rounded) : nil)
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, large ? 16 : iconOnly ? 6 : 10)
            .frame(minWidth: 26, minHeight: large ? 34 : 26)
            .panelPill(pressed: configuration.isPressed, capsule: large)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

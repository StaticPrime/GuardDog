import GuardDogKit
import SwiftUI

/// How the rules list is narrowed beyond the sidebar's choice: where the search looks, and which rules show by
/// direction, action, state, kind of process and kind of server. Kept while GuardDog runs.
@Observable
@MainActor
final class RuleListOptions {
    var filter = RuleListFilter()
}

/// Where the rules list's search looks, and which rules it shows.
struct RuleListFilter: Equatable {
    /// Where the search looks.
    enum Field: String, CaseIterable {
        case everything, process, server, folders, bundleID, notes

        var title: String {
            switch self {
            case .everything: "Everything"
            case .process: "Process"
            case .server: "Server"
            case .folders: "Enclosing Folders"
            case .bundleID: "Bundle Identifier"
            case .notes: "Notes"
            }
        }
    }

    /// A rule for both directions is listed under each.
    enum Direction: String, CaseIterable {
        case outgoing, incoming

        var title: String { self == .outgoing ? "Outgoing" : "Incoming" }

        func includes(_ direction: DirectionMatch) -> Bool {
            direction == .both || (self == .outgoing ? direction == .outgoing : direction == .incoming)
        }
    }

    enum State: String, CaseIterable {
        case toReview, factory, inEffect, notInEffect, off

        var title: String {
            switch self {
            case .toReview: "To Review"
            case .factory: "Comes with GuardDog"
            case .inEffect: "In Effect"
            case .notInEffect: "Not in Effect"
            case .off: "Turned Off"
            }
        }
    }

    /// What a rule is about: apps, programs outside apps, macOS's own processes, the Simulator's, or any process.
    enum ProcessKind: String, CaseIterable {
        case apps, otherPrograms, macOS, simulator, anyProcess

        var title: String {
            switch self {
            case .apps: "Apps"
            case .otherPrograms: "Other Programs"
            case .macOS: "macOS Processes"
            case .simulator: "Simulator Processes"
            case .anyProcess: "Any Process"
            }
        }

        init(_ match: ProcessMatch) {
            switch match {
            case .any, .anySigned: self = .anyProcess
            case .macOS, .macOSServices: self = .macOS
            case .simulator: self = .simulator
            case let .program(program):
                let identity = program.identity
                if identity.isSimulator {
                    self = .simulator
                } else if identity.appPath != nil {
                    self = .apps
                } else {
                    self = identity.isMacOSComponent ? .macOS : .otherPrograms
                }
            }
        }
    }

    enum ServerKind: String, CaseIterable {
        case any, hosts, domains, addresses, localNetwork

        var title: String {
            switch self {
            case .any: "Any Server"
            case .hosts: "Hosts"
            case .domains: "Domains"
            case .addresses: "Addresses"
            case .localNetwork: "Local Network"
            }
        }

        init(_ remote: RemoteMatch) {
            switch remote {
            case .any: self = .any
            case .hosts: self = .hosts
            case .domains: self = .domains
            case .addresses: self = .addresses
            case .localNetwork, .multicast, .broadcast, .bonjour: self = .localNetwork
            }
        }
    }

    var field = Field.everything
    var direction: Direction?
    var action: RuleAction?
    var state: State?
    var process: ProcessKind?
    var server: ServerKind?

    /// Whether any filter leaves rules out (the search aside).
    var isNarrowed: Bool { direction != nil || action != nil || state != nil || process != nil || server != nil }

    mutating func clear() {
        let field = field
        self = RuleListFilter()
        self.field = field
    }

    /// Whether the filters keep the rule.
    func includes(_ rule: Rule, library: RuleLibrary, settings: FilterSettings, now: Date) -> Bool {
        if let direction, !direction.includes(rule.direction) { return false }
        if let action, rule.action != action { return false }
        if let process, ProcessKind(rule.process) != process { return false }
        if let server, ServerKind(rule.remote) != server { return false }
        guard let state else { return true }
        switch state {
        case .toReview: return rule.needsReview
        case .factory: return rule.origin == .factory
        case .off: return !rule.isEnabled
        case .inEffect, .notInEffect:
            let inEffect = RuleMaintenance.whyInactive(rule, library: library, settings: settings, now: now).isEmpty
            return state == .inEffect ? inEffect : rule.isEnabled && !inEffect
        }
    }

    /// Whether the search finds the rule, looking where it's set to. `term` is lowercased already.
    func matches(_ rule: Rule, term: String) -> Bool {
        guard !term.isEmpty else { return true }
        func has(_ text: String?) -> Bool { text?.lowercased().contains(term) ?? false }
        let programs = [rule.process.program?.identity, rule.process.program?.via].compactMap { $0 }
        switch field {
        case .everything:
            return has(rule.sentence) || has(rule.notes) || has(rule.name)
                || programs.contains { has($0.path) || has($0.bundleID) || has($0.signingID) }
        case .process:
            return has(rule.name) || has(rule.process.title) || programs.contains { has($0.displayName) || has($0.executableName) }
        case .server:
            return has(rule.remote.title) || rule.remote.entries.contains(where: has)
        case .folders:
            return programs.contains { !$0.path.isEmpty && has(($0.path as NSString).deletingLastPathComponent) }
        case .bundleID:
            return programs.contains { has($0.bundleID) || has($0.signingID) }
        case .notes:
            return has(rule.notes)
        }
    }
}

/// The bar over the rules list, on the page's panel: the app the list is narrowed to, where the search looks and the
/// filters, each a pill naming its choice and lit while it leaves rules out; then Clear Filters and the page's own
/// button at the end. In a narrow window the filters share one pill.
struct RuleFilterBar<Trailing: View>: View {
    @Bindable var options: RuleListOptions
    /// Off while there are no rules to narrow: the bar is there only for the app it's narrowed to.
    var showsFilters = true
    /// The app the list is narrowed to, and how to show every rule again.
    var focus: ProcessIdentity?
    var unfocus: () -> Void = {}
    @ViewBuilder var trailing: Trailing

    private var filter: RuleListFilter { options.filter }

    var body: some View {
        HStack(spacing: 8) {
            if let focus { FocusPill(identity: focus, clear: unfocus) }
            if showsFilters {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        searchMenu
                        divider
                        directionMenu
                        actionMenu
                        stateMenu
                        processMenu
                        serverMenu
                    }
                    HStack(spacing: 6) {
                        searchMenu
                        divider
                        allFiltersMenu
                    }
                }
            }
            Spacer(minLength: 6)
            if showsFilters, filter.isNarrowed {
                PanelButton(title: "Clear Filters", symbol: "xmark.circle", help: "Show every rule the search finds again") { options.filter.clear() }
                    .fixedSize()
            }
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // As tall with a paw button at the end as without, so the list starts in the same place on every page.
        .frame(minHeight: 50)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rule filters")
    }

    private var divider: some View {
        Rectangle().fill(Theme.divider).frame(width: 1, height: 18).padding(.horizontal, 3)
    }

    private var searchMenu: some View {
        FilterMenu(label: "Search", title: filter.field.title, isNarrowed: false,
                   help: "Where the search looks: everything, the process, the server, the folders the program is in, its bundle identifier or the notes") {
            Picker("Search", selection: $options.filter.field) {
                ForEach(RuleListFilter.Field.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
    }

    private var directionMenu: some View {
        FilterMenu(title: filter.direction?.title ?? "Any Direction", isNarrowed: filter.direction != nil,
                   help: "Show the rules for outgoing or incoming connections") { directionPicker }
    }

    private var actionMenu: some View {
        FilterMenu(title: filter.action?.title ?? "Any Action", isNarrowed: filter.action != nil,
                   help: "Show the rules that allow, deny, ask, hide, notify or play a sound") { actionPicker }
    }

    private var stateMenu: some View {
        FilterMenu(title: filter.state?.title ?? "Any State", isNarrowed: filter.state != nil,
                   help: "Show the rules to review, those that come with GuardDog, those in effect or not, or those turned off") { statePicker }
    }

    private var processMenu: some View {
        FilterMenu(title: filter.process?.title ?? "Any Process Kind", isNarrowed: filter.process != nil,
                   help: "Show the rules for apps, other programs, macOS’s processes, the Simulator’s, or any process") { processPicker }
    }

    private var serverMenu: some View {
        FilterMenu(title: filter.server?.title ?? "Any Server Kind", isNarrowed: filter.server != nil,
                   help: "Show the rules for any server, hosts, domains, addresses or the local network") { serverPicker }
    }

    private var allFiltersMenu: some View {
        FilterMenu(title: "Filters", isNarrowed: filter.isNarrowed, help: "Show only some of the rules") {
            Menu("Direction") { directionPicker }
            Menu("Action") { actionPicker }
            Menu("State") { statePicker }
            Menu("Process Kind") { processPicker }
            Menu("Server Kind") { serverPicker }
        }
    }

    private var directionPicker: some View {
        Picker("Direction", selection: $options.filter.direction) {
            Text("Any Direction").tag(RuleListFilter.Direction?.none)
            Divider()
            ForEach(RuleListFilter.Direction.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }

    private var actionPicker: some View {
        Picker("Action", selection: $options.filter.action) {
            Text("Any Action").tag(RuleAction?.none)
            Divider()
            ForEach(RuleAction.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }

    private var statePicker: some View {
        Picker("State", selection: $options.filter.state) {
            Text("Any State").tag(RuleListFilter.State?.none)
            Divider()
            ForEach(RuleListFilter.State.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }

    private var processPicker: some View {
        Picker("Process Kind", selection: $options.filter.process) {
            Text("Any Process Kind").tag(RuleListFilter.ProcessKind?.none)
            Divider()
            ForEach(RuleListFilter.ProcessKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }

    private var serverPicker: some View {
        Picker("Server Kind", selection: $options.filter.server) {
            Text("Any Server Kind").tag(RuleListFilter.ServerKind?.none)
            Divider()
            ForEach(RuleListFilter.ServerKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }
}

/// A menu as a pill on the panel, naming its choice (after what it chooses, in quieter words, when `label` is given),
/// lit while it leaves rules out.
private struct FilterMenu<Content: View>: View {
    var label: String?
    let title: String
    let isNarrowed: Bool
    let help: String
    @ViewBuilder var content: Content

    var body: some View {
        Menu {
            content.pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                if let label {
                    Text(label + ":").foregroundStyle(Theme.textSecondary)
                }
                Text(title)
                    .foregroundStyle(isNarrowed ? Theme.onSelection : Theme.textPrimary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isNarrowed ? Theme.onSelection : Theme.textSecondary)
                    .accessibilityHidden(true)
            }
            .font(.gd(12, isNarrowed ? .semibold : .medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: 26)
            .panelPill(lit: isNarrowed)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
        .accessibilityLabel(label.map { "\($0): \(title)" } ?? title)
    }
}

/// The app the rules list is narrowed to, as a lit pill with its icon, and ✕ to show every rule again.
private struct FocusPill: View {
    let identity: ProcessIdentity
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: AppIcons.icon(for: identity)).resizable().frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text("Only the rules for \(identity.displayName)")
                .font(.gd(12, .semibold))
                .foregroundStyle(Theme.onSelection)
                .lineLimit(1)
                .truncationMode(.middle)
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.onSelection)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Show every rule again")
            .accessibilityLabel("Show All Rules")
        }
        .padding(.leading, 7)
        .padding(.trailing, 8)
        .frame(minHeight: 26)
        .panelPill(lit: true)
        .accessibilityElement(children: .contain)
    }
}

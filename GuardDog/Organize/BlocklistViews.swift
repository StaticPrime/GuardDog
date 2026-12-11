import AppKit
import GuardDogKit
import SwiftUI

/// The blocklists: each list with its entries and how its updates go; or every list's entries together.
struct BlocklistsView: View {
    let app: AppModel
    @State private var selection: Set<UUID> = []
    @State private var sortOrder = [KeyPathComparator(\ListRow.name)]
    @State private var showsEntries = false
    /// How many connections each list denied; nil until the filter says.
    @State private var totals: BlocklistTotals?

    private var state: FilterState { app.state }

    nonisolated struct ListRow: Identifiable, Sendable {
        let list: Blocklist
        let id: UUID
        let isOn: Int
        let name: String
        let entries: Int
        let denied: Int
        let alone: Int
        let lastDenied: Date
        let format: String
        let updated: String

        @MainActor init(_ list: Blocklist, use: BlocklistUse?) {
            self.list = list
            id = list.id
            isOn = list.isEnabled ? 1 : 0
            name = list.name
            entries = list.entryCount
            denied = use?.count ?? 0
            alone = use?.alone ?? 0
            lastDenied = use?.last ?? .distantPast
            format = list.format.title
            updated = SubscriptionText.updated(list)
        }
    }

    var body: some View {
        let lists = state.library.blocklists
        VStack(spacing: 0) {
            PageHeader(title: "Blocklists", count: lists.count, symbol: SidebarSymbols.blocklists) {
                Picker("Show", selection: $showsEntries) {
                    Text("Lists").tag(false)
                    Text("Entries").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(lists.isEmpty)
                BarDivider()
                if !lists.isEmpty {
                    BarButton(title: "Update All", symbol: "arrow.clockwise", help: "Download every list again now") {
                        app.actions.updateNow(lists.map(\.id))
                    }
                }
                BarButton(title: "Import…", symbol: "square.and.arrow.down", help: "Add the lists in a blocklists file, or make a list from a file of your own") {
                    app.actions.importBlocklists()
                }
                if !lists.isEmpty {
                    BarButton(title: "Export…", symbol: "square.and.arrow.up", help: "Save every list to a file, to bring them to another Mac or share them") {
                        app.actions.exportBlocklists()
                    }
                }
                BarButton(title: "Add Lists…", symbol: "plus", help: "Choose blocklists to use", isProminent: true) { app.actions.addBlocklists() }
            }
            if showsEntries, !lists.isEmpty {
                BlocklistEntriesView(app: app, source: nil, showsHeader: false)
            } else {
                PageNote(text: summary(lists))
                if lists.isEmpty {
                    EmptyStateView(symbol: SidebarSymbols.blocklists, title: "No blocklists yet",
                                   message: "Blocklists name servers that track, show ads, spread malware or scam. GuardDog denies connections to them from every app, and keeps the lists up to date.",
                                   buttonTitle: "Add Lists…") { app.actions.addBlocklists() }
                } else {
                    table(lists.map { ListRow($0, use: totals?.use(of: $0.id)) }.sorted(using: sortOrder))
                }
            }
        }
        .background(Theme.surfaceWash)
        .task(id: state.library) {
            // Again every few seconds while the page shows: the filter doesn't send the figures with each connection.
            while !Task.isCancelled {
                if let totals = await state.blocklistTotals() { self.totals = totals }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func summary(_ lists: [Blocklist]) -> String {
        let entries = lists.filter(\.isEnabled).reduce(0) { $0 + $1.entryCount }
        let off = state.library.disabledEntries.count
        var text = "\(entries.formatted()) entries from the lists that are on."
        if let totals, totals.denied > 0 {
            text += " They’ve denied \(totals.denied.formatted()) \(totals.denied == 1 ? "connection" : "connections") in all"
            text += totals.lastDenied.map { ", the last \($0.formatted(.relative(presentation: .named)))." } ?? "."
        }
        text += " Each denies connections from every app, as a normal-priority rule would: a rule for an exact host, a high-priority rule, or an app’s own rule for the domain still decides first."
        if off > 0 { text += " \(off.formatted()) \(off == 1 ? "entry is" : "entries are") turned off." }
        return text
    }

    private func table(_ rows: [ListRow]) -> some View {
        Table(of: ListRow.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("On", value: \.isOn) { row in
                Toggle("List is on", isOn: Binding(get: { row.list.isEnabled }, set: { app.actions.setEnabled(row.list, $0) }))
                    .labelsHidden().toggleStyle(.checkbox)
            }
            .width(30)
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 6) {
                    Image(systemName: SidebarSymbols.blocklist).foregroundStyle(Theme.accent)
                    Text(row.name).lineLimit(1)
                }
                .opacity(row.list.isEnabled ? 1 : 0.5)
            }
            .width(min: 140, ideal: 220)
            TableColumn("Entries", value: \.entries) { row in
                Text(row.entries.formatted()).monospacedDigit().foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 80)
            TableColumn("Denied", value: \.denied) { row in
                Text(totals == nil ? "" : row.denied.formatted()).monospacedDigit().foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help("Connections the list names that a blocklist denied, whichever list’s entry decided")
            }
            .width(min: 50, ideal: 70)
            TableColumn("Only This List", value: \.alone) { row in
                Text(totals == nil ? "" : row.alone.formatted()).monospacedDigit().foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help("Those no other list that was on named: what turning this list off would have let through")
            }
            .width(min: 60, ideal: 90)
            TableColumn("Last Denied", value: \.lastDenied) { row in
                Text(row.denied > 0 ? row.lastDenied.formatted(.relative(presentation: .named)) : "").foregroundStyle(Theme.textSecondary).lineLimit(1)
                    .help(row.denied > 0 ? row.lastDenied.formatted(date: .abbreviated, time: .shortened) : "")
            }
            .width(min: 70, ideal: 90)
            TableColumn("Format", value: \.format) { row in Text(row.format).foregroundStyle(Theme.textSecondary).lineLimit(1) }
                .width(min: 80, ideal: 130)
            TableColumn("Updated", value: \.updated) { row in
                Text(row.updated)
                    .foregroundStyle(row.list.subscription?.lastError == nil ? Theme.textSecondary : Theme.danger)
                    .help(row.list.subscription.map { $0.lastError ?? $0.interval.title } ?? SubscriptionText.status(row.list).text)
                    .lineLimit(1)
            }
            .width(min: 70, ideal: 110)
        } rows: {
            ForEach(rows) { TableRow($0) }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            let chosen = state.library.blocklists.filter { ids.contains($0.id) }
            if chosen.count == 1, let list = chosen.first {
                Button("Show Entries") { app.monitor.sidebar = .blocklist(list.id) }
                Button("Edit…") { app.actions.edit(list) }
                if list.isLocal {
                    Button("Replace Entries From File…") { app.actions.replaceEntries(of: list) }
                } else {
                    Button("Update Now") { app.actions.updateNow([list.id]) }
                }
                Divider()
                Button(list.isEnabled ? "Turn Off" : "Turn On") { app.actions.setEnabled(list, !list.isEnabled) }
                Divider()
                Button("Export…") { app.actions.exportBlocklists([list.id]) }
                Button("Export Entries…") { app.actions.exportEntries(of: list) }
                Divider()
                Button("Remove…") { app.actions.delete(list) }
            } else if chosen.count > 1 {
                Button("Export \(chosen.count) Lists…") { app.actions.exportBlocklists(chosen.map(\.id)) }
            }
        } primaryAction: { ids in
            if let id = ids.first { app.monitor.sidebar = .blocklist(id) }
        }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .accessibilityLabel("Blocklists")
    }
}

/// A list's entries, or every list's: searched with the toolbar's search, each turned off or on, how often each denied a
/// connection, and an exception for one app.
struct BlocklistEntriesView: View {
    let app: AppModel
    let source: UUID?
    var showsHeader = true
    @State private var page = BlocklistEntryPage(entries: [], total: 0)
    @State private var limit = 500
    @State private var onlyOff = false
    @State private var onlyUsed = false
    @State private var selection: Set<String> = []
    @State private var problem: String?
    @State private var isLoading = false
    /// How many connections the lists denied (for a list's page); nil while the filter can't say.
    @State private var totals: BlocklistTotals?

    private var state: FilterState { app.state }
    private var list: Blocklist? { state.library.blocklist(source) }

    private var query: BlocklistEntryQuery {
        BlocklistEntryQuery(source: source, search: app.monitor.search.trimmingCharacters(in: .whitespaces), onlyDisabled: onlyOff,
                            onlyUsed: onlyUsed, offset: 0, limit: limit)
    }

    /// Changes when the entries might have: the lists, their counts, the entries turned off.
    private struct Reload: Equatable {
        let query: BlocklistEntryQuery
        let library: RuleLibrary
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader, let list {
                PageHeader(title: list.name, count: list.entryCount, symbol: SidebarSymbols.blocklist) {
                    if list.isLocal {
                        BarButton(title: "Replace Entries…", symbol: "doc.badge.arrow.up", help: "Read the list’s entries from another file") {
                            app.actions.replaceEntries(of: list)
                        }
                    } else {
                        BarButton(title: "Update Now", symbol: "arrow.clockwise", help: "Download the list again now") { app.actions.updateNow([list.id]) }
                    }
                    BarButton(title: "Export Entries…", symbol: "square.and.arrow.up", help: "Save the list’s entries to a text or JSON file") {
                        app.actions.exportEntries(of: list)
                    }
                    BarButton(title: "Edit…", symbol: "pencil", help: "Change the list") { app.actions.edit(list) }
                    BarButton(title: "Remove…", help: "Stop using the list") { app.actions.delete(list) }
                }
                banner(list)
            }
            filterBar
            if let problem {
                EmptyStateView(symbol: "exclamationmark.triangle", title: "The entries couldn’t be read", message: problem)
            } else if page.entries.isEmpty, !isLoading {
                EmptyStateView(symbol: SidebarSymbols.blocklist, title: emptyTitle, message: emptyMessage)
            } else {
                table
            }
        }
        .background(Theme.surfaceWash)
        .task(id: Reload(query: query, library: state.library)) { await load() }
    }

    private var emptyTitle: String {
        if !app.monitor.search.isEmpty || onlyOff || onlyUsed { return "No entries match" }
        if let subscription = list?.subscription, subscription.lastUpdated == nil { return "Not downloaded yet" }
        return "No entries"
    }

    private var emptyMessage: String? {
        if let subscription = list?.subscription, subscription.lastUpdated == nil {
            return subscription.lastError ?? "GuardDog’s network filter downloads the list in a moment."
        }
        return nil
    }

    private func banner(_ list: Blocklist) -> some View {
        let status = SubscriptionText.status(list)
        return HStack(spacing: 12) {
            Toggle("List is on", isOn: Binding(get: { list.isEnabled }, set: { app.actions.setEnabled(list, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(list.format.title + " · " + (list.subscription.map { $0.url.host() ?? "" } ?? "on this Mac")).font(.gd(11.5, .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text(status.text).font(.gd(11.5)).foregroundStyle(status.isProblem ? Theme.danger : Theme.textSecondary).lineLimit(2)
                    .textSelection(.enabled)
                if let totals {
                    Text(Self.denied(totals.use(of: list.id))).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
            }
            Spacer()
            if let entry = list.catalogID.flatMap({ id in RuleActions.catalog.first { $0.id == id } }), let homepage = entry.homepage {
                Link("About the List", destination: homepage).font(.gd(12))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.canvasWash)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            Toggle("Only turned off", isOn: $onlyOff).toggleStyle(.checkbox)
            Toggle("Only used", isOn: $onlyUsed).toggleStyle(.checkbox)
            Spacer()
            if !selection.isEmpty {
                BarButton(title: "Turn Off", help: "Turn the chosen entries off, in every list") { app.actions.setEntries(Array(selection), enabled: false) }
                BarButton(title: "Turn On", help: "Turn the chosen entries on again") { app.actions.setEntries(Array(selection), enabled: true) }
            }
            Text(countText).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).monospacedDigit()
        }
        .font(.gd(12))
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Theme.barWash)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    private var countText: String {
        page.total > page.entries.count ? "\(page.entries.count.formatted()) of \(page.total.formatted())" : "\(page.total.formatted()) entries"
    }

    private var table: some View {
        Table(page.entries, selection: $selection) {
            TableColumn("On") { entry in
                Toggle("Entry is on", isOn: Binding(get: { entry.isEnabled }, set: { app.actions.setEntries([entry.id], enabled: $0) }))
                    .labelsHidden().toggleStyle(.checkbox)
            }
            .width(30)
            TableColumn("Entry") { entry in
                Text(entry.text).font(.code(12)).lineLimit(1).truncationMode(.middle).opacity(entry.isEnabled ? 1 : 0.5)
                    .help(entry.kind == .domain ? "\(entry.text) and every name in it" : entry.text)
            }
            .width(min: 160, ideal: 240)
            TableColumn("Covers") { entry in
                Text(Self.kind(entry.kind)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Lists") { entry in
                Text(entry.sources.compactMap { state.library.blocklist($0)?.name }.joined(separator: ", "))
                    .foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .width(min: 80, ideal: 150)
            TableColumn("Denied") { entry in
                Text(entry.useCount > 0 ? entry.useCount.formatted() : "").monospacedDigit().foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 48, ideal: 56)
            TableColumn("Last Denied") { entry in
                Text(entry.lastUsed.map { $0.formatted(.relative(presentation: .named)) } ?? "").foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            menu(page.entries.filter { ids.contains($0.id) })
        }
        .safeAreaInset(edge: .bottom) {
            if page.total > page.entries.count {
                Button("Show More") { limit += 500 }
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .accessibilityLabel("Blocklist entries")
    }

    @ViewBuilder private func menu(_ entries: [BlocklistEntry]) -> some View {
        if entries.contains(where: \.isEnabled) {
            Button("Turn Off") { app.actions.setEntries(entries.map(\.id), enabled: false) }
        }
        if entries.contains(where: { !$0.isEnabled }) {
            Button("Turn On") { app.actions.setEntries(entries.map(\.id), enabled: true) }
        }
        if entries.count == 1, let entry = entries.first {
            let apps = app.actions.exceptionApps(for: entry.text)
            if !apps.isEmpty {
                Menu("Allow for One App Only") {
                    ForEach(apps.prefix(30), id: \.key) { identity in
                        Button(identity.displayName) { app.actions.allowEntry(entry.text, kind: entry.kind, for: identity) }
                    }
                }
            }
            Divider()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.text, forType: .string)
            }
        }
    }

    /// "Denied 1,234 connections, 56 no other list named; the last 2 minutes ago."
    static func denied(_ use: BlocklistUse?) -> String {
        guard let use, use.count > 0 else { return "Hasn’t denied anything yet" }
        let connections = use.count == 1 ? "1 connection" : "\(use.count.formatted()) connections"
        let alone = use.alone == use.count ? (use.count == 1 ? "no other list named it" : "none of them named by another list")
            : "\(use.alone.formatted()) no other list named"
        return "Denied \(connections), \(alone); the last \(use.last.formatted(.relative(presentation: .named)))"
    }

    static func kind(_ kind: BlocklistEntry.Kind) -> String {
        switch kind {
        case .host: "This name"
        case .domain: "The domain"
        case .address: "Addresses"
        }
    }

    private func load() async {
        isLoading = true
        do {
            page = try await state.entries(query)
            if source != nil { totals = await state.blocklistTotals() }
            problem = nil
            selection = selection.filter { id in page.entries.contains { $0.id == id } }
        } catch {
            problem = error.localizedDescription
        }
        isLoading = false
    }
}

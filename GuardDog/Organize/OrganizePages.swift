import AppKit
import GuardDogKit
import SwiftUI

// MARK: Groups

/// The rule groups: the person's own, the ones that come with GuardDog, and the ones subscribed to.
struct GroupsView: View {
    let app: AppModel
    @State private var selection: Set<UUID> = []
    @State private var sortOrder = [KeyPathComparator(\GroupRow.name)]

    private var state: FilterState { app.state }

    nonisolated struct GroupRow: Identifiable, Sendable {
        let group: RuleGroup
        let id: UUID
        let isOn: Int
        let name: String
        let kind: String
        let rules: Int
        let updated: String

        @MainActor init(_ group: RuleGroup, rules: Int) {
            self.group = group
            id = group.id
            isOn = group.isEnabled ? 1 : 0
            name = group.name
            kind = GroupText.kind(group)
            self.rules = rules
            updated = group.subscription.map(SubscriptionText.updated) ?? ""
        }
    }

    private var rows: [GroupRow] {
        let counts = Dictionary(grouping: state.rules.compactMap(\.groupID), by: { $0 }).mapValues(\.count)
        return state.library.groups.map { GroupRow($0, rules: counts[$0.id] ?? 0) }.sorted(using: sortOrder)
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            if rows.contains(where: { $0.group.isRemote }) {
                PageHeader(title: "Rule Groups", symbol: SidebarSymbols.groups) {
                    BarButton(title: "Update All", symbol: "arrow.clockwise", help: "Download every subscribed group again now") {
                        app.actions.updateNow(state.library.groups.filter(\.isRemote).map(\.id))
                    }
                }
            }
            Table(of: GroupRow.self, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("On", value: \.isOn) { row in
                    Toggle("Group is on", isOn: Binding(get: { row.group.isEnabled }, set: { app.actions.setEnabled(row.group, $0) }))
                        .labelsHidden().toggleStyle(TickBoxStyle())
                }
                .width(30)
                TableColumn("Name", value: \.name) { row in
                    TiledName(name: row.name, symbol: SidebarSymbols.group(row.group), palette: OrganizeTiles.group(row.group),
                              isOn: row.group.isEnabled)
                }
                .width(min: 140, ideal: 200)
                TableColumn("Kind", value: \.kind) { row in Text(row.kind).foregroundStyle(Theme.textSecondary).lineLimit(1) }
                    .width(min: 100, ideal: 200)
                TableColumn("Rules", value: \.rules) { row in
                    Text("\(row.rules)").monospacedDigit().foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 44, ideal: 56)
                TableColumn("Updated", value: \.updated) { row in
                    if let subscription = row.group.subscription {
                        Text(row.updated)
                            .foregroundStyle(subscription.lastError == nil ? Theme.textSecondary : Theme.danger)
                            .help(subscription.lastError ?? subscription.interval.title)
                            .lineLimit(1)
                    }
                }
                .width(min: 70, ideal: 110)
            } rows: {
                ForEach(rows) { row in
                    TableRow(row)
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let group = ids.first.flatMap(state.library.group) { menu(group) }
            } primaryAction: { ids in
                if let id = ids.first { app.monitor.sidebar = .group(id) }
            }
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
            .accessibilityLabel("Rule groups")
            PageFoot(note: "Drag rules onto a group in the sidebar to file them (⌥ copies them). Turning a group off turns its rules off.") {
                BarButton(title: "Subscribe…", symbol: "globe", help: "Subscribe to a group of rules on the web") { app.actions.subscribeToGroup() }
                PawButton("New Group", look: .orange, compact: true) { app.actions.newGroup() }
                    .help("A group for rules of your own")
            }
        }
    }

    @ViewBuilder private func menu(_ group: RuleGroup) -> some View {
        Button("Show Rules") { app.monitor.sidebar = .group(group.id) }
        Button("Edit…") { app.actions.edit(group) }
        if group.isRemote { Button("Update Now") { app.actions.updateNow([group.id]) } }
        Divider()
        Button(group.isEnabled ? "Turn Off" : "Turn On") { app.actions.setEnabled(group, !group.isEnabled) }
        Button("Export…") { app.actions.exportRules(state.rules.filter { $0.groupID == group.id }.map(\.id), name: group.name) }
        if group.kind != .factory {
            Divider()
            Button("Delete…") { app.actions.delete(group) }
        }
    }
}

// MARK: Profiles

/// The profiles: which is on, the mode each sets, and how many rules each has.
struct ProfilesView: View {
    let app: AppModel
    @State private var selection: Set<UUID> = []

    private var state: FilterState { app.state }

    var body: some View {
        let profiles = state.library.profiles
        VStack(spacing: 0) {
            if state.activeProfile != nil {
                PageHeader(title: "Profiles", symbol: SidebarSymbols.profiles) {
                    BarButton(title: "Turn Off Profile", symbol: "stop.circle", help: "Go back to no profile") { app.actions.activate(nil) }
                }
            }
            if profiles.isEmpty {
                EmptyStateView(symbol: SidebarSymbols.profiles, title: "No profiles yet",
                               message: "Make one for working, for a café’s Wi-Fi, or for presenting with everything new denied.",
                               buttonTitle: "New Profile") { app.actions.newProfile() }
            } else {
                Table(profiles, selection: $selection) {
                    TableColumn("On") { profile in
                        let isOn = state.settings.activeProfileID == profile.id
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isOn ? Theme.allowed : Theme.textTertiary)
                            .help(isOn ? "On" : "Off")
                            .accessibilityLabel(isOn ? "On" : "Off")
                    }
                    .width(30)
                    TableColumn("Name") { profile in
                        TiledName(name: profile.name, symbol: OrganizeTiles.profileSymbol, palette: OrganizeTiles.profile)
                    }
                    .width(min: 140, ideal: 200)
                    TableColumn("Mode") { profile in
                        Text(profile.mode?.title ?? "As set").foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    .width(min: 80, ideal: 120)
                    TableColumn("Rules") { profile in
                        Text("\(state.rules.count { $0.profileID == profile.id })").monospacedDigit().foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 44, ideal: 56)
                    TableColumn("Turned On By") { profile in
                        Text(networks(turningOn: profile)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    .width(min: 100, ideal: 200)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let profile = ids.first.flatMap(state.library.profile) { menu(profile) }
                } primaryAction: { ids in
                    if let id = ids.first { app.monitor.sidebar = .profile(id) }
                }
                .scrollContentBackground(.hidden)
                .alternatingRowBackgrounds(.disabled)
                .accessibilityLabel("Profiles")
                // The one thing to do is in the empty page's middle while there are none.
                PageFoot(note: "A profile’s rules apply only while it’s on. Turn one on from the foot of the sidebar or the Filter menu, or let a network turn it on.") {
                    PawButton("New Profile", look: .orange, compact: true) { app.actions.newProfile() }
                        .help("A set of rules for a situation")
                }
            }
        }
    }

    private func networks(turningOn profile: Profile) -> String {
        state.library.networks.filter { $0.action == .activate(profile.id) }.map(\.name).joined(separator: ", ")
    }

    @ViewBuilder private func menu(_ profile: Profile) -> some View {
        let isOn = state.settings.activeProfileID == profile.id
        Button(isOn ? "Turn Off" : "Turn On") { app.actions.activate(isOn ? nil : profile.id) }
        Button("Show Rules") { app.monitor.sidebar = .profile(profile.id) }
        Button("Edit…") { app.actions.edit(profile) }
        Divider()
        Button("Delete…") { app.actions.delete(profile) }
    }
}

// MARK: Networks

/// The networks GuardDog knows, each by its router, and what happens when the Mac joins one.
struct NetworksView: View {
    let app: AppModel
    @State private var selection: Set<String> = []
    @State private var renaming: String?
    @State private var newName = ""

    private var state: FilterState { app.state }

    var body: some View {
        let networks = state.library.networks.sorted { $0.lastSeen > $1.lastSeen }
        VStack(spacing: 0) {
            if !selection.isEmpty {
                PageHeader(title: "Networks", symbol: SidebarSymbols.networks) {
                    BarButton(title: "Forget…", symbol: "trash", help: "Forget the chosen networks") {
                        app.actions.forget(networks.filter { selection.contains($0.id) })
                    }
                }
            }
            current
            if networks.isEmpty {
                EmptyStateView(symbol: SidebarSymbols.networks, title: "No networks yet",
                               message: "A network can turn a profile on when the Mac joins it.")
            } else {
                Table(networks, selection: $selection) {
                    TableColumn("Name") { network in
                        let isCurrent = network.id == state.library.currentNetworkID
                        if renaming == network.id {
                            HStack(spacing: 8) {
                                IconTile(symbol: isCurrent ? "wifi" : SidebarSymbols.networks, palette: isCurrent ? .green : OrganizeTiles.network, size: 20)
                                TextField("Name", text: $newName)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { rename(network) }
                                    .onExitCommand { renaming = nil }
                            }
                        } else {
                            TiledName(name: network.name, symbol: isCurrent ? "wifi" : SidebarSymbols.networks,
                                      palette: isCurrent ? .green : OrganizeTiles.network,
                                      detail: network.wifiName.flatMap { $0 == network.name ? nil : $0 })
                                .help(isCurrent ? "The Mac is on this network" : "")
                                .accessibilityElement(children: .combine)
                                .accessibilityValue(isCurrent ? "Current network" : "")
                        }
                    }
                    .width(min: 160, ideal: 260)
                    TableColumn("Router") { network in
                        Text(network.id).font(.code(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1).textSelection(.enabled)
                    }
                    .width(124)
                    TableColumn("When Joined") { network in
                        NetworkChoicePicker(title: "When joined", choice: Binding(get: { NetworkChoice(network.action) }, set: { choice in
                            var network = network
                            network.action = choice.networkAction
                            app.actions.save(network)
                        }), profiles: state.library.profiles)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                    .width(min: 130, ideal: 160, max: 200)
                    TableColumn("Last Joined") { network in
                        Text(network.lastSeen.formatted(.relative(presentation: .named))).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    .width(min: 70, ideal: 100, max: 140)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    let chosen = networks.filter { ids.contains($0.id) }
                    if chosen.count == 1, let network = chosen.first {
                        Button("Rename") { startRenaming(network) }
                        Button("Copy Router Address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(network.id, forType: .string)
                        }
                        Divider()
                    }
                    if !chosen.isEmpty { Button("Forget…") { app.actions.forget(chosen) } }
                } primaryAction: { ids in
                    if let network = networks.first(where: { ids.contains($0.id) }) { startRenaming(network) }
                }
                .scrollContentBackground(.hidden)
                .alternatingRowBackgrounds(.disabled)
                .accessibilityLabel("Networks")
            }
            // Wi-Fi names come only with Location Services: said while no network has one.
            if !networks.contains(where: { $0.wifiName != nil }) {
                PageFoot(note: "Wi-Fi names need Location Services: turn them on in Settings ▸ Profiles & Networks.") { EmptyView() }
            }
        }
    }

    /// The network the Mac is on, and what happens on networks GuardDog hasn't seen.
    private var current: some View {
        let network = state.library.currentNetwork
        return HStack(spacing: 12) {
            IconTile(symbol: network == nil ? "questionmark" : "wifi", palette: network == nil ? .slate : .green, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("Now on").font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                if let network {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(network.name).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(Theme.textPrimary)
                        if let wifi = network.wifiName, wifi != network.name {
                            Text(wifi).font(.gd(12)).foregroundStyle(Theme.textSecondary).help("Its Wi-Fi name")
                        }
                    }
                    .lineLimit(1)
                } else {
                    Text("A network GuardDog can’t tell apart (no router, or a VPN)").font(.gd(13, .medium)).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text("On a network GuardDog hasn’t seen").font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                NetworkChoicePicker(title: "On a new network", choice: Binding(get: { NetworkChoice(state.settings.unknownNetwork) }, set: { choice in
                    app.actions.run("The setting couldn’t be changed.") { try await self.state.change { $0.unknownNetwork = choice.unknownAction } }
                }), profiles: state.library.profiles, offersAsk: true)
                .labelsHidden()
                .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    private func startRenaming(_ network: KnownNetwork) {
        newName = network.name
        renaming = network.id
    }

    private func rename(_ network: KnownNetwork) {
        renaming = nil
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != network.name else { return }
        var network = network
        network.name = name
        app.actions.save(network)
    }
}

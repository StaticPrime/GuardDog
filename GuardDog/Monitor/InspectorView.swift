import GuardDogKit
import SwiftUI

/// The inspector: what's chosen in the list, card by card. With nothing chosen, a summary of everything.
struct InspectorView: View {
    let app: AppModel
    private var monitor: MonitorModel { app.monitor }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if monitor.sidebar.isRules {
                    RulesInspector(app: app)
                } else {
                    switch monitor.selection {
                    case let .app(id)?:
                        if let summary = monitor.app(id) {
                            AppCards(app: summary, flows: monitor.flows(for: .app(id)))
                            RuleCards(app: app, title: "Rules for this app", rules: app.state.rules(about: summary.identity).map { ($0, false) },
                                      verdicts: summary.verdicts)
                        } else {
                            summary
                        }
                    case let .host(appID, hostID)?:
                        if let summary = monitor.app(appID), let host = monitor.host(app: appID, host: hostID) {
                            let selection = MonitorSelection.host(app: appID, host: hostID)
                            HostCards(app: summary, host: host, flows: monitor.flows(for: selection))
                            let matches = monitor.latestFacts(for: selection).map { app.state.matchingRules($0) } ?? []
                            RuleCards(app: app, title: "Rules that apply", rules: matches.enumerated().map { ($1.rule, $0 == 0) },
                                      verdicts: host.verdicts)
                        } else {
                            summary
                        }
                    case nil:
                        summary
                    }
                }
            }
            .padding(12)
        }
        .background(Theme.canvas)
        .accessibilityLabel("Inspector")
    }

    private var summary: some View {
        let busiest = monitor.allApps.sorted { $0.sent + $0.received > $1.sent + $1.received }.prefix(5)
        return VStack(alignment: .leading, spacing: 12) {
            InspectorCard(title: "Everything") {
                PropertyRow(label: "Apps", value: "\(monitor.allApps.count)")
                PropertyRow(label: "Connections", value: "\(monitor.connectionCount) (\(monitor.totals.open) open)")
                if case let .running(status) = app.setup.state, status.connectionsDenied > 0 {
                    PropertyRow(label: "Denied", value: "\(status.connectionsDenied) since the filter started", tint: Theme.denied)
                }
                if !app.state.alerts.isEmpty {
                    PropertyRow(label: "Waiting", value: "\(app.state.alerts.count) to answer", tint: Theme.accentText)
                }
                if app.state.reviewCount > 0 {
                    PropertyRow(label: "To review", value: app.state.reviewCount == 1 ? "1 rule" : "\(app.state.reviewCount) rules", tint: Theme.toReview)
                }
                PropertyRow(label: "Sent", value: ByteText.string(monitor.totals.sent), tint: Theme.textPrimary)
                PropertyRow(label: "Received", value: ByteText.string(monitor.totals.received))
            }
            if !busiest.isEmpty {
                InspectorCard(title: "Most traffic") {
                    ForEach(Array(busiest), id: \.id) { app in
                        HStack(spacing: 8) {
                            Image(nsImage: AppIcons.icon(for: app.identity)).resizable().frame(width: 16, height: 16)
                            Text(app.identity.displayName).font(.gd(12)).lineLimit(1)
                            Spacer()
                            Text(ByteText.string(app.sent + app.received)).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Text("Choose an app or a host to see more about it.")
                .font(.gd(11.5))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 4)
        }
    }
}

/// An app: who made it and whether its signature proves it, and what it has done.
private struct AppCards: View {
    let app: AppSummary
    let flows: [LiveFlow]

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: AppIcons.icon(for: app.identity)).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.identity.displayName).font(.gd(15, .semibold)).foregroundStyle(Theme.textPrimary)
                Text(app.identity.signer.title).font(.gd(11.5)).foregroundStyle(app.identity.signer.isTrusted ? Theme.textSecondary : Theme.warning)
            }
        }
        .padding(.horizontal, 4)
        IdentityCard(title: "App", identity: app.identity)
        InspectorCard(title: "Traffic") {
            PropertyRow(label: "Connections", value: "\(app.totalConnections) (\(app.openConnections) open)")
            PropertyRow(label: "Hosts", value: "\(app.hosts.count)")
            PropertyRow(label: "Sent", value: ByteText.string(app.sent))
            PropertyRow(label: "Received", value: ByteText.string(app.received))
            PropertyRow(label: "First seen", value: app.firstSeen.formatted(date: .abbreviated, time: .standard))
            PropertyRow(label: "Last active", value: app.openConnections > 0 ? "Now" : app.lastActivity.formatted(date: .abbreviated, time: .standard))
        }
        let helpers = Set(flows.compactMap(\.facts.via)).sorted { $0.displayName < $1.displayName }
        ForEach(helpers, id: \.key) { helper in
            IdentityCard(title: "Connects through", identity: helper)
        }
    }
}

/// A host: where it is, how the app reached it, and the connections to it.
private struct HostCards: View {
    let app: AppSummary
    let host: HostSummary
    let flows: [LiveFlow]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: host.direction == .incoming ? "arrow.down.left.circle" : "globe")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name).font(.gd(15, .semibold)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                Text(host.direction == .incoming ? "Connected to \(app.identity.displayName)" : "Reached by \(app.identity.displayName)")
                    .font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 4)
        InspectorCard(title: "Host") {
            PropertyRow(label: "Name", value: IPAddress(host.name) == nil ? host.name : "Not known")
            PropertyRow(label: host.addresses.count == 1 ? "Address" : "Addresses", value: host.addresses.joined(separator: "\n"), monospaced: true)
            PropertyRow(label: "Where", value: Self.scope(host.scope))
            PropertyRow(label: "Direction", value: host.direction == .incoming ? "Incoming" : "Outgoing")
            PropertyRow(label: host.ports.count == 1 ? "Port" : "Ports", value: host.ports.map(String.init).joined(separator: ", "), monospaced: true)
            PropertyRow(label: "Protocol", value: host.transports.map(\.title).joined(separator: ", "))
            if !host.viaNames.isEmpty { PropertyRow(label: "Through", value: host.viaNames.joined(separator: "\n")) }
        }
        InspectorCard(title: "Traffic") {
            PropertyRow(label: "Connections", value: "\(host.totalConnections) (\(host.openConnections) open)")
            PropertyRow(label: "Sent", value: ByteText.string(host.sent))
            PropertyRow(label: "Received", value: ByteText.string(host.received))
            PropertyRow(label: "First seen", value: host.firstSeen.formatted(date: .abbreviated, time: .standard))
            PropertyRow(label: "Last active", value: host.openConnections > 0 ? "Now" : host.lastActivity.formatted(date: .abbreviated, time: .standard))
        }
        InspectorCard(title: "Latest connections") {
            ForEach(flows.prefix(8)) { flow in
                HStack(spacing: 6) {
                    Circle().fill(flow.isOpen ? Theme.success : Theme.textTertiary).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(flow.facts.started.formatted(date: .omitted, time: .standard)).font(.gd(11.5)).monospacedDigit()
                    Text(flow.facts.remote?.address ?? "").font(.code(11)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(ByteText.string(flow.sent + flow.received)).font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(flow.isOpen ? "Open" : "Closed")
            }
        }
    }

    static func scope(_ scope: IPAddress.Scope?) -> String {
        switch scope {
        case .loopback: "This Mac"
        case .localNetwork: "Local network"
        case .multicast: "Many devices (multicast)"
        case .broadcast: "Every device on the network"
        case .internet: "Internet"
        case nil: "Not known"
        }
    }
}

/// A program's code signature, and where it is.
private struct IdentityCard: View {
    let title: String
    let identity: ProcessIdentity

    var body: some View {
        InspectorCard(title: title) {
            PropertyRow(label: "Name", value: identity.displayName)
            PropertyRow(label: "Signed by", value: identity.signer.title, tint: identity.signer.isTrusted ? Theme.textPrimary : Theme.warning)
            if let team = identity.teamID { PropertyRow(label: "Team", value: team, monospaced: true) }
            if let signingID = identity.signingID { PropertyRow(label: "Identifier", value: signingID, monospaced: true) }
            if let bundleID = identity.bundleID, bundleID != identity.signingID { PropertyRow(label: "Bundle ID", value: bundleID, monospaced: true) }
            PropertyRow(label: "Path", value: identity.path.isEmpty ? "Not known" : identity.path, monospaced: true)
        }
    }
}

/// The rules about what's chosen in the Monitor, the one that decides first, each with what can be done to it.
private struct RuleCards: View {
    let app: AppModel
    let title: String
    /// The rules, each with whether it's the one that decides.
    let rules: [(Rule, Bool)]
    let verdicts: VerdictTally

    var body: some View {
        InspectorCard(title: title) {
            if verdicts.allowed + verdicts.denied + verdicts.waiting > 0 {
                HStack(spacing: 12) {
                    tally(verdicts.allowed, "allowed", Theme.allowed)
                    tally(verdicts.denied, "denied", Theme.denied)
                    tally(verdicts.waiting, "waiting", Theme.accentText)
                }
            }
            if rules.isEmpty {
                Text("No rule covers this yet.").font(.gd(11.5)).foregroundStyle(Theme.textTertiary)
            }
            ForEach(rules, id: \.0.id) { rule, decides in
                RuleLine(app: app, rule: rule, decides: decides)
            }
            BarButton(title: "New Rule…", symbol: "plus", help: "A new rule, shaped like what’s chosen (⌘N)") { app.actions.newRule() }
        }
    }

    @ViewBuilder private func tally(_ count: Int, _ word: String, _ color: Color) -> some View {
        if count > 0 {
            Text("\(count) \(word)").font(.gd(11.5, .medium)).foregroundStyle(color)
        }
    }
}

/// One rule in a card: its action, what it says, and a menu.
struct RuleLine: View {
    let app: AppModel
    let rule: Rule
    var decides = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ActionCapsule(action: rule.action, needsReview: rule.needsReview)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.sentence).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                let notes = [decides ? "Decides" : nil, rule.isEnabled ? nil : "Off", rule.lifetime.isTemporary ? RuleText.lifetime(rule.lifetime) : nil,
                             rule.priority == .normal ? nil : rule.priority.title + " priority"].compactMap { $0 }
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · ")).font(.gd(10.5, .medium))
                        .foregroundStyle(decides ? Theme.accentText : Theme.textSecondary)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Edit Rule…") { app.actions.edit(rule) }
                if rule.needsReview { Button("Approve") { app.actions.approve([rule.id]) } }
                Button(rule.isEnabled ? "Turn Off" : "Turn On") { app.actions.setEnabled([rule.id], !rule.isEnabled) }
                Divider()
                Button("Delete…") { app.actions.delete([rule.id]) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("What to do with this rule")
        }
        .opacity(rule.isEnabled ? 1 : 0.6)
        .accessibilityElement(children: .contain)
    }
}

/// The inspector beside the rules: the chosen rule in full, a few chosen at once, or a summary.
private struct RulesInspector: View {
    let app: AppModel

    var body: some View {
        let chosen = app.state.rules.filter { app.monitor.ruleSelection.contains($0.id) }
        if chosen.count == 1, let rule = chosen.first {
            RuleDetails(app: app, rule: rule)
        } else if chosen.count > 1 {
            InspectorCard(title: "\(chosen.count) rules") {
                ForEach(chosen.prefix(6)) { RuleLine(app: app, rule: $0) }
                if chosen.count > 6 { Text("and \(chosen.count - 6) more").font(.gd(11.5)).foregroundStyle(Theme.textSecondary) }
                HStack(spacing: 6) {
                    if chosen.contains(where: \.needsReview) {
                        BarButton(title: "Approve", help: "They leave To Review") { app.actions.approve(chosen.map(\.id)) }
                    }
                    BarButton(title: chosen.allSatisfy(\.isEnabled) ? "Turn Off" : "Turn On", help: "Turn the rules on or off") {
                        app.actions.setEnabled(chosen.map(\.id), !chosen.allSatisfy(\.isEnabled))
                    }
                    BarButton(title: "Delete…", help: "Delete the rules") { app.actions.delete(chosen.map(\.id)) }
                }
            }
        } else {
            let rules = app.state.rules
            InspectorCard(title: "Rules") {
                PropertyRow(label: "Rules", value: "\(rules.count)")
                PropertyRow(label: "Allow", value: "\(rules.count { $0.action == .allow })", tint: Theme.allowed)
                PropertyRow(label: "Deny", value: "\(rules.count { $0.action == .deny })", tint: Theme.denied)
                PropertyRow(label: "Ask", value: "\(rules.count { $0.action == .ask })")
                PropertyRow(label: "To review", value: "\(app.state.reviewCount)", tint: Theme.toReview)
                PropertyRow(label: "Temporary", value: "\(app.state.temporaryCount)")
                PropertyRow(label: "Off", value: "\(rules.count { !$0.isEnabled })")
            }
            InspectorCard(title: "Which rule decides") {
                Text("The most specific rule that matches a connection decides: a high-priority rule first, then one for an exact host or address, then an address range, then a domain, then any server. Then fewer ports, a named protocol, a named app, and one direction. Deny goes before Allow when all else is equal.")
                    .font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One rule in full.
private struct RuleDetails: View {
    let app: AppModel
    let rule: Rule

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProcessIcon(match: rule.process, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                ActionCapsule(action: rule.action, needsReview: rule.needsReview)
                Text(rule.sentence).font(.gd(13, .semibold)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 4)
        HStack(spacing: 6) {
            BarButton(title: "Edit…", symbol: "pencil", help: "Edit the rule", isProminent: true) { app.actions.edit(rule) }
            if rule.needsReview {
                BarButton(title: "Approve", symbol: "checkmark", help: "It leaves To Review") { app.actions.approve([rule.id]) }
            }
            BarButton(title: rule.isEnabled ? "Turn Off" : "Turn On", help: "Turn the rule on or off") { app.actions.setEnabled([rule.id], !rule.isEnabled) }
            BarButton(title: "Delete…", help: "Delete the rule") { app.actions.delete([rule.id]) }
        }
        .padding(.horizontal, 4)
        InspectorCard(title: "Rule") {
            PropertyRow(label: "Process", value: rule.process.title)
            if let program = rule.process.program {
                PropertyRow(label: "Path", value: program.identity.path, monospaced: true)
                PropertyRow(label: "Signed by", value: program.identity.signer.title)
                PropertyRow(label: "Signature", value: program.checksIdentity ? "Checked" : "Not checked", tint: program.checksIdentity ? Theme.textPrimary : Theme.warning)
            }
            PropertyRow(label: "Direction", value: rule.direction.title)
            PropertyRow(label: rule.remote.entries.count > 1 ? "Servers" : "Server",
                        value: rule.remote.entries.isEmpty ? rule.remote.title : rule.remote.entries.joined(separator: "\n"),
                        monospaced: !rule.remote.entries.isEmpty)
            PropertyRow(label: "Ports", value: rule.ports.description, monospaced: !rule.ports.isAny)
            PropertyRow(label: "Protocol", value: rule.transport?.title ?? "Any")
            PropertyRow(label: "Priority", value: rule.priority.title)
            PropertyRow(label: "Lasts", value: RuleText.lifetime(rule.lifetime))
            PropertyRow(label: "State", value: rule.isEnabled ? (rule.needsReview ? "On, to review" : "On") : "Off")
        }
        InspectorCard(title: "History") {
            PropertyRow(label: "Origin", value: RuleText.origin(rule.origin))
            PropertyRow(label: "Made", value: rule.created.formatted(date: .abbreviated, time: .shortened))
            if rule.modified > rule.created.addingTimeInterval(1) {
                PropertyRow(label: "Changed", value: rule.modified.formatted(date: .abbreviated, time: .shortened))
            }
            PropertyRow(label: "Last used", value: rule.lastUsed?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
            PropertyRow(label: "Uses", value: "\(rule.useCount)")
        }
        if !rule.notes.isEmpty {
            InspectorCard(title: "Notes") {
                Text(rule.notes).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

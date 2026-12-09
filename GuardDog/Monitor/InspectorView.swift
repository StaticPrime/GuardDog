import GuardDogKit
import SwiftUI

/// The inspector: what's chosen in the list, card by card. With nothing chosen, a summary of everything.
struct InspectorView: View {
    let monitor: MonitorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch monitor.selection {
                case let .app(id)?:
                    if let app = monitor.app(id) { AppCards(app: app, flows: monitor.flows(for: .app(id))) } else { summary }
                case let .host(appID, hostID)?:
                    if let app = monitor.app(appID), let host = monitor.host(app: appID, host: hostID) {
                        HostCards(app: app, host: host, flows: monitor.flows(for: .host(app: appID, host: hostID)))
                    } else {
                        summary
                    }
                case nil:
                    summary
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

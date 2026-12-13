import GuardDogKit
import SwiftUI

/// How GuardDog's DNS proxy is doing, in figures: the whole (the share of lookups answered, how long answers take, the
/// last lookup, those blocked, and those that fell back to the network's servers, if any) and each server it asked, the
/// chosen ones encrypted and those asked unencrypted (the network's, a VPN's, an exception's own), with its status, how
/// often and how fast it answered, and its last lookup. On the DNS page, on its backdrop, two cards to a row; in
/// Settings ▸ DNS's status popover, one, in `Theme`'s colours.
struct DNSMetricsView: View {
    let report: DNSStatusReport
    var catalog: (DNSServer) -> DNSCatalogEntry? = { _ in nil }
    /// One card to a row, the tiles in two rows: for the popover.
    var compact = false
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        VStack(alignment: .leading, spacing: isOnBackdrop ? 12 : 8) {
            DNSOverviewTiles(report: report, compact: compact)
            if report.servers.isEmpty {
                Text("No servers are chosen: lookups go to the network’s own DNS servers, unencrypted.")
                    .font(.gd(isOnBackdrop ? 12.5 : 11.5))
                    .foregroundStyle(isOnBackdrop ? Theme.onBackdropSecondary : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                cards(report.servers.enumerated().map { index, server in
                    AnyView(DNSServerCard(chosen: server, choice: index, entry: catalog(server.server)))
                })
            }
            if !report.plainServers.isEmpty {
                Text("Asked unencrypted")
                    .font(.gd(10.5, .semibold))
                    .foregroundStyle(isOnBackdrop ? Theme.onBackdropSecondary : Theme.textSecondary)
                    .textCase(.uppercase)
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)
                cards(report.plainServers.map { AnyView(DNSServerCard(plain: $0)) })
            }
        }
    }

    private func cards(_ views: [AnyView]) -> some View {
        let spacing: CGFloat = isOnBackdrop ? 12 : 8
        let columns = compact ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: spacing, alignment: .top), GridItem(.flexible(), alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
            ForEach(Array(views.enumerated()), id: \.offset) { _, view in view }
        }
    }
}

/// The DNS lights where they sit on a backdrop: symbols only, each 3:1 or better on a card on the DNS page's teal
/// (answering 4:1, idle 3.5:1, off 3.8:1, failing 4.2:1, set aside 3.2:1).
enum DNSBackdropLight {
    static let idle = Theme.hex(0x9CCBFF)
    static let off = Color.white.opacity(0.7)

    static func color(_ state: DNSState?) -> Color {
        switch state {
        case .active: Theme.onBackdropGood
        case .idle: idle
        case .degraded: Theme.onBackdropCaution
        case .failing: Theme.onBackdropAlarm
        case .off, nil: off
        }
    }

    static func color(_ status: DNSServerStatus) -> Color {
        switch status {
        case .unused: off
        case .answering: Theme.onBackdropGood
        case .failing: Theme.onBackdropCaution
        case .setAside: Theme.onBackdropAlarm
        }
    }
}

/// The whole, in tiles: the share answered, the average answer, the last lookup, the lookups blocked, and, when there
/// were any, those sent to the network's servers because the chosen ones didn't answer. On a backdrop, cards with icon
/// tiles and big rounded numbers; elsewhere, small tiles.
struct DNSOverviewTiles: View {
    let report: DNSStatusReport
    var compact = false
    @Environment(\.isOnBackdrop) private var isOnBackdrop
    @State private var width: CGFloat = 760

    var body: some View {
        // Once a second, so "3 s ago" stays true.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if isOnBackdrop {
                FigureRow(cards: figures(now: context.date).map { figure in
                    FigureCard(title: figure.title, value: figure.value, symbol: figure.symbol, palette: figure.palette, inline: true)
                }, width: width, minimumWidth: 150, spacing: 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: compact ? 3 : 5), spacing: 8) {
                    ForEach(figures(now: context.date), id: \.title) { figure in
                        StatTile(title: figure.title, value: figure.value, tint: figure.tint).help(figure.help ?? "")
                    }
                }
            }
        }
    }

    /// A figure: what it's called, its value, its tile, and the colour of its number on a panel.
    private struct Figure {
        let title: String
        let value: String
        let symbol: String
        let palette: TilePalette
        let tint: Color
        var help: String?
    }

    private func figures(now: Date) -> [Figure] {
        let weak = (report.successRate ?? 1) < 0.9
        var figures = [
            Figure(title: "Answered", value: DNSText.percent(report.successRate), symbol: "checkmark.seal.fill", palette: weak ? .amber : .green,
                   tint: weak ? Theme.warning : Theme.allowed,
                   help: "Lookups answered (by a server, or by GuardDog for a name on a blocklist) of all since the proxy started"),
            Figure(title: "Average answer", value: DNSText.milliseconds(report.answeredMilliseconds), symbol: "stopwatch.fill", palette: .blue,
                   tint: Theme.textPrimary, help: "How long answered lookups took, on average, since the proxy started"),
            Figure(title: "Last lookup", value: DNSText.ago(report.lastLookupAt, now: now), symbol: "clock.fill", palette: .violet,
                   tint: Theme.textPrimary, help: report.lastLookupAt.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "No lookups yet"),
            Figure(title: "Blocked", value: report.blocked.formatted(), symbol: "hand.raised.fill", palette: report.blocked > 0 ? .coral : .slate,
                   tint: report.blocked > 0 ? Theme.denied : Theme.textPrimary),
        ]
        if report.fellBack > 0 {
            figures.append(Figure(title: "Fell back", value: report.fellBack.formatted(), symbol: "arrow.uturn.backward", palette: .amber,
                                  tint: Theme.warning, help: "Sent to the network’s own servers because the chosen ones didn’t answer"))
        }
        return figures
    }
}

/// One server's figures: what it is, its status, how often it answered and how fast, and its last lookup; while it's
/// failing, why. Its tip holds the rest: how often a lookup found its connection open, and its connection as last made.
struct DNSServerCard: View {
    let title: String
    /// Which choice it is, and who runs it where: "First choice · Quad9 Foundation · Switzerland".
    let subtitle: String?
    /// More about it, for its tip: keys pinned, signing in.
    let notes: [String]
    let encrypted: Bool
    let health: DNSServerHealth
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    /// One of the chosen servers.
    init(chosen server: DNSStatusReport.Server, choice: Int, entry: DNSCatalogEntry?) {
        title = server.server.title
        subtitle = ([choice == 0 ? "First choice" : "Second choice"] + (entry.map { ["\($0.operator) · \($0.jurisdiction.name)"] } ?? []))
            .joined(separator: " · ")
        var notes: [String] = []
        if !server.server.pins.isEmpty { notes.append(server.server.pins.count == 1 ? "1 key pinned" : "\(server.server.pins.count) keys pinned") }
        if server.server.signsIn { notes.append("Signs in as \(server.server.username ?? "")") }
        self.notes = notes
        encrypted = server.server.transport.isEncrypted
        health = server.health
    }

    /// A server asked unencrypted: one of the network's, a VPN's, or an exception's own.
    init(plain server: DNSStatusReport.PlainServer) {
        title = server.title
        subtitle = nil
        notes = []
        encrypted = false
        health = server.health
    }

    var body: some View {
        // Once a second, so "3 s ago" stays true.
        TimelineView(.periodic(from: .now, by: 1)) { context in card(now: context.date) }
    }

    private var primary: Color { isOnBackdrop ? Theme.onBackdrop : Theme.textPrimary }
    private var secondary: Color { isOnBackdrop ? Theme.onBackdropSecondary : Theme.textSecondary }

    private func card(now: Date) -> some View {
        let status = health.status(at: now)
        let failing = health.consecutiveFailures > 0
        return VStack(alignment: .leading, spacing: isOnBackdrop ? 10 : 5) {
            HStack(spacing: 8) {
                lock
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(isOnBackdrop ? .system(size: 14, weight: .semibold, design: .rounded) : .gd(12.5, .semibold))
                        .foregroundStyle(primary).lineLimit(1).truncationMode(.middle)
                    if let subtitle {
                        Text(subtitle).font(.gd(11)).foregroundStyle(secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                light(status)
                    .fixedSize()
            }
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                figure("Answered", DNSText.percent(health.successRate))
                figure("Average", DNSText.milliseconds(health.averageMilliseconds))
                figure("Last lookup", DNSText.ago(health.lastLookupAt, now: now))
                if failing { figure("Failed in a row", health.consecutiveFailures.formatted()) }
                Spacer(minLength: 0)
            }
            if failing, let failure = health.lastFailure {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(isOnBackdrop ? Theme.onBackdropCaution : Theme.warning)
                        .accessibilityHidden(true)
                    Text(failure).font(.gd(11)).foregroundStyle(primary).lineLimit(2).truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(isOnBackdrop ? 14 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(DNSCardGround(onBackdrop: isOnBackdrop, outline: outline(status)))
        .help(help(now: now))
        .accessibilityElement(children: .combine)
    }

    /// The lock: a tile on a backdrop, a symbol on a panel. Said, as it's only a picture.
    @ViewBuilder private var lock: some View {
        let symbol = encrypted ? "lock.fill" : "lock.open.fill"
        let spoken = encrypted ? "Encrypted" : "Unencrypted"
        if isOnBackdrop {
            Color.clear.frame(width: 28, height: 28)
                .overlay { IconTile(symbol: symbol, palette: encrypted ? .green : .amber, size: 28) }
                .accessibilityElement()
                .accessibilityLabel(spoken)
        } else {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(encrypted ? Theme.allowed : Theme.warning)
                .accessibilityLabel(spoken)
        }
    }

    @ViewBuilder private func light(_ status: DNSServerStatus) -> some View {
        if isOnBackdrop {
            StatusCapsule(title: status.title, color: DNSBackdropLight.color(status))
        } else {
            HStack(spacing: 4) {
                ColorDot(color: DNSText.color(status), size: 7)
                Text(status.title).font(.gd(10.5, .medium)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(isOnBackdrop ? .system(size: 15, weight: .semibold, design: .rounded).monospacedDigit() : .gd(12, .semibold).monospacedDigit())
                .foregroundStyle(primary)
                .lineLimit(1)
            Text(label).font(.gd(10.5)).foregroundStyle(secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// A server that's failing or set aside says so around its card (3:1 or better on a backdrop).
    private func outline(_ status: DNSServerStatus) -> Color? {
        switch status {
        case .setAside: isOnBackdrop ? Theme.onBackdropAlarm : Theme.danger
        case .failing: isOnBackdrop ? Theme.onBackdropCaution : Theme.warning
        default: nil
        }
    }

    /// The rest, for its tip: what's noted about it, how often it reused its connection, its last failure, and the
    /// connection.
    private func help(now: Date) -> String {
        var lines = notes
        if health.lookups > 0 { lines.append("Answered \(DNSText.percent(health.successRate)) of \(health.lookups.formatted()) lookups") }
        if let reuse = health.reuseRate { lines.append("Sent on a connection already open: \(DNSText.percent(reuse))") }
        if let failure = health.lastFailure, let at = health.lastFailureAt {
            lines.append("Last failed \(at.formatted(date: .abbreviated, time: .standard)): \(failure)")
        }
        if let connection = health.connection { lines.append(Self.describe(connection, long: true, now: now)) }
        return lines.joined(separator: "\n")
    }

    /// "192.168.1.20:52114 → 9.9.9.9:443 · HTTP/2 · TLS 1.3 · connected 2 min ago"
    static func describe(_ connection: DNSConnectionDetails, long: Bool = false, now: Date = Date()) -> String {
        var parts: [String] = []
        switch (connection.local, connection.remote) {
        case let (local?, remote?): parts.append("\(local) → \(remote)")
        case let (nil, remote?): parts.append("To \(remote)")
        case let (local?, nil): parts.append("From \(local)")
        case (nil, nil): break
        }
        if let http = connection.httpVersion { parts.append(http) }
        parts.append(connection.tlsVersion ?? "No encryption")
        if let at = connection.connectedAt {
            parts.append(long ? "connected \(at.formatted(date: .abbreviated, time: .standard))" : "connected \(DNSText.ago(at, now: now))")
        }
        return parts.joined(separator: " · ")
    }
}

/// A server card's ground: a translucent card on a backdrop, glass on a panel, ringed in its status's colour while it
/// fails or is set aside.
private struct DNSCardGround: ViewModifier {
    let onBackdrop: Bool
    let outline: Color?

    func body(content: Content) -> some View {
        let radius: CGFloat = onBackdrop ? 18 : 8
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if onBackdrop {
                content.backdropCard(radius: radius)
            } else {
                content.glassCard(cornerRadius: radius)
            }
        }
        .overlay {
            if let outline { shape.strokeBorder(outline, lineWidth: onBackdrop ? 1.5 : 1) }
        }
    }
}

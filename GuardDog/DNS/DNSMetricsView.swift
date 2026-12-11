import GuardDogKit
import SwiftUI

/// How GuardDog's DNS proxy is doing, in figures: the whole (the lookups answered of all, how often the second server
/// answered, how long answers take, the last lookup) and each server it asked, the chosen ones encrypted and those asked
/// unencrypted (the network's, a VPN's, an exception's own), with its status, rates, times, failures and connection. On
/// the DNS page, two cards to a row, and in Settings ▸ DNS's status popover, one.
struct DNSMetricsView: View {
    let report: DNSStatusReport
    var catalog: (DNSServer) -> DNSCatalogEntry? = { _ in nil }
    /// One card to a row, the tiles in two rows: for the popover.
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DNSOverviewTiles(report: report, compact: compact)
            if report.servers.isEmpty {
                Text(report.networkServers.isEmpty ? "No servers are chosen: lookups go to the network’s own DNS servers, unencrypted."
                                                   : "No servers are chosen: lookups go to the network’s own DNS servers (\(report.networkServers.joined(separator: ", "))), unencrypted.")
                    .font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            } else {
                cards(report.servers.enumerated().map { index, server in
                    AnyView(DNSServerCard(chosen: server, choice: index, entry: catalog(server.server)))
                })
            }
            if !report.plainServers.isEmpty {
                Text("Asked unencrypted").font(.gd(10.5, .semibold)).foregroundStyle(Theme.textSecondary).textCase(.uppercase)
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)
                cards(report.plainServers.map { AnyView(DNSServerCard(plain: $0)) })
            }
        }
    }

    private func cards(_ views: [AnyView]) -> some View {
        let columns = compact ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 8, alignment: .top), GridItem(.flexible(), alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(Array(views.enumerated()), id: \.offset) { _, view in view }
        }
    }
}

/// The whole, in tiles: the share answered, the average answer, the second server's share, the last lookup, the lookups
/// blocked and those sent to the network's servers because the chosen ones didn't answer.
struct DNSOverviewTiles: View {
    let report: DNSStatusReport
    var compact = false

    var body: some View {
        let tiles = [
            AnyView(StatTile(title: report.lookups == 0 ? "Answered" : "Answered, of \(report.lookups.formatted())", value: DNSText.percent(report.successRate),
                             tint: (report.successRate ?? 1) < 0.9 ? Theme.warning : Theme.allowed)
                .help("Lookups answered (by a server, or by GuardDog for a name on a blocklist) of all since the proxy started")),
            AnyView(StatTile(title: "Average answer", value: DNSText.milliseconds(report.answeredMilliseconds), tint: Theme.textPrimary)
                .help("How long answered lookups took, on average, since the proxy started")),
            AnyView(StatTile(title: "By second server", value: report.servers.count < 2 ? "–" : DNSText.percent(report.secondaryShare),
                             tint: (report.secondaryShare ?? 0) > 0.5 ? Theme.warning : Theme.textPrimary)
                .help("Of the chosen servers’ answers, the share the second one gave: it’s asked when the first is slow or failing")),
            AnyView(TimelineView(.periodic(from: .now, by: 1)) { context in
                StatTile(title: "Last lookup", value: DNSText.ago(report.lastLookupAt, now: context.date), tint: Theme.textPrimary)
            }
            .help(report.lastLookupAt.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "No lookups yet")),
            AnyView(StatTile(title: "Blocked", value: report.blocked.formatted(), tint: report.blocked > 0 ? Theme.denied : Theme.textPrimary)),
            AnyView(StatTile(title: "Fell back", value: report.fellBack.formatted(), tint: report.fellBack > 0 ? Theme.warning : Theme.textPrimary)
                .help("Sent to the network’s own servers because the chosen ones didn’t answer")),
        ]
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: compact ? 3 : 6), spacing: 8) {
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in tile }
        }
    }
}

/// One server's figures: what it is, its status, how often it answered and how fast, its last lookup, how often a lookup
/// found its connection open, its failures, and its connection as last made.
struct DNSServerCard: View {
    let title: String
    let subtitle: String?
    let badge: String?
    let transport: String
    let encrypted: Bool
    let health: DNSServerHealth

    /// One of the chosen servers.
    init(chosen server: DNSStatusReport.Server, choice: Int, entry: DNSCatalogEntry?) {
        title = server.server.title
        var notes: [String] = []
        if let entry { notes.append("\(entry.operator) · \(entry.jurisdiction.name)") }
        if !server.server.pins.isEmpty { notes.append(server.server.pins.count == 1 ? "1 key pinned" : "\(server.server.pins.count) keys pinned") }
        if server.server.signsIn { notes.append("Signs in as \(server.server.username ?? "")") }
        subtitle = notes.isEmpty ? nil : notes.joined(separator: " · ")
        badge = choice == 0 ? "First choice" : "Second choice"
        transport = server.server.transport.title
        encrypted = server.server.transport.isEncrypted
        health = server.health
    }

    /// A server asked unencrypted: one of the network's, a VPN's, or an exception's own.
    init(plain server: DNSStatusReport.PlainServer) {
        title = server.title
        subtitle = nil
        badge = nil
        transport = "Unencrypted DNS"
        encrypted = false
        health = server.health
    }

    var body: some View {
        // Once a second, so "3 s ago" stays true.
        TimelineView(.periodic(from: .now, by: 1)) { context in card(now: context.date) }
    }

    private func card(now: Date) -> some View {
        let status = health.status(at: now)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: encrypted ? "lock.fill" : "lock.open")
                    .font(.system(size: 11))
                    .foregroundStyle(encrypted ? Theme.allowed : Theme.warning)
                    .accessibilityLabel(encrypted ? "Encrypted" : "Unencrypted")
                Text(title).font(.gd(12.5, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let badge { Text(badge).font(.gd(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1) }
                HStack(spacing: 4) {
                    ColorDot(color: DNSText.color(status), size: 7)
                    Text(status.title).font(.gd(10.5, .medium)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            if let subtitle {
                Text(subtitle).font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.tail).help(subtitle)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                GridRow {
                    figure("Protocol", transport)
                    figure("Answered", health.lookups == 0 ? "–" : "\(DNSText.percent(health.successRate)) of \(health.lookups.formatted())",
                           tint: (health.successRate ?? 1) < 0.9 ? Theme.warning : Theme.textPrimary)
                }
                GridRow {
                    figure("Average", DNSText.milliseconds(health.averageMilliseconds))
                    figure("Last lookup", DNSText.ago(health.lastLookupAt, now: now))
                }
                GridRow {
                    figure("Reused", DNSText.percent(health.reuseRate))
                        .help("Lookups sent on a connection already open, of all sent to it")
                    figure("Failed in a row", health.consecutiveFailures.formatted(),
                           tint: health.consecutiveFailures > 0 ? Theme.warning : Theme.textPrimary)
                }
            }
            if let failure = health.lastFailure, let at = health.lastFailureAt {
                Text("Last failed \(DNSText.ago(at, now: now)): \(failure)")
                    .font(.gd(11)).foregroundStyle(health.consecutiveFailures > 0 ? Theme.warning : Theme.textTertiary)
                    .lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                    .help("\(at.formatted(date: .abbreviated, time: .standard)): \(failure)")
            }
            if let connection = health.connection {
                Text(Self.describe(connection, now: now))
                    .font(.gd(11)).foregroundStyle(Theme.textTertiary).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(Self.describe(connection, long: true))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 8)
        // A server that's failing or set aside says so around its card.
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(status == .setAside ? Theme.danger : status == .failing ? Theme.warning : .clear))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func figure(_ label: String, _ value: String, tint: Color = Theme.textPrimary) -> some View {
        Text(label).font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        Text(value).font(.gd(11).monospacedDigit()).foregroundStyle(tint).lineLimit(1).truncationMode(.tail)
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

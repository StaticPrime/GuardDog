import GuardDogKit
import SwiftUI

/// A card of the Statistics: a title (with a few words beside it, such as a legend), then what it shows.
struct StatisticsCard<Accessory: View, Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.gd(13, .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.gd(11))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                accessory
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.divider))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension StatisticsCard where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

/// What a chart's colors stand for, with each one's figure: "■ Sent 1.2 MB  ■ Received 30 MB".
struct StatisticsLegend: View {
    struct Entry: Identifiable {
        var color: Color
        var title: String
        var value: String
        var id: String { title }
    }

    let entries: [Entry]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(entries) { entry in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(entry.color).frame(width: 9, height: 9)
                    Text(entry.title).font(.gd(11)).foregroundStyle(Theme.textSecondary)
                    Text(entry.value).font(.gd(11, .semibold)).foregroundStyle(Theme.textPrimary).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - The busiest

/// What leads the row of one of the busiest: an app's icon, a country's flag, a symbol, or nothing.
enum RankedSymbol {
    case blank
    case app(ProcessIdentity)
    case flag(String)
    case symbol(String)
}

/// One of the busiest apps, domains, countries or towns: its name, its traffic, and a bar as long as its share of the
/// busiest one's, sent in orange and received in blue. A row that leads somewhere is a button.
struct RankedRow: View {
    let title: String
    var detail: String?
    var symbol: RankedSymbol = .blank
    let tally: TrafficStatistics.Tally
    let largest: UInt64
    /// Where a click goes, said for VoiceOver ("Shows its connections in Details").
    var hint: String?
    var action: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        if let action {
            Button(action: action) { row }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .pointingHand()
                .help(help + (hint.map { ". " + $0 + "." } ?? ""))
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityHint(hint ?? "")
        } else {
            // Words, so VoiceOver reads the value too: an element without a kind keeps none.
            row
                .help(help)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(title)
                .accessibilityValue(value)
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            switch symbol {
            case .blank: EmptyView()
            case let .app(identity):
                Image(nsImage: AppIcons.icon(for: identity)).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
            case let .flag(code):
                Text(Countries.flag(code)).font(.system(size: 13)).frame(width: 18).accessibilityHidden(true)
            case let .symbol(name):
                Image(systemName: name).font(.system(size: 12)).foregroundStyle(Theme.icon).frame(width: 16).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.gd(12)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                    if let detail {
                        Text(detail).font(.gd(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(ChartText.bytes(tally.total)).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                }
                ShareBar(parts: [(tally.sent, StatisticsPalette.sent), (tally.received, StatisticsPalette.received)], largest: Double(largest))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovered ? Theme.hover : .clear))
    }

    private var value: String {
        "\(ByteText.string(tally.total)): \(ByteText.string(tally.sent)) sent, \(ByteText.string(tally.received)) received, "
            + StatisticsText.connections(tally.connections)
    }

    private var help: String {
        "\(ByteText.string(tally.sent)) sent, \(ByteText.string(tally.received)) received, " + StatisticsText.connections(tally.connections)
            + (tally.denied > 0 ? " (\(tally.denied.formatted()) denied)" : "")
    }
}

/// A bar of parts, as long as their sum's share of `largest`, with a sliver of the card between the parts.
struct ShareBar: View {
    let parts: [(UInt64, Color)]
    let largest: Double

    var body: some View {
        GeometryReader { geometry in
            let shown = parts.filter { $0.0 > 0 }
            let total = Double(shown.reduce(0) { $0 + $1.0 })
            let length = largest > 0 ? geometry.size.width * min(1, total / largest) : 0
            let gaps = CGFloat(max(0, shown.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, part in
                    Capsule(style: .continuous)
                        .fill(part.1)
                        .frame(width: max(2, (length - gaps) * Double(part.0) / max(1, total)))
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// The rest of a list, together: "4 more, 1.2 MB".
struct OthersLine: View {
    let count: Int
    let bytes: UInt64

    var body: some View {
        if count > 0 {
            Text("\(count.formatted()) more, \(ByteText.string(bytes))")
                .font(.gd(11))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 6)
                .padding(.top, 2)
        }
    }
}

/// A quiet sentence where a list has nothing.
struct NothingLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.gd(11.5))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }
}

// MARK: - The cards of the busiest

/// The apps with the most traffic. A click shows the app's connections in Details.
struct TopAppsCard: View {
    let model: StatisticsModel
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Apps", subtitle: "By traffic") {
            VStack(alignment: .leading, spacing: 2) {
                if statistics.apps.top.isEmpty { NothingLine(text: "No app sent or received anything.") }
                ForEach(statistics.apps.top) { tally in
                    let identity = model.identities[tally.id]
                    RankedRow(title: model.name(of: tally.id), symbol: identity.map(RankedSymbol.app) ?? .blank, tally: tally,
                              largest: statistics.apps.largest, hint: "Shows its connections in Details") {
                        model.showApp(tally.id)
                    }
                }
                OthersLine(count: statistics.apps.othersCount, bytes: statistics.apps.others.total)
            }
        }
    }
}

/// The domains with the most traffic (example.co.uk for www.example.co.uk), and addresses known by no name.
struct TopDomainsCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Domains", subtitle: "By traffic") {
            VStack(alignment: .leading, spacing: 2) {
                if statistics.domains.top.isEmpty { NothingLine(text: "No domain sent or received anything.") }
                ForEach(statistics.domains.top) { tally in
                    RankedRow(title: tally.id, symbol: .symbol(IPAddress(tally.id) == nil ? "globe" : "number"), tally: tally,
                              largest: statistics.domains.largest)
                }
                OthersLine(count: statistics.domains.othersCount, bytes: statistics.domains.others.total)
            }
        }
    }
}

/// The countries with the most traffic, as the location database inside GuardDog has their addresses. A click shows the
/// country's places on the map.
struct TopCountriesCard: View {
    let model: StatisticsModel
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Countries", subtitle: "By traffic") {
            VStack(alignment: .leading, spacing: 2) {
                if statistics.countries.top.isEmpty { NothingLine(text: "No address on the internet was found in the location database.") }
                ForEach(statistics.countries.top) { tally in
                    RankedRow(title: Countries.name(tally.id), symbol: .flag(tally.id), tally: tally, largest: statistics.countries.largest,
                              hint: "Shows its places on the map") {
                        model.showCountry(tally.id)
                    }
                }
                OthersLine(count: statistics.countries.othersCount, bytes: statistics.countries.others.total)
            }
        }
    }
}

/// The towns and cities with the most traffic. A click shows the town on the map.
struct TopPlacesCard: View {
    let model: StatisticsModel
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Towns and Cities", subtitle: "By traffic") {
            VStack(alignment: .leading, spacing: 2) {
                if statistics.places.top.isEmpty {
                    NothingLine(text: statistics.countries.top.isEmpty ? "No address on the internet was found in the location database."
                                                                       : "No town or city is known for these addresses, only their countries.")
                }
                ForEach(statistics.places.top) { tally in
                    let location = statistics.locations[tally.id]
                    RankedRow(title: location?.place?.city ?? location?.title ?? tally.id, detail: location?.place?.region,
                              symbol: location?.country.map(RankedSymbol.flag) ?? .blank, tally: tally, largest: statistics.places.largest,
                              hint: "Shows it on the map") {
                        model.showPlace(tally.id)
                    }
                }
                OthersLine(count: statistics.places.othersCount, bytes: statistics.places.others.total)
            }
        }
    }
}

/// The ports and protocols outgoing connections reached most: https, DNS, QUIC…
struct TopServicesCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        let services = statistics.services
        StatisticsCard(title: "Ports and Protocols", subtitle: "Outgoing connections") {
            VStack(alignment: .leading, spacing: 2) {
                if services.top.isEmpty { NothingLine(text: "No outgoing connections.") }
                ForEach(services.top) { service in
                    ServiceRow(service: service, largest: services.largest)
                }
                if services.othersCount > 0 {
                    Text("\(services.othersCount.formatted()) more, " + StatisticsText.connections(services.othersConnections))
                        .font(.gd(11))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.top, 2)
                }
            }
        }
    }
}

/// A port and protocol: its name ("https"), the port ("TCP 443"), its connections and a bar as long as their share of
/// the busiest one's.
private struct ServiceRow: View {
    let service: TrafficStatistics.Service
    let largest: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(service.title).font(.gd(12)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                if let detail {
                    Text(detail).font(.code(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(service.connections.formatted()).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).monospacedDigit()
            }
            ShareBar(parts: [(UInt64(service.connections), StatisticsPalette.count)], largest: Double(largest))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .help((detail.map { "\(service.title) (\($0))" } ?? service.title) + ": " + StatisticsText.connections(service.connections))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(detail.map { "\(service.title), \($0)" } ?? service.title)
        .accessibilityValue(StatisticsText.connections(service.connections))
    }

    /// "TCP 443" beside a port's name, the protocol beside "Port 8000", nothing beside a protocol without ports.
    private var detail: String? {
        guard service.port != nil else { return nil }
        return service.name == nil ? service.transport.title : service.detail
    }
}

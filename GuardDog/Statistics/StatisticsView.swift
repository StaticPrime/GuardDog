import GuardDogKit
import SwiftUI

/// The Monitor's Statistics layout, on the connections' backdrop: for a time range ending now (the last hour to the
/// last 12 months, as far back as Settings keeps the history), the totals, the traffic and the connections over time,
/// the hours of the day the Mac is busiest, and the busiest apps, domains, countries, towns and ports. It follows the
/// app the Monitor is focused on and the search. A click on an app shows its connections in Details; on a country or a
/// town, its places on the map.
struct StatisticsView: View {
    let app: AppModel

    var body: some View {
        StatisticsDashboard(model: app.statistics)
            .onBackdrop()
    }
}

/// The range above, then the figures and the cards in a scrolling column: two cards to a row when there's room, else
/// one. A card with nothing to list isn't shown.
private struct StatisticsDashboard: View {
    @Bindable var model: StatisticsModel
    @State private var width: CGFloat = 900

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StatisticsBar(model: model, width: width)
            if let problem = model.problem {
                NoticeLine(text: "The history couldn’t be read: \(problem)")
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    @ViewBuilder
    private var content: some View {
        if let statistics = model.statistics, let shown = model.shown {
            if statistics.isEmpty {
                EmptyStateView(symbol: "chart.bar.xaxis", title: "No Connections", message: emptyMessage(shown))
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        cards(statistics)
                            .padding(.bottom, 14)
                    }
                    .scrollIndicators(.automatic)
                    #if DEBUG
                    // `-GDStatisticsScroll apps|domains|countries|places|ports|hours|connections`: a snapshot of the cards
                    // further down.
                    .task(id: model.loads) {
                        guard let card = UserDefaults.standard.string(forKey: "GDStatisticsScroll") else { return }
                        try? await Task.sleep(for: .milliseconds(300))
                        reader.scrollTo(card, anchor: .top)
                    }
                    #endif
                }
            }
        } else if model.problem == nil {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Loading the statistics")
        } else {
            Spacer(minLength: 0)
        }
    }

    private func emptyMessage(_ shown: StatisticsModel.Inputs) -> String {
        let time = shown.range.phrase
        if !shown.search.isEmpty { return "Nothing in \(time) matches “\(shown.search)”." }
        if let app = shown.app { return "\(model.name(of: app)) made no connections in \(time)." }
        return "No app made or took a connection in \(time)."
    }

    private var isWide: Bool { width >= 760 }

    private func cards(_ statistics: TrafficStatistics) -> some View {
        let lists = listCards(statistics)
        return VStack(alignment: .leading, spacing: 14) {
            FigureRow(cards: figures(statistics.figures), width: width)
            TrafficCard(statistics: statistics).id("traffic")
            ConnectionsCard(statistics: statistics).id("connections")
            if isWide {
                ForEach(Array(stride(from: 0, to: lists.count, by: 2)), id: \.self) { index in
                    HStack(alignment: .top, spacing: 14) {
                        lists[index]
                        if index + 1 < lists.count {
                            lists[index + 1]
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                    // Both cards of a row as tall as the taller.
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(Array(lists.enumerated()), id: \.offset) { $0.element }
            }
        }
    }

    /// The totals: data sent and received, and the connections and those denied.
    private func figures(_ figures: TrafficStatistics.Figures) -> [FigureCard] {
        [
            FigureCard(title: "Sent", value: ByteText.string(figures.sent), symbol: "arrow.up", palette: .orange),
            FigureCard(title: "Received", value: ByteText.string(figures.received), symbol: "arrow.down", palette: .blue),
            FigureCard(title: figures.connections == 1 ? "Connection" : "Connections", value: figures.connections.formatted(),
                       symbol: "point.3.connected.trianglepath.dotted", palette: .violet),
            FigureCard(title: "Denied", value: figures.denied.formatted(), symbol: "hand.raised.fill",
                       palette: figures.denied > 0 ? .coral : .slate),
        ]
    }

    /// The busiest, each on a card of its own, leaving out what has nothing to list.
    private func listCards(_ statistics: TrafficStatistics) -> [AnyView] {
        var cards: [AnyView] = []
        if !statistics.apps.top.isEmpty { cards.append(AnyView(TopAppsCard(model: model, statistics: statistics).id("apps"))) }
        if !statistics.domains.top.isEmpty { cards.append(AnyView(TopDomainsCard(statistics: statistics).id("domains"))) }
        if !statistics.countries.top.isEmpty { cards.append(AnyView(TopCountriesCard(model: model, statistics: statistics).id("countries"))) }
        if !statistics.places.top.isEmpty { cards.append(AnyView(TopPlacesCard(model: model, statistics: statistics).id("places"))) }
        if !statistics.services.top.isEmpty { cards.append(AnyView(TopServicesCard(statistics: statistics).id("ports"))) }
        if statistics.span.showsHoursOfDay, statistics.busiestHour != nil {
            cards.append(AnyView(HoursCard(statistics: statistics).id("hours")))
        }
        return cards
    }
}

/// The time range, as frosted segments, and whether another is on its way. When it started is in the range's tip.
private struct StatisticsBar: View {
    @Bindable var model: StatisticsModel
    let width: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            FrostedPicker(label: "Time range", selection: $model.range,
                          choices: model.ranges.map { .init(value: $0, title: $0.title, short: $0.shortTitle) },
                          short: width < 600)
                .help(model.statistics.map { "How far back the statistics look: " + StatisticsText.since($0.span).lowercasedFirst }
                    ?? "How far back the statistics look")
            if model.isChanging {
                ProgressView().controlSize(.small).accessibilityLabel("Loading")
            }
            Spacer(minLength: 0)
        }
    }
}

/// Data sent and received over the range, bar by bar.
private struct TrafficCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Traffic") {
            StatisticsLegend(entries: [
                .init(color: StatisticsPalette.sent, title: "Sent"),
                .init(color: StatisticsPalette.received, title: "Received"),
            ])
        } content: {
            TimeBarsChart(statistics: statistics, measure: .traffic, height: 170)
        }
    }
}

/// Connections allowed and denied over the range, bar by bar.
private struct ConnectionsCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Connections") {
            StatisticsLegend(entries: [
                .init(color: StatisticsPalette.allowed, title: "Allowed"),
                .init(color: StatisticsPalette.denied, title: "Denied"),
            ])
        } content: {
            TimeBarsChart(statistics: statistics, measure: .connections, height: 130)
        }
    }
}

/// An average day of the range, hour by hour: when the Mac is busiest.
private struct HoursCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Busiest Hours") {
            StatisticsCaption(text: "An average day")
        } content: {
            HoursOfDayChart(statistics: statistics, height: 140)
        }
    }
}

extension String {
    /// The string with its first letter small: "since 14:48".
    nonisolated var lowercasedFirst: String {
        prefix(1).lowercased() + dropFirst()
    }
}

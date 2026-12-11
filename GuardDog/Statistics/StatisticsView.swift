import GuardDogKit
import SwiftUI

/// The Monitor's Statistics layout: for a time range ending now (the last hour to the last 12 months, as far back as
/// Settings keeps the history), the totals, the traffic and the connections over time, the hours of the day the Mac is
/// busiest, and the busiest apps, domains, countries, towns and ports. It follows the app the Monitor is focused on and
/// the search. A click on an app shows its connections in Details; on a country or a town, its places on the map.
struct StatisticsView: View {
    let app: AppModel

    var body: some View {
        StatisticsDashboard(model: app.statistics)
    }
}

/// The range above, then the figures and the cards in a scrolling grid: two cards to a row when there's room, else one.
private struct StatisticsDashboard: View {
    @Bindable var model: StatisticsModel
    @State private var width: CGFloat = 900

    var body: some View {
        VStack(spacing: 0) {
            StatisticsBar(model: model, width: width)
            if let problem = model.problem {
                NoticeLine(text: "The history couldn’t be read: \(problem)")
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvasWash)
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
                            .padding(16)
                    }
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
        return VStack(alignment: .leading, spacing: 12) {
            FigureTiles(figures: statistics.figures, columns: width >= 980 ? 8 : width >= 470 ? 4 : 2)
            TrafficCard(statistics: statistics).id("traffic")
            ConnectionsCard(statistics: statistics).id("connections")
            if isWide {
                ForEach(Array(stride(from: 0, to: lists.count, by: 2)), id: \.self) { index in
                    HStack(alignment: .top, spacing: 12) {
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

    private func listCards(_ statistics: TrafficStatistics) -> [AnyView] {
        var cards = [
            AnyView(TopAppsCard(model: model, statistics: statistics).id("apps")),
            AnyView(TopDomainsCard(statistics: statistics).id("domains")),
            AnyView(TopCountriesCard(model: model, statistics: statistics).id("countries")),
            AnyView(TopPlacesCard(model: model, statistics: statistics).id("places")),
            AnyView(TopServicesCard(statistics: statistics).id("ports")),
        ]
        if statistics.span.showsHoursOfDay { cards.append(AnyView(HoursCard(statistics: statistics).id("hours"))) }
        return cards
    }
}

/// The time range, and when it started.
private struct StatisticsBar: View {
    @Bindable var model: StatisticsModel
    let width: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            picker
            Spacer(minLength: 8)
            if model.isChanging {
                ProgressView().controlSize(.small).accessibilityLabel("Loading")
            }
            if let span = model.statistics?.span, width >= 420 {
                Text(StatisticsText.since(span))
                    .font(.gd(11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Theme.barWash)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    /// Segments while they fit, else a menu.
    @ViewBuilder
    private var picker: some View {
        let picker = Picker("Time range", selection: $model.range) {
            ForEach(model.ranges, id: \.self) { range in
                Text(width >= 640 ? range.title : range.shortTitle).tag(range)
            }
        }
        .labelsHidden()
        .help("How far back the statistics look")
        if width >= 380 {
            picker.pickerStyle(.segmented).fixedSize()
        } else {
            picker.pickerStyle(.menu).fixedSize()
        }
    }
}

/// The totals: data sent and received, connections and those denied, and how many apps, hosts, countries and towns.
private struct FigureTiles: View {
    let figures: TrafficStatistics.Figures
    let columns: Int

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            StatTile(title: "Sent", value: ByteText.string(figures.sent), tint: Theme.accentText)
            StatTile(title: "Received", value: ByteText.string(figures.received), tint: Theme.shieldText)
            StatTile(title: figures.connections == 1 ? "Connection" : "Connections", value: figures.connections.formatted(), tint: Theme.textPrimary)
            StatTile(title: "Denied", value: figures.denied.formatted(), tint: figures.denied > 0 ? Theme.denied : Theme.textPrimary)
            StatTile(title: figures.apps == 1 ? "App" : "Apps", value: figures.apps.formatted(), tint: Theme.textPrimary)
            StatTile(title: figures.hosts == 1 ? "Host" : "Hosts", value: figures.hosts.formatted(), tint: Theme.textPrimary)
            StatTile(title: figures.countries == 1 ? "Country" : "Countries", value: figures.countries.formatted(), tint: Theme.textPrimary)
            StatTile(title: figures.places == 1 ? "Town or city" : "Towns and cities", value: figures.places.formatted(), tint: Theme.textPrimary)
        }
    }
}

/// Data sent and received over the range, bar by bar.
private struct TrafficCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Traffic", subtitle: subtitle) {
            StatisticsLegend(entries: [
                .init(color: StatisticsPalette.sent, title: "Sent", value: ByteText.string(statistics.figures.sent)),
                .init(color: StatisticsPalette.received, title: "Received", value: ByteText.string(statistics.figures.received)),
            ])
        } content: {
            TimeBarsChart(statistics: statistics, measure: .traffic, height: 170)
        }
    }

    private var subtitle: String {
        guard let busiest = statistics.busiestBar else { return "Nothing was sent or received." }
        return "Busiest: " + StatisticsText.barTitle(busiest.interval, range: statistics.span.range, now: statistics.span.now)
            + ", " + ByteText.string(busiest.counts.sent + busiest.counts.received)
    }
}

/// Connections allowed and denied over the range, bar by bar.
private struct ConnectionsCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        let figures = statistics.figures
        StatisticsCard(title: "Connections", subtitle: subtitle) {
            StatisticsLegend(entries: [
                .init(color: StatisticsPalette.allowed, title: "Allowed", value: max(0, figures.connections - figures.denied).formatted()),
                .init(color: StatisticsPalette.denied, title: "Denied", value: figures.denied.formatted()),
            ])
        } content: {
            TimeBarsChart(statistics: statistics, measure: .connections, height: 130)
        }
    }

    private var subtitle: String {
        let figures = statistics.figures
        guard figures.connections > 0 else { return "None were made." }
        guard figures.denied > 0 else { return "None were denied." }
        let share = Double(figures.denied) / Double(figures.connections)
        return "\(share.formatted(.percent.precision(.fractionLength(0...1)))) were denied."
    }
}

/// An average day of the range, hour by hour: when the Mac is busiest.
private struct HoursCard: View {
    let statistics: TrafficStatistics

    var body: some View {
        StatisticsCard(title: "Busiest Hours", subtitle: subtitle) {
            HoursOfDayChart(statistics: statistics, height: 140)
        }
    }

    private var subtitle: String {
        guard let busiest = statistics.busiestHour else { return "No traffic." }
        return "An average day with traffic. Busiest \(StatisticsText.hourTitle(busiest.hour))."
    }
}

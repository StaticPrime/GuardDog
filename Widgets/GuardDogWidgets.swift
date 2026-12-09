import AppIntents
import GuardDogKit
import SwiftUI
import WidgetKit

/// GuardDog's widgets, for the desktop and Notification Center, and on macOS 26 and later its Control Center controls.
@main
struct GuardDogWidgets: WidgetBundle {
    var body: some Widget {
        StatusWidget()
        TrafficWidget()
        DeniedWidget()
        DNSWidget()
        RecentlyDeniedWidget()
        if #available(macOS 26.0, *) {
            FilterSwitchControl()
            SilentModeControl()
        }
    }
}

/// Where a click on a widget opens GuardDog: `guarddog://` links, as GuardDog Helper's panel uses.
enum WidgetLinks {
    static let monitor = AppLink(destination: "monitor").url
    static let blocklists = AppLink(destination: "blocklists").url
    static let dns = AppLink(destination: "dns").url

    /// The Monitor, showing the last hour.
    static func lastHour(_ summary: ActivitySummary) -> URL {
        AppLink(destination: "monitor", range: DateInterval(start: summary.madeAt.addingTimeInterval(-3_600), end: summary.madeAt)).url
    }

    /// The latest denied connection, or the Monitor when there's none.
    static func latestDenial(_ summary: ActivitySummary) -> URL {
        guard let latest = summary.recentDenials.first else { return monitor }
        return denial(latest)
    }

    /// The Monitor, with the denied connection's host chosen, in the minute it was denied.
    static func denial(_ denial: ActivitySummary.Denial) -> URL {
        AppLink(destination: "monitor", range: DateInterval(start: denial.at.addingTimeInterval(-60), end: denial.at.addingTimeInterval(60)),
                app: denial.appKey, host: denial.hostID).url
    }
}

/// A widget's frame: its face, drawn from the entry's summary, or what to do when the filter can't be reached; GuardDog's
/// background; and where a click goes.
struct WidgetFrame<Face: View>: View {
    let entry: SummaryEntry
    let link: (ActivitySummary) -> URL
    @ViewBuilder let face: (ActivitySummary, WidgetFaceSize) -> Face
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let summary = entry.summary {
                face(summary, size)
                    .redacted(reason: entry.isPlaceholder ? .placeholder : [])
                    .widgetURL(link(summary))
            } else {
                WidgetUnreachableFace(size: size).widgetURL(WidgetLinks.monitor)
            }
        }
        .containerBackground(for: .widget) { WidgetPalette(scheme).surface }
    }

    private var size: WidgetFaceSize {
        switch family {
        case .systemSmall: .small
        case .systemMedium: .medium
        default: .large
        }
    }
}

// MARK: The widgets

/// The filter's switch and mode, with buttons that change them.
struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.pugglesoft.GuardDog.Widgets.Status", provider: SummaryProvider()) { entry in
            WidgetFrame(entry: entry, link: { _ in WidgetLinks.monitor }) { summary, size in
                WidgetStatusFace(summary: summary, size: size, now: entry.date, buttons: WidgetButtons(
                    filterSwitch: { on, label in AnyView(Button(intent: SwitchFilterIntent(on: on)) { label }.buttonStyle(.plain)) },
                    mode: { mode, label in AnyView(Button(intent: SetModeIntent(mode: mode)) { label }.buttonStyle(.plain)) }))
            }
        }
        .configurationDisplayName("Status")
        .description("Whether GuardDog’s network filter is on, and what it does with connections no rule covers. Turn it off or on, and change its mode.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// Data sent and received in the last day, how fast it goes now, and the last hour.
struct TrafficWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.pugglesoft.GuardDog.Widgets.Traffic", provider: SummaryProvider()) { entry in
            WidgetFrame(entry: entry, link: WidgetLinks.lastHour) { summary, size in
                WidgetTrafficFace(summary: summary, size: size)
            }
        }
        .configurationDisplayName("Traffic")
        .description("Data sent and received in the last 24 hours, how fast it’s going now, and the last hour.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

/// Connections denied in the last day, and those blocklists denied.
struct DeniedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.pugglesoft.GuardDog.Widgets.Denied", provider: SummaryProvider()) { entry in
            WidgetFrame(entry: entry, link: { _ in WidgetLinks.monitor }) { summary, size in
                WidgetDeniedFace(summary: summary, size: size)
            }
        }
        .configurationDisplayName("Denied & Blocked")
        .description("Connections GuardDog denied in the last 24 hours, and how many of them blocklists denied.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// Lookups GuardDog's DNS answered in the last day.
struct DNSWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.pugglesoft.GuardDog.Widgets.DNS", provider: SummaryProvider()) { entry in
            WidgetFrame(entry: entry, link: { _ in WidgetLinks.dns }) { summary, size in
                WidgetDNSFace(summary: summary, size: size)
            }
        }
        .configurationDisplayName("DNS")
        .description("Lookups GuardDog’s DNS answered in the last 24 hours, and how many it blocked.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// The last connections the filter denied.
struct RecentlyDeniedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.pugglesoft.GuardDog.Widgets.RecentlyDenied", provider: SummaryProvider()) { entry in
            WidgetFrame(entry: entry, link: WidgetLinks.latestDenial) { summary, size in
                WidgetRecentDeniedFace(summary: summary, size: size, link: size == .small ? nil : { denial in WidgetLinks.denial(denial) })
            }
        }
        .configurationDisplayName("Recently Denied")
        .description("The last connections GuardDog denied: the app, the server and when.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: Control Center

/// Control Center's switch for GuardDog's network filter.
@available(macOS 26.0, *)
struct FilterSwitchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pugglesoft.GuardDog.Widgets.FilterSwitch", provider: FilterSwitchValue()) { isOn in
            ControlWidgetToggle("GuardDog Filter", isOn: isOn, action: SetFilterIntent()) { on in
                Label(on ? "On" : "Off", systemImage: on ? "shield.lefthalf.filled" : "shield.slash")
            }
        }
        .displayName("GuardDog Filter")
        .description("Turns GuardDog’s network filter off, so every connection is allowed, or on again.")
    }
}

@available(macOS 26.0, *)
struct FilterSwitchValue: ControlValueProvider {
    var previewValue: Bool { true }

    func currentValue() async throws -> Bool {
        guard case let .settings(settings) = try await WidgetFilterClient.send(.settings) else { throw WidgetFilterError.unexpected }
        return settings.filterSwitch.isOn(at: Date())
    }
}

/// Control Center's switch between asking about connections no rule covers and deciding them silently.
@available(macOS 26.0, *)
struct SilentModeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pugglesoft.GuardDog.Widgets.SilentMode", provider: SilentModeValue()) { mode in
            ControlWidgetToggle("GuardDog Silent Mode", isOn: mode != .ask, action: SetSilentModeIntent()) { silent in
                Label(silent ? (mode == .denySilently ? "Denying" : "Allowing") : "Asking",
                      systemImage: silent ? "speaker.slash" : "questionmark.bubble")
            }
        }
        .displayName("GuardDog Silent Mode")
        .description("On, GuardDog decides connections no rule covers without asking, and lists them for review. Off, it asks.")
    }
}

@available(macOS 26.0, *)
struct SilentModeValue: ControlValueProvider {
    var previewValue: FilterMode { .ask }

    func currentValue() async throws -> FilterMode {
        guard case let .summary(summary) = try await WidgetFilterClient.send(.summary) else { throw WidgetFilterError.unexpected }
        return summary.mode
    }
}

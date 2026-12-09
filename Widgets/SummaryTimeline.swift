import Foundation
import GuardDogKit
import WidgetKit

/// What a widget shows at a time: the filter's summary, or nothing when the filter couldn't be reached.
struct SummaryEntry: TimelineEntry {
    let date: Date
    let summary: ActivitySummary?
    /// Made-up figures, drawn as placeholders while the real ones come.
    var isPlaceholder = false
}

/// Asks the filter for its summary every few minutes (sooner when the filter comes back on by itself), for every
/// GuardDog widget.
struct SummaryProvider: TimelineProvider {
    /// How often the widgets look again by themselves. GuardDog and its helper ask them to sooner when the switch, the
    /// mode or the profile changes, and a widget's own buttons do.
    static let refresh: TimeInterval = 5 * 60

    func placeholder(in context: Context) -> SummaryEntry {
        SummaryEntry(date: Date(), summary: .example(at: Date()), isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SummaryEntry) -> Void) {
        // The widget gallery shows made-up figures when the filter can't be reached, so it shows what the widget is for.
        let isPreview = context.isPreview
        Task {
            let entry = await Self.entry()
            completion(entry.summary == nil && isPreview ? SummaryEntry(date: entry.date, summary: .example(at: entry.date)) : entry)
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SummaryEntry>) -> Void) {
        Task {
            let entry = await Self.entry()
            var next = entry.date.addingTimeInterval(Self.refresh)
            // Off for a while: the widget looks again as the filter comes back on.
            if case let .offUntil(end)? = entry.summary?.filterSwitch, end > entry.date { next = min(next, end.addingTimeInterval(2)) }
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    static func entry() async -> SummaryEntry {
        let now = Date()
        guard case let .summary(summary)? = try? await WidgetFilterClient.send(.summary) else { return SummaryEntry(date: now, summary: nil) }
        return SummaryEntry(date: now, summary: summary)
    }
}

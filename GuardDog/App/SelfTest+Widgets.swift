#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

extension SelfTest {
    /// The widgets: the figures the filter (here the sample's) answers `.summary` with, the faces the widget extension
    /// draws from them, and the layout of GuardDog Helper's panel widgets.
    static func checkWidgets(_ app: AppModel) async {
        let state = app.state
        guard let summary = await widgetFigures(state) else {
            check("the filter answers with the widgets’ figures", false)
            return
        }
        let now = Date()
        check("the widgets’ figures are fresh", abs(summary.madeAt.timeIntervalSince(now)) < 10, "\(summary.madeAt)")
        let hour = summary.lastHour
        check("the last hour has a bar a minute, up to now",
              hour.count == ActivitySummary.hourSteps && zip(hour, hour.dropFirst()).allSatisfy { $1.start.timeIntervalSince($0.start) == 60 }
                  && hour.last.map { now.timeIntervalSince($0.start) < 120 } == true,
              "\(hour.count) bars, the last at \(String(describing: hour.last?.start))")
        check("the last day has the sample’s traffic", summary.connections > 0 && summary.sent > 0 && summary.received > 0,
              "\(summary.connections) connections, \(summary.sent) bytes sent, \(summary.received) received")
        check("the day’s denied connections include those blocklists denied", summary.denied > 0 && summary.blockedByBlocklists <= summary.denied,
              "\(summary.denied) denied, \(summary.blockedByBlocklists) by blocklists")
        let denials = summary.recentDenials
        check("the recently denied are the last few, newest first",
              !denials.isEmpty && denials.count <= ActivitySummary.recentLimit && zip(denials, denials.dropFirst()).allSatisfy { $0.at >= $1.at }
                  && denials.allSatisfy { now.timeIntervalSince($0.at) <= ActivitySummary.window + 10 && !$0.app.isEmpty && !$0.remote.isEmpty },
              denials.map { "\($0.app) → \($0.remote)" }.joined(separator: ", "))
        check("the figures say how the filter is set",
              summary.filterSwitch == state.settings.filterSwitch && summary.mode == state.mode && summary.profileName == state.activeProfile?.name
                  && summary.profileSetsMode == (state.activeProfile?.mode != nil) && summary.switchingLocked == state.settings.security.locksSwitching,
              "\(summary.mode), \(summary.profileName ?? "no profile")")
        if case let .dnsStatus(report)? = try? await state.ask(.dnsStatus) {
            check("the DNS figures are there while GuardDog’s DNS runs, and only then",
                  (summary.dnsLookups != nil) == report.isRunning && (summary.dnsBlocked != nil) == report.isRunning,
                  "running: \(report.isRunning), lookups: \(summary.dnsLookups.map(String.init) ?? "none")")
        } else {
            check("the filter answers with the DNS status", false)
        }
        // The rate is of the last ten seconds: the sample's traffic comes in bursts.
        var rated = summary
        for _ in 0..<8 where rated.sendRate + rated.receiveRate == 0 {
            try? await Task.sleep(for: .seconds(1))
            if let next = await widgetFigures(state) { rated = next }
        }
        check("the rate is of the traffic now", rated.sendRate >= 0 && rated.receiveRate >= 0 && rated.sendRate + rated.receiveRate > 0,
              "\(rated.sendRate) B/s sent, \(rated.receiveRate) B/s received")

        // A widget's button changes the switch or the mode: the next figures show it at once. On a sample filter of its own,
        // so the app's stays as it is.
        let link = SampleFilterLink(presenter: nil)
        _ = try? await link.connect(role: .app)
        if case let .settings(settings)? = try? await link.send(.settings) {
            var changed = settings
            changed.activeProfileID = nil
            changed.mode = settings.mode == .ask ? .denySilently : .ask
            changed.filterSwitch = .offUntil(Date().addingTimeInterval(3_600))
            _ = try? await link.send(.setSettings(changed))
            if case let .summary(after)? = try? await link.send(.summary) {
                check("a change of the switch or the mode shows in the next figures",
                      after.mode == changed.mode && after.filterSwitch == changed.filterSwitch && !after.isOn(at: Date()) && after.profileName == nil,
                      "\(after.mode), \(after.filterSwitch)")
            } else {
                check("a second sample filter answers with its figures", false)
            }
        } else {
            check("a second sample filter answers with its settings", false)
        }
        link.disconnect()

        checkWidgetFaces(summary, now: now)
        checkPanelWidgetLayout()
    }

    private static func widgetFigures(_ state: FilterState) async -> ActivitySummary? {
        guard case let .summary(summary)? = try? await state.ask(.summary) else { return nil }
        return summary
    }

    /// Every face draws, light and dark, in each size it comes in, with the sample's figures and with none at all.
    private static func checkWidgetFaces(_ summary: ActivitySummary, now: Date) {
        var drawn = 0
        var problems: [String] = []
        let empty = ActivitySummary(madeAt: now)
        for figures in [summary, empty] {
            for face in WidgetGallery.faces(figures, now: now).joined() {
                for scheme in [ColorScheme.light, .dark] {
                    let name = "\(face.name), \(face.size.rawValue), \(scheme == .dark ? "dark" : "light")"
                    guard let image = WidgetGallery.render(WidgetGallery.card(face, scheme: scheme)) else {
                        problems.append("\(name): didn’t draw")
                        continue
                    }
                    if image.width != Int(face.size.points.width * 2) || image.height != Int(face.size.points.height * 2) {
                        problems.append("\(name): \(image.width)×\(image.height)")
                    } else if WidgetGallery.colorCount(image) < 3 {
                        problems.append("\(name): blank")
                    } else {
                        drawn += 1
                    }
                }
            }
        }
        check("every widget’s face draws in each of its sizes, light and dark, with figures and without", problems.isEmpty && drawn > 0,
              problems.joined(separator: "; "))
    }

    /// GuardDog Helper's panel widgets: the layout people make in Edit Widgets is kept with the helper's preferences.
    private static func checkPanelWidgetLayout() {
        var preferences = HelperPreferences()
        check("the panel starts with the standard widgets", preferences.panelWidgets == .standard)
        var layout = PanelWidgetLayout.standard
        layout.add(.rateMeters, size: .wide)
        layout.remove(.blocked)
        layout.move(.rateMeters, by: -2)
        preferences.panelWidgets = layout
        let data = try? JSONEncoder().encode(preferences)
        let decoded = data.flatMap { try? JSONDecoder().decode(HelperPreferences.self, from: $0) }
        check("a changed panel layout is kept with the helper’s preferences", decoded?.panelWidgets == layout && decoded == preferences,
              decoded.map { $0.panelWidgets.widgets.map(\.kind.rawValue).joined(separator: ", ") } ?? "not decoded")
        // Preferences from before the panel widgets, or with a widget a later GuardDog added, still load.
        let older = #"{"panelWidgets":{"widgets":[{"kind":"denied","size":"small"},{"kind":"radar","size":"small"}]}}"#
        let tolerant = try? JSONDecoder().decode(HelperPreferences.self, from: Data(older.utf8))
        check("a layout with a widget this version doesn’t know keeps the rest", tolerant?.panelWidgets.widgets.map(\.kind) == [.denied],
              tolerant.map { "\($0.panelWidgets.widgets)" } ?? "not decoded")
        let none = try? JSONDecoder().decode(HelperPreferences.self, from: Data("{}".utf8))
        check("preferences without a layout get the standard widgets", none?.panelWidgets == .standard)
    }
}
#endif

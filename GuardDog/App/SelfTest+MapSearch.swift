#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// The search field over the Map view's list, against the sample filter. It's the Monitor's search, the one the toolbar's
/// field edits: typing in either narrows the list as it goes and shows in the other; Esc clears it, and ⌘F comes to it
/// while the Map view shows. Its direction and verdict menus set the Monitor's filters and narrow the list, and choosing
/// what's chosen again lets go. Its time menu sets the chart's page, ending now (Show All: the year), which the button
/// shows in a few letters and the chart under the list shows too, whichever of them changes it; and From Now. In the Map
/// view the list and the map cover just that time, live too (what was busy in it, or is open now), while Details still
/// lists every live connection. What's shown ends as it was.
extension SelfTest {
    static func checkMapSearch(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let kept = (layout: app.settings.monitorLayout, sidebar: monitor.sidebar, search: monitor.search, direction: monitor.direction,
                    verdict: monitor.verdict, grouping: monitor.grouping, page: monitor.page)
        monitor.sidebar = .allConnections
        monitor.search = ""
        monitor.direction = nil
        monitor.verdict = .all
        monitor.grouping = .app
        monitor.mapPlaces = []
        monitor.selection = nil
        monitor.showAll()
        monitor.showLast(.fiveMinutes)
        controller.showMapLayout(nil)

        let found = await waitFor(5) {
            controller.mapSearchBar.map { !$0.isHiddenOrHasHiddenAncestor } == true && mapPanel(controller).map { !$0.rows.isEmpty } == true
        }
        if found, let bar = controller.mapSearchBar, let panel = mapPanel(controller) {
            await checkSearchTyping(app, controller, bar, panel)
            await checkSearchMenus(app, bar, panel)
            await checkTimeMenu(app, bar, panel)
            await checkTimeNarrowing(app, controller, bar, panel)
        } else {
            check("the Map view’s panel shows its search field over its list", false)
        }

        controller.window?.makeFirstResponder(nil)
        monitor.showAll()
        app.settings.monitorLayout = kept.layout
        monitor.sidebar = kept.sidebar
        monitor.search = kept.search
        monitor.direction = kept.direction
        monitor.verdict = kept.verdict
        monitor.grouping = kept.grouping
        monitor.showLast(kept.page)
    }

    // MARK: The search

    private static func checkSearchTyping(_ app: AppModel, _ controller: MainWindowController, _ bar: MapSearchBar, _ panel: MapPanelController) async {
        let monitor = app.monitor
        guard let window = controller.window, let toolbarField = toolbarSearchField(controller) else {
            check("the window has the toolbar’s search field, beside the panel’s", false)
            return
        }
        let everything = hostRows(panel.rows).count
        check("the panel’s field is empty and says “Search”, and VoiceOver calls it Search",
              bar.field.stringValue.isEmpty && bar.field.placeholderAttributedString?.string == "Search" && bar.field.accessibilityLabel() == "Search")

        // Typing, as the keyboard types into the field's editor: the list narrows as it goes.
        window.makeFirstResponder(bar.field)
        type("www.example", into: window)
        check("typing in the panel’s field searches the Monitor", monitor.search == "www.example", monitor.search)
        check("…and narrows the panel’s list as it goes, to the hosts that match", await waitFor {
            let hosts = hostRows(panel.rows)
            return !hosts.isEmpty && hosts.count < everything && hosts.allSatisfy { $0.name.contains("www.example") }
        }, "\(hostRows(panel.rows).map(\.name)) of \(everything)")
        type(".com", into: window)
        let narrower = await waitFor { hostRows(panel.rows).allSatisfy { $0.name.contains("www.example.com") } }
        check("…each letter typed narrowing it again", monitor.search == "www.example.com" && narrower, monitor.search)
        check("…and the toolbar’s field shows the same search", await waitFor { toolbarField.stringValue == "www.example.com" }, toolbarField.stringValue)

        // The toolbar's field: the same search, which the panel's field shows.
        toolbarField.stringValue = "ads.example.net"
        controller.searchChanged(toolbarField)
        check("searching in the toolbar’s field shows in the panel’s, and narrows its list", await waitFor {
            bar.field.stringValue == "ads.example.net" && !hostRows(panel.rows).isEmpty
                && hostRows(panel.rows).allSatisfy { $0.name == "ads.example.net" }
        }, "\(bar.field.stringValue): \(hostRows(panel.rows).map(\.name))")

        // Esc: the search cleared, then (with nothing in it) the keyboard to the list.
        window.makeFirstResponder(bar.field)
        command(#selector(NSResponder.cancelOperation(_:)), in: window)
        check("Esc in the panel’s field clears the search, in both fields, and the list shows everything again", await waitFor {
            monitor.search.isEmpty && bar.field.stringValue.isEmpty && toolbarField.stringValue.isEmpty && hostRows(panel.rows).count >= everything
        }, "“\(monitor.search)”, \(hostRows(panel.rows).count) of \(everything)")
        check("…keeping the keyboard in the field", bar.field.isTyping)
        command(#selector(NSResponder.cancelOperation(_:)), in: window)
        check("…and Esc again gives the list the keyboard", window.firstResponder === panel.outlineView)
        window.makeFirstResponder(bar.field)
        command(#selector(NSResponder.moveDown(_:)), in: window)
        check("↓ in the field gives the list the keyboard too", window.firstResponder === panel.outlineView)

        // ⌘F: the panel's field while the Map view shows.
        window.makeFirstResponder(nil)
        controller.focusSearch(nil)
        check("⌘F in the Map view puts the keyboard in the panel’s field", bar.field.isTyping)
        controller.showDetailsLayout(nil)
        _ = await waitFor { bar.isHiddenOrHasHiddenAncestor }
        window.makeFirstResponder(nil)
        controller.focusSearch(nil)
        check("…and in Details, where the panel isn’t, not", !bar.field.isTyping)
        controller.showMapLayout(nil)
        _ = await waitFor { !bar.isHiddenOrHasHiddenAncestor }
        window.makeFirstResponder(nil)
    }

    // MARK: Direction and verdict

    private static func checkSearchMenus(_ app: AppModel, _ bar: MapSearchBar, _ panel: MapPanelController) async {
        let monitor = app.monitor
        guard let direction = bar.buttons[.direction], let verdict = bar.buttons[.verdict] else {
            check("the search field has its direction and verdict menus", false)
            return
        }
        let everything = hostRows(panel.rows).count
        check("the direction menu offers Both Ways, then Incoming and Outgoing, each with its icon, a checkmark on Both Ways",
              titles(bar.menu(for: .direction)) == ["Both Ways", "Incoming", "Outgoing"] && checked(bar.menu(for: .direction)) == ["Both Ways"]
                  && bar.menu(for: .direction).items.allSatisfy { $0.isSeparatorItem || $0.image != nil } && showsImages(bar.menu(for: .direction)),
              "\(titles(bar.menu(for: .direction)))")
        check("…its button names it for VoiceOver, a menu button, with what’s chosen: “Direction: Both Ways”, not filled",
              direction.accessibilityLabel() == "Direction" && direction.accessibilityRole() == .menuButton
                  && direction.accessibilityValue() as? String == "Both Ways" && direction.toolTip == "Direction: Both Ways" && !direction.isOn,
              direction.toolTip ?? "no tooltip")

        choose("Incoming", from: .direction, in: bar)
        check("choosing Incoming lists only connections other computers make", await waitFor {
            monitor.direction == .incoming && !hostRows(panel.rows).isEmpty && hostRows(panel.rows).allSatisfy { $0.direction == .incoming }
        }, "\(String(describing: monitor.direction))")
        check("…its button filled, saying “Direction: Incoming”, and the menu’s checkmark on Incoming",
              direction.isOn && direction.toolTip == "Direction: Incoming" && direction.accessibilityValue() as? String == "Incoming"
                  && checked(bar.menu(for: .direction)) == ["Incoming"], direction.toolTip ?? "no tooltip")
        choose("Incoming", from: .direction, in: bar)
        check("…and choosing Incoming again lists both ways again", await waitFor {
            monitor.direction == nil && !direction.isOn && hostRows(panel.rows).count >= everything
        })
        choose("Outgoing", from: .direction, in: bar)
        check("choosing Outgoing lists only connections this Mac makes", await waitFor {
            monitor.direction == .outgoing && !hostRows(panel.rows).isEmpty && hostRows(panel.rows).allSatisfy { $0.direction == .outgoing }
        })
        choose("Both Ways", from: .direction, in: bar)
        check("…and Both Ways lists them all again", await waitFor { monitor.direction == nil && !direction.isOn })

        check("the verdict menu offers Any Verdict, then Denied, Allowed and To Review, then Sound or Notification, each with its icon",
              titles(bar.menu(for: .verdict)) == ["Any Verdict", "Denied", "Allowed", "To Review", "Sound or Notification"]
                  && bar.menu(for: .verdict).items.filter(\.isSeparatorItem).count == 2 && checked(bar.menu(for: .verdict)) == ["Any Verdict"]
                  && bar.menu(for: .verdict).items.allSatisfy { $0.isSeparatorItem || $0.image != nil } && showsImages(bar.menu(for: .verdict)),
              "\(titles(bar.menu(for: .verdict)))")
        choose("Denied", from: .verdict, in: bar)
        check("choosing Denied lists only what was denied, the button filled and saying “Verdict: Denied”", await waitFor {
            monitor.verdict == .denied && !hostRows(panel.rows).isEmpty && hostRows(panel.rows).allSatisfy { $0.verdicts.denied > 0 }
                && verdict.isOn && verdict.toolTip == "Verdict: Denied" && checked(bar.menu(for: .verdict)) == ["Denied"]
        }, verdict.toolTip ?? "no tooltip")
        choose("Denied", from: .verdict, in: bar)
        check("…and choosing Denied again shows every verdict", await waitFor { monitor.verdict == .all && !verdict.isOn && hostRows(panel.rows).count >= everything })
        choose("Allowed", from: .verdict, in: bar)
        check("choosing Allowed lists only what was allowed", await waitFor {
            monitor.verdict == .allowed && !hostRows(panel.rows).isEmpty && hostRows(panel.rows).allSatisfy { $0.verdicts.allowed > 0 }
                && hostRows(panel.rows).count < everything
        })
        choose("To Review", from: .verdict, in: bar)
        check("choosing To Review lists what rules to review decided, with its checkmark", await waitFor {
            monitor.verdict == .toReview && hostRows(panel.rows).count < everything && checked(bar.menu(for: .verdict)) == ["To Review"]
                && verdict.accessibilityValue() as? String == "To Review"
        })
        choose("Sound or Notification", from: .verdict, in: bar)
        check("choosing Sound or Notification lists what a sound or notification rule covered", await waitFor {
            monitor.verdict == .told && hostRows(panel.rows).count < everything && checked(bar.menu(for: .verdict)) == ["Sound or Notification"]
        })
        choose("Sound or Notification", from: .verdict, in: bar)
        check("…and choosing it again shows every verdict", await waitFor { monitor.verdict == .all && hostRows(panel.rows).count >= everything })
    }

    // MARK: Time

    private static func checkTimeMenu(_ app: AppModel, _ bar: MapSearchBar, _ panel: MapPanelController) async {
        let monitor = app.monitor
        guard let time = bar.buttons[.time] else {
            check("the search field has its time menu", false)
            return
        }
        check("the time menu offers Show All, the last 30 days to the last 2 minutes, then From Now (⌘K, with its icon)",
              titles(bar.menu(for: .time)) == ["Show All", "Last 30 Days", "Last Week", "Last 3 Days", "Last 24 Hours", "Last 5 Hours", "Last Hour",
                                               "Last 10 Minutes", "Last 5 Minutes", "Last 2 Minutes", "From Now"]
                  && bar.menu(for: .time).items.filter(\.isSeparatorItem).count == 2
                  && bar.menu(for: .time).items.last.map { $0.keyEquivalent == "k" && $0.keyEquivalentModifierMask == .command && $0.image != nil } == true
                  && showsImages(bar.menu(for: .time)),
              "\(titles(bar.menu(for: .time)))")
        check("…the chart’s 5 minutes checked, the button saying “5m”, not filled, and “Time: Last 5 minutes”",
              checked(bar.menu(for: .time)) == ["Last 5 Minutes"] && time.label == "5m" && time.title == "5m" && !time.isOn
                  && time.toolTip == "Time: Last 5 minutes" && time.accessibilityLabel() == "Time",
              "\(checked(bar.menu(for: .time))), \(time.label ?? "none")")

        // Each choice: the chart's page, ending now, and its letters.
        let choices: [(String, ChartPage, String)] = [("Last 30 Days", .month, "30d"), ("Last Week", .week, "1w"), ("Last 3 Days", .threeDays, "3d"),
                                                       ("Last 24 Hours", .day, "24h"), ("Last 5 Hours", .fiveHours, "5h"), ("Last Hour", .hour, "1h"),
                                                       ("Last 10 Minutes", .tenMinutes, "10m"), ("Last 5 Minutes", .fiveMinutes, "5m"),
                                                       ("Last 2 Minutes", .twoMinutes, "2m"), ("Show All", .year, "All")]
        var wrong: [String] = []
        for (title, page, label) in choices {
            choose(title, from: .time, in: bar)
            let shown = await waitFor {
                monitor.page == page && monitor.pageEnd == nil && monitor.chosenRange == nil && time.label == label && !time.isOn
                    && checked(bar.menu(for: .time)) == [title] && abs(monitor.timeRange.duration - page.duration) < 1
            }
            if !shown { wrong.append("\(title): \(monitor.page) \(time.label ?? "none")") }
        }
        check("each of the time menu’s choices shows that much time, up to now, in the list, the map and the chart, its letters on the button, not filled",
              wrong.isEmpty, wrong.joined(separator: ", "))
        check("…Show All the chart’s longest page, as long as the history keeps anything, the button not filled, “Time: Show All”",
              monitor.page == .year && !time.isOn && time.toolTip == "Time: Show All" && monitor.showsHistory)
        check("…which the list shows from the history", await waitFor(10) { !monitor.isLoadingHistory && !panel.rows.isEmpty })

        // The chart under the list changes the time: the menu and the button follow.
        monitor.zoom(in: true)
        check("zooming the chart in from Show All shows the last 30 days, and the menu and the button say so", await waitFor {
            monitor.page == .month && time.label == "30d" && checked(bar.menu(for: .time)) == ["Last 30 Days"]
        }, time.label ?? "none")
        monitor.pageBack()
        check("…paging back, a past page the menu doesn’t offer: “Past”, filled, nothing checked, the time in the tooltip", await waitFor {
            time.label == "Past" && checked(bar.menu(for: .time)).isEmpty && time.isOn
                && time.toolTip == "Time: " + MonitorChartPanel.describe(monitor.timeRange)
        }, time.label ?? "none")
        monitor.jumpToNow()
        if let last = monitor.chart.last {
            monitor.chosenRange = DateInterval(start: last.start, duration: monitor.chartStep)
            check("…a range dragged across the chart: “Range”, filled", await waitFor {
                time.label == "Range" && time.isOn && checked(bar.menu(for: .time)).isEmpty
            })
        }
        choose("Last 3 Days", from: .time, in: bar)
        check("choosing a time lets go of the range, and shows it ending now", await waitFor {
            monitor.chosenRange == nil && monitor.pageEnd == nil && monitor.page == .threeDays && time.label == "3d"
        })
        check("…its chart words “Last 3 days”, and zooming in or out from 3 days goes to a day or a week",
              MonitorChartPanel.shown(.threeDays, endingAt: nil) == "Last 3 days" && monitor.canZoomIn && monitor.canZoomOut)
        monitor.zoom(in: true)
        check("…a day", await waitFor { monitor.page == .day && time.label == "24h" })
        choose("Last 3 Days", from: .time, in: bar)
        monitor.zoom(in: false)
        check("…a week", await waitFor { monitor.page == .week && time.label == "1w" })

        // From Now.
        choose("From Now", from: .time, in: bar)
        check("choosing From Now lists only what happens from now on, live: “Now”, its checkmark, “Time: From Now, since …”", await waitFor {
            monitor.fromNow != nil && monitor.page.isLive && !monitor.showsHistory && time.label == "Now" && time.isOn
                && checked(bar.menu(for: .time)) == ["From Now"] && time.toolTip?.hasPrefix("Time: From Now, since ") == true
                && Set(panel.rows.flatMap(\.appKeys)) == Set(monitor.apps.map(\.id))
        }, time.label ?? "none")
        choose("From Now", from: .time, in: bar)
        check("…and choosing it again shows everything, the page it was on, not filled", await waitFor {
            monitor.fromNow == nil && time.label == monitor.page.shortTitle && !time.isOn && checked(bar.menu(for: .time)) == [MapTimeChoice.last(monitor.page).title]
        }, time.label ?? "none")
        monitor.toggleFromNow()
        check("From Now from the View menu (⌘K) shows in the button too", await waitFor { time.label == "Now" })
        choose("Last 10 Minutes", from: .time, in: bar)
        check("…and a time chosen ends it", await waitFor { monitor.fromNow == nil && monitor.page == .tenMinutes && time.label == "10m" })
        choose("Last 5 Minutes", from: .time, in: bar)
    }

    // MARK: The time, in the Map view

    /// The Map view lists only what was active in the time shown, even while it's live; Details doesn't. A host whose
    /// connection closed 8 minutes ago is made for it, and forgotten after.
    private static func checkTimeNarrowing(_ app: AppModel, _ controller: MainWindowController, _ bar: MapSearchBar, _ panel: MapPanelController) async {
        let monitor = app.monitor
        let view = (controller.content.mapSplit?.arrangedSubviews.first as? NSHostingView<MapConnectionsPanel>)?.rootView
        let id = UUID(), now = Date(), name = "older.example.org"
        let facts = FlowFacts(id: id, started: now.addingTimeInterval(-9 * 60), direction: .outgoing, transport: .tcp,
                              remote: NetworkEndpoint(address: "198.51.100.23", port: 443), local: nil, remoteHostname: name,
                              app: SampleTraffic.safari, via: nil, pid: 0)
        let ended = now.addingTimeInterval(-8 * 60)
        monitor.load([FlowRecord(facts: facts, traffic: FlowTraffic(id: id, received: 20_000, sent: 4_000, at: ended), closed: ended,
                                 verdict: FlowVerdict(.allowed, .rule, rule: nil))])
        func listed() -> Set<String> { Set(hostRows(panel.rows).map(\.id)) }
        func counted() -> Bool { view?.counts == "\(monitor.apps.count) \(monitor.apps.count == 1 ? "app" : "apps") · \(monitor.hosts.count) \(monitor.hosts.count == 1 ? "host" : "hosts")" }

        choose("Last Hour", from: .time, in: bar)
        let hour = await waitFor { monitor.narrowsLiveToTime && hostRows(panel.rows).contains { $0.name == name } }
        let hourHosts = listed()
        check("the Map view’s Last Hour lists a host busy 8 minutes ago", hour, "\(hourHosts.count) hosts")
        choose("Last 2 Minutes", from: .time, in: bar)
        check("…and Last 2 Minutes leaves it out, and every host not busy since, listing fewer, the map’s places too", await waitFor {
            let start = monitor.timeRange.start
            return !hostRows(panel.rows).contains { $0.name == name } && listed().count < hourHosts.count && !listed().isEmpty
                && hostRows(panel.rows).allSatisfy { $0.openConnections > 0 || $0.lastActivity >= start }
                && !monitor.mapHosts.contains { $0.name == name }
        }, "\(listed().count) of \(hourHosts.count)")
        check("…the header counting what’s left", counted() && monitor.hosts.count == listed().count, view?.counts ?? "no panel")
        choose("Last 10 Minutes", from: .time, in: bar)
        check("…Last 10 Minutes lists it again", await waitFor { hostRows(panel.rows).contains { $0.name == name } })

        // Details: every live connection, whatever the chart's page.
        choose("Last 2 Minutes", from: .time, in: bar)
        _ = await waitFor { !hostRows(panel.rows).contains { $0.name == name } }
        controller.showDetailsLayout(nil)
        check("Details, on the same 2 minutes, still lists every live connection, the older host too", await waitFor {
            !monitor.narrowsLiveToTime && monitor.page == .twoMinutes && monitor.hosts.contains { $0.name == name }
                && Set(monitor.hosts.map(\.id)).isSuperset(of: hourHosts)
        }, "\(monitor.hosts.count) hosts")
        controller.showMapLayout(nil)
        check("…and back in the Map view, only the 2 minutes again", await waitFor {
            monitor.narrowsLiveToTime && !hostRows(panel.rows).contains { $0.name == name } && !hostRows(panel.rows).isEmpty
        })
        monitor.forget(HistoryScope(hosts: [HostKey(facts)]))
        choose("Last 5 Minutes", from: .time, in: bar)
    }

    // MARK: Helpers

    /// The Map view's panel's list.
    private static func mapPanel(_ controller: MainWindowController) -> MapPanelController? {
        func find(_ view: NSView) -> MapPanelOutlineView? {
            if let outline = view as? MapPanelOutlineView { return outline }
            return view.subviews.lazy.compactMap(find).first
        }
        return controller.content.mapSplit?.arrangedSubviews.first.flatMap(find)?.delegate as? MapPanelController
    }

    /// The search field over the Map view's list, in the panel's view.
    static func searchBar(in view: NSView) -> MapSearchBar? {
        if let bar = view as? MapSearchBar { return bar }
        return view.subviews.lazy.compactMap(searchBar(in:)).first
    }

    /// Chooses an item of one of the search field's menus, as a click on it does.
    static func choose(_ title: String, from kind: MapSearchBar.Kind, in bar: MapSearchBar) {
        let menu = bar.menu(for: kind)
        let index = menu.indexOfItem(withTitle: title)
        guard index >= 0 else {
            check("the \(kind.name.lowercased()) menu has \(title)", false)
            return
        }
        menu.performActionForItem(at: index)
    }

    /// Every host the panel lists, under its apps (and under macOS's row).
    static func hostRows(_ rows: [MapPanelRow]) -> [HostSummary] {
        rows.flatMap { row in row.host.map { [$0] } ?? hostRows(row.children) }
    }

    /// Whether every item with an image shows it: from macOS 27, menus hide items' images unless asked.
    private static func showsImages(_ menu: NSMenu) -> Bool {
        guard #available(macOS 27, *) else { return true }
        return menu.items.allSatisfy { $0.image == nil || $0.preferredImageVisibility == .visible }
    }

    private static func titles(_ menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    private static func checked(_ menu: NSMenu) -> [String] {
        menu.items.filter { $0.state == .on }.map(\.title)
    }

    private static func toolbarSearchField(_ controller: MainWindowController) -> NSSearchField? {
        (controller.window?.toolbar?.items.first { $0.itemIdentifier == MainWindowController.ToolbarItem.search } as? NSSearchToolbarItem)?.searchField
    }

    /// Text typed where the keyboard is: into the field editor of the field that has it.
    private static func type(_ text: String, into window: NSWindow) {
        guard let editor = window.firstResponder as? NSTextView else {
            check("the keyboard is in a field, to type “\(text)”", false)
            return
        }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// A key's command (Esc, ↓) where the keyboard is, as the field editor sends it to the field's delegate.
    private static func command(_ selector: Selector, in window: NSWindow) {
        guard let editor = window.firstResponder as? NSTextView else {
            check("the keyboard is in a field, for \(selector)", false)
            return
        }
        editor.doCommand(by: selector)
    }
}
#endif

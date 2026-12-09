#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// The Monitor's layouts: Map (the first), Details and Statistics, chosen from the toolbar's View and the View menu; what
/// each shows, and the header over it; one chosen from a rules page, and the app focused on with its ✕; Show Log from the
/// other layouts, and no map under the Details list (it has a view of its own); switching keeping what's chosen, searched,
/// paged and open, and the views themselves; and the choice remembered. It runs before the other Monitor checks, while
/// the run is as it opened, and ends in Details with the log open.
extension SelfTest {
    static func checkLayouts(_ app: AppModel, _ controller: MainWindowController) async {
        let settings = app.settings
        let monitor = app.monitor
        let content = controller.content
        typealias W = MainWindowController

        // The sample's settings are emptied as it opens, so nothing chosen in an earlier run carries over.
        let first = DebugLaunchOptions.monitorLayout ?? .map
        check("a run starts in the \(first.title) layout", settings.monitorLayout == first, settings.monitorLayout.rawValue)
        let name = "GuardDog Layouts \(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: name) {
            let fresh = AppSettings(defaults: defaults, helperDefaults: defaults)
            check("with nothing chosen yet, the Monitor shows the Map layout, and the Details layout’s drawer the log",
                  fresh.monitorLayout == .map && fresh.drawer == .log, "\(fresh.monitorLayout), \(String(describing: fresh.drawer))")
            fresh.monitorLayout = .statistics
            check("a layout chosen is remembered for next time", AppSettings(defaults: defaults, helperDefaults: defaults).monitorLayout == .statistics)
            defaults.removePersistentDomain(forName: name)
        }
        guard await waitFor(10, { app.setup.state.isRunning && monitor.allApps.contains { $0.identity == SampleTraffic.safari } }),
              let safari = monitor.allApps.first(where: { $0.identity == SampleTraffic.safari }) else {
            check("the sample filter runs, with Safari listed, to switch layouts", false, "\(app.setup.state)")
            return
        }

        // Map: the panel and the map fill the column, with no header, chart or list; the sidebar and inspector stay.
        if first != .map { controller.showMapLayout(nil) }
        check("the Map layout shows the apps’ panel beside the map, and no chart, list or statistics",
              await waitFor { shows(.map, content) }, parts(content))
        let split = content.mapSplit
        let panel = split?.arrangedSubviews.first, map = split?.arrangedSubviews.last
        check("…the panel on the left, the map on the right",
              panel is NSHostingView<MapConnectionsPanel> && map is NSHostingView<WorldMapView> && (panel?.frame.maxX ?? 0) <= (map?.frame.minX ?? 0))
        // The header keeps the toolbar's height (the column's safe area) and adds nothing of its own over the map.
        let banner = UpdateController.shared.banner.visibleUpdate != nil
        let toolbarHeight = content.view.safeAreaInsets.top
        let headerHeight = content.header?.frame.height ?? -1
        check("…filling the column from the toolbar to the bottom, with no header above them",
              content.header?.rootView.title == nil
                  && (banner || (headerHeight <= toolbarHeight + 0.5 && abs((split?.frame.height ?? 0) + toolbarHeight - content.view.bounds.height) < 1)),
              "header \(headerHeight) under a toolbar of \(toolbarHeight), split \(split?.frame.height ?? -1) of \(content.view.bounds.height)")
        let sidebarItem = controller.split.splitViewItems.first
        check("…beside the sidebar and the inspector, neither hidden",
              await waitFor { sidebarItem?.isCollapsed == false && !controller.inspectorItem.isCollapsed },
              "sidebar \(sidebarItem?.isCollapsed == true ? "hidden" : "shown") at \(Int(sidebarItem?.viewController.view.frame.width ?? -1)), inspector "
                  + "\(controller.inspectorItem.isCollapsed ? "hidden" : "shown") at \(Int(controller.inspectorItem.viewController.view.frame.width)), "
                  + "window \(Int(controller.window?.frame.width ?? -1))")
        let panelWidth = panel?.frame.width ?? 0, mapWidth = map?.frame.width ?? 0
        check("…the panel \(Int(MonitorContentController.initialPanelWidth)) points wide at first, the map taking the rest of the window GuardDog opens with",
              abs(panelWidth - MonitorContentController.initialPanelWidth) <= 1 && mapWidth > panelWidth && mapWidth >= MonitorContentController.minimumMapWidth,
              "panel \(panelWidth), map \(mapWidth)")
        if let split, let panel, let map {
            split.setPosition(100, ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
            let narrowest = panel.frame.width
            split.setPosition(split.bounds.width, ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
            let widest = panel.frame.width, narrowestMap = map.frame.width
            split.setPosition(panelWidth, ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
            let widths = MonitorContentController.panelWidths
            check("the panel stays between \(Int(widths.lowerBound)) and \(Int(widths.upperBound)) points wide, and the map at least \(Int(MonitorContentController.minimumMapWidth))",
                  narrowest >= widths.lowerBound - 0.5 && widest <= widths.upperBound + 0.5 && narrowestMap >= MonitorContentController.minimumMapWidth - 0.5,
                  "panel \(narrowest)–\(widest), map \(narrowestMap)")
        }

        // The toolbar's View.
        let item = controller.window?.toolbar?.items.first { $0.itemIdentifier == W.ToolbarItem.layout }
        let control = item?.view as? NSSegmentedControl
        let layouts = MonitorLayout.allCases
        check("the toolbar’s View has a segment for each layout, with its symbol, its name and a tip with its shortcut",
              item?.label == "View" && control?.segmentCount == layouts.count && layouts.enumerated().allSatisfy { index, layout in
                  control?.image(forSegment: index)?.accessibilityDescription == layout.title
                      && control?.toolTip(forSegment: index) == "\(layout.title) (\(MenuBuilder.layoutShortcut(layout)))"
              })
        check("…with the layout shown chosen", control?.selectedSegment == layouts.firstIndex(of: .map) && control?.isEnabled == true)
        func click(_ layout: MonitorLayout) {
            guard let control, let index = layouts.firstIndex(of: layout) else { return }
            control.selectedSegment = index
            _ = control.sendAction(control.action, to: control.target)
        }
        click(.details)
        check("the toolbar’s View shows the Details layout: the chart, the list, and the log under it",
              await waitFor { shows(.details, content) && onScreen(content.drawerHost) && settings.drawer == .log && monitor.logVisible }, parts(content))
        check("…the drawer with room for the log, and the header over the chart",
              (content.drawerHost?.frame.height ?? 0) >= 140 && (content.header?.frame.height ?? 0) >= toolbarHeight + 30,
              "drawer \(content.drawerHost?.frame.height ?? -1), header \(content.header?.frame.height ?? -1)")
        let header = { content.header?.rootView }
        check("…the header saying what’s shown, and how much was sent and received",
              header()?.title == .shown("All Connections") && header()?.showsFigures == true,
              "\(String(describing: header()?.title)), figures \(header()?.showsFigures == true ? "shown" : "not shown")")
        click(.statistics)
        check("…and the Statistics layout: the statistics, with no chart, list or map", await waitFor { shows(.statistics, content) }, parts(content))
        check("…under a header saying what’s shown, without the Monitor’s figures (the statistics count for a time of their own)",
              header()?.title == .shown("All Connections") && header()?.showsFigures == false,
              "\(String(describing: header()?.title)), figures \(header()?.showsFigures == true ? "shown" : "not shown")")
        let stored = DebugLaunchOptions.sampleDefaults.string(forKey: "MonitorLayout")
        let reread = AppSettings(defaults: DebugLaunchOptions.sampleDefaults, helperDefaults: DebugLaunchOptions.sampleDefaults).monitorLayout
        check("…remembered in the app’s settings at once", reread == .statistics,
              "read \(reread.rawValue), stored \(stored ?? "nothing"), shown \(settings.monitorLayout.rawValue)")

        // The View menu.
        let view = NSApp.mainMenu?.items.first { $0.submenu?.title == "View" }?.submenu
        let menuItems = layouts.compactMap { layout in view?.items.first { $0.action == MenuBuilder.layoutAction(layout) } }
        check("View ▸ Map, Details and Statistics are there, ⌃⌘1, ⌃⌘2 and ⌃⌘3",
              menuItems.map(\.title) == ["Map", "Details", "Statistics"] && menuItems.map(\.keyEquivalent) == ["1", "2", "3"]
                  && menuItems.allSatisfy { $0.keyEquivalentModifierMask == [.command, .control] }, menuItems.map(\.title).joined(separator: ", "))
        check("…and the main window answers them", menuItems.allSatisfy { $0.action.map { W.instancesRespond(to: $0) } == true })
        func choose(_ layout: MonitorLayout) {
            guard let menuItem = menuItems.first(where: { $0.action == MenuBuilder.layoutAction(layout) }), let action = menuItem.action,
                  controller.validateMenuItem(menuItem) else { return }
            NSApp.sendAction(action, to: controller, from: menuItem)
        }
        func checkmarks() -> [NSControl.StateValue] { menuItems.map { _ = controller.validateMenuItem($0); return $0.state } }
        check("…the one shown checked", checkmarks() == [.off, .off, .on])
        choose(.map)
        check("View ▸ Map shows the Map layout again", await waitFor { shows(.map, content) }, parts(content))
        check("…checked, and chosen in the toolbar", checkmarks() == [.on, .off, .off] && control?.selectedSegment == 0)

        // From a rules page: back to the connections shown last, in the layout chosen.
        monitor.sidebar = .app(safari.id)
        _ = await waitFor { controller.lastConnections == .app(safari.id) }
        monitor.sidebar = .rules(.all)
        check("a rules page takes the layout’s place, with no layout checked or chosen",
              await waitFor { content.rulesHost != nil && onScreen(content.rulesHost) && shown(content).isEmpty }
                  && checkmarks() == [.off, .off, .off] && control?.selectedSegment == -1, parts(content))
        choose(.details)
        check("choosing a layout from a rules page shows the connections shown last (the app chosen) in that layout",
              await waitFor { monitor.sidebar == .app(safari.id) && shows(.details, content) }, "\(monitor.sidebar); \(parts(content))")
        // Focused on one app, the header names it, with ✕ to show every app.
        check("…its header naming the app focused on, with ✕ to show all apps", header()?.title == .app(safari.id),
              "\(String(describing: header()?.title))")
        header()?.showAllApps()
        check("…which shows all apps again", await waitFor { monitor.sidebar == .allConnections && header()?.title == .shown("All Connections") },
              "\(monitor.sidebar)")
        if monitor.sidebar != .allConnections { monitor.sidebar = .allConnections }
        _ = await waitFor { controller.lastConnections == .allConnections }
        monitor.sidebar = .dns
        _ = await waitFor { content.rulesHost != nil }
        click(.statistics)
        check("…or All Connections, from the toolbar’s View", await waitFor { monitor.sidebar == .allConnections && shows(.statistics, content) },
              "\(monitor.sidebar); \(parts(content))")

        // No map under the Details list: the map is a view of its own. Show Log away from Details: Details, with the log.
        check("View has no Show Map, and the filter bar no map: the map is a view of its own",
              view?.items.contains { $0.title == "Show Map" || $0.title == "Hide Map" } == false && !DrawerTab.allCases.contains { $0.title == "Map" })
        let logItem = view?.items.first { $0.action == #selector(W.toggleLog(_:)) }
        settings.drawer = nil
        choose(.map)
        _ = await waitFor { shows(.map, content) }
        _ = logItem.map(controller.validateMenuItem)
        check("over the map, View ▸ Show Log offers to show the log, out of sight", logItem?.title == "Show Log", logItem?.title ?? "none")
        controller.toggleLog(nil)
        check("Show Log from the Map layout shows Details with the log open",
              await waitFor { shows(.details, content) && settings.drawer == .log && monitor.logVisible && onScreen(content.drawerHost) }, parts(content))
        _ = logItem.map(controller.validateMenuItem)
        check("…where it says Hide Log", logItem?.title == "Hide Log", logItem?.title ?? "none")
        controller.toggleLog(nil)
        let closed = await waitFor { settings.drawer == nil && !monitor.logVisible && !onScreen(content.drawerHost) }
        choose(.statistics)
        _ = await waitFor { shows(.statistics, content) }
        controller.toggleLog(nil)
        let reopened = await waitFor { shows(.details, content) && settings.drawer == .log && monitor.logVisible && onScreen(content.drawerHost) }
        check("Hide Log closes it, and Show Log from the Statistics layout shows Details with it open again", closed && reopened, parts(content))

        // Switching keeps the row chosen, the search, the chart's page and the drawer, and makes no view again.
        monitor.search = "Safari"
        monitor.page = .hour
        settings.drawer = .log
        _ = await waitFor { monitor.node(for: .app(safari.id)) != nil }
        monitor.selection = .app(safari.id)
        let list = content.list
        let rowChosen = { (list.outlineView.item(atRow: list.outlineView.selectedRow) as? ConnectionListController.Row)?.node.scope == .app(safari.id) }
        _ = await waitFor { rowChosen() && monitor.logVisible }
        let views: [NSView?] = [content.mapSplit, content.statisticsHost, content.drawerHost, content.monitorTop]
        choose(.map)
        _ = await waitFor { shows(.map, content) }
        click(.statistics)
        _ = await waitFor { shows(.statistics, content) }
        choose(.details)
        _ = await waitFor { shows(.details, content) }
        check("switching layouts keeps the row chosen, the search, the chart’s page and the drawer",
              await waitFor { rowChosen() && monitor.logVisible } && monitor.selection == .app(safari.id) && monitor.search == "Safari"
                  && monitor.page == .hour && settings.drawer == .log,
              "\(String(describing: monitor.selection)), “\(monitor.search)”, \(monitor.page), \(String(describing: settings.drawer))")
        let kept: [NSView?] = [content.mapSplit, content.statisticsHost, content.drawerHost, content.monitorTop]
        check("…and keeps each layout’s views, made once", zip(views, kept).allSatisfy { $0 != nil && $0 === $1 })

        // As the run opened, but in Details: nothing chosen or searched, five minutes, the log open, and every row closed
        // (choosing Safari in the sidebar opened its row).
        monitor.selection = nil
        monitor.search = ""
        monitor.page = .fiveMinutes
        settings.drawer = .log
        _ = await waitFor { !monitor.showsHistory && monitor.logVisible }
        list.outlineView.collapseItem(nil, collapseChildren: true)
    }

    /// Shows a layout for checks that need its views (the list, the chart, the log and the drawer are Details'), and
    /// waits until it's on screen.
    static func showLayout(_ layout: MonitorLayout, _ app: AppModel, _ controller: MainWindowController) async {
        app.settings.monitorLayout = layout
        guard app.setup.state.isRunning, !app.monitor.sidebar.isRules else { return }
        if !(await waitFor { shows(layout, controller.content) }) {
            check("the \(layout.title) layout shows", false, parts(controller.content) + "; " + heights(controller.content))
        }
    }

    /// How tall the content column's parts are, for a failure's details.
    private static func heights(_ content: MonitorContentController) -> String {
        let parts: [(String, NSView?)] = [("header", content.header), ("chart", content.monitorTop), ("list", content.listSplit),
                                          ("column", content.view)]
        let sizes = parts.map { name, view in "\(name) \(view.map { Int($0.frame.height) }.map(String.init) ?? "none")" }
        let fitting = content.monitorTop.map { "chart wants \(Int($0.intrinsicContentSize.height))" } ?? ""
        return (sizes + [fitting]).joined(separator: ", ")
    }

    /// Whether a view is on screen: in the window, not hidden, with room.
    private static func onScreen(_ view: NSView?) -> Bool {
        guard let view, view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return false }
        return view.frame.width > 1 && view.frame.height > 1
    }

    /// The layouts' parts on screen (the header and the drawer apart). Laid out first: macOS lays out a window that other
    /// windows cover only once it shows again.
    private static func shown(_ content: MonitorContentController) -> Set<MonitorLayout> {
        content.view.layoutSubtreeIfNeeded()
        var shown: Set<MonitorLayout> = []
        if onScreen(content.mapSplit), content.mapSplit?.arrangedSubviews.count == 2, content.mapSplit?.arrangedSubviews.allSatisfy(onScreen) == true {
            shown.insert(.map)
        }
        if onScreen(content.monitorTop) || onScreen(content.listSplit) { shown.insert(.details) }
        if onScreen(content.statisticsHost) { shown.insert(.statistics) }
        return shown
    }

    /// Whether the content column shows a layout, all of it (Details: the chart and the list), and nothing of another.
    static func shows(_ layout: MonitorLayout, _ content: MonitorContentController) -> Bool {
        guard shown(content) == [layout], !onScreen(content.rulesHost) else { return false }
        return layout != .details || (onScreen(content.monitorTop) && onScreen(content.listSplit))
    }

    /// What the content column shows, for a failure's details.
    private static func parts(_ content: MonitorContentController) -> String {
        let parts: [(String, NSView?)] = [("header", content.header), ("chart", content.monitorTop), ("list", content.listSplit),
                                          ("drawer", content.drawerHost), ("panel and map", content.mapSplit), ("statistics", content.statisticsHost),
                                          ("rules", content.rulesHost)]
        let names = parts.filter { onScreen($0.1) }.map(\.0)
        return names.isEmpty ? "nothing shown" : "shown: " + names.joined(separator: ", ")
    }
}
#endif

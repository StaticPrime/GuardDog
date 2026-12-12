#if DEBUG
import AppKit
import GuardDogKit

extension SelfTest {
    /// The sidebar's two styles: the rail of icons GuardDog opens with, and the full sidebar the header's Sidebar button
    /// switches to and back from; View ▸ Hide Sidebar hides either, and the button brings it back. The rest of the
    /// self-test runs with the full sidebar, whose rows it looks at.
    static func checkSidebarStyles(_ app: AppModel, _ controller: MainWindowController) async {
        let item = controller.sidebarItem
        let sidebar = controller.sidebar
        let outline = sidebar.outlineView
        let width = { sidebar.view.frame.width }
        let rail = SidebarController.railWidth
        let nextLaunch = { AppSettings(defaults: DebugLaunchOptions.sampleDefaults, sharedDefaults: DebugLaunchOptions.sampleDefaults) }
        let cells = { (0..<outline.numberOfRows).compactMap { outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SidebarCell } }
        let row = { (kind: SidebarController.Node.Kind) in
            (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarController.Node)?.kind == kind }
        }

        // The rail.
        let railShown = await waitFor { abs(width() - rail) < 1 }
        check("the sidebar starts as the rail of icons, \(Int(rail)) points wide", app.settings.sidebarStyle == .minimized && sidebar.isMinimized && railShown,
              "\(app.settings.sidebarStyle), \(width()) wide")
        let railCells = cells()
        check("…on a panel below the window’s buttons, with no name over the rows",
              (sidebar.view as? PanelPane).map { $0.panel.frame.minY >= 0 && sidebar.view.bounds.height - $0.panel.frame.maxY >= WindowChromeMetrics.sidebarTop - 0.5 } == true)
        check("…the same rows as the full sidebar, its headings as lines, each row an icon alone, named in its tooltip and to VoiceOver",
              outline.numberOfRows == 14 && railCells.count == 12
                  && railCells.allSatisfy { $0.isCompact && $0.toolTip?.isEmpty == false && $0.accessibilityLabel()?.isEmpty == false },
              "\(outline.numberOfRows) rows, \(railCells.count) with icons")
        let reviewOnRail = row(.rules(.toReview)).flatMap { outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SidebarCell }
        check("…To Review’s tooltip names it, with its count", reviewOnRail?.toolTip?.hasPrefix("To Review") == true, reviewOnRail?.toolTip ?? "none")
        if let group = app.state.library.groups.first {
            app.monitor.sidebar = .group(group.id)
            let parentChosen = await waitFor { (outline.item(atRow: outline.selectedRow) as? SidebarController.Node)?.kind == .ruleGroups }
            check("…a rule group’s page chooses Rule Groups on the rail, and stays the group’s page",
                  parentChosen && app.monitor.sidebar == .group(group.id), "\(app.monitor.sidebar)")
            app.monitor.sidebar = .allConnections
        }
        let tip = { controller.sidebarButtonTip }
        check("…and the header’s Sidebar button offers to hide it", tip() == "Hide the Sidebar", tip())

        // The button's steps: hidden, the full sidebar, the rail, hidden again.
        controller.toggleSidebarStyle(nil)
        let hiddenByButton = await waitFor { item.isCollapsed && app.settings.sidebarHidden }
        check("the header’s Sidebar button hides the rail, as GuardDog opens next time too",
              hiddenByButton && app.settings.sidebarStyle == .minimized && nextLaunch().sidebarHidden)
        check("…then offers the full sidebar", tip() == "Show the Full Sidebar", tip())
        controller.split.toggleSidebar(nil)
        let railAgain = await waitFor { !item.isCollapsed && abs(width() - rail) < 1 }
        check("View ▸ Show Sidebar shows it again as it was: the rail", railAgain && sidebar.isMinimized, "\(width()) wide")
        controller.toggleSidebarStyle(nil)
        _ = await waitFor { item.isCollapsed }
        controller.toggleSidebarStyle(nil)
        let fullShown = await waitFor { !item.isCollapsed && abs(width() - SidebarController.initialWidth) < 1 }
        check("hidden, the button shows the full sidebar, \(Int(SidebarController.initialWidth)) points wide at first, with names",
              app.settings.sidebarStyle == .full && !sidebar.isMinimized && fullShown && cells().allSatisfy { !$0.isCompact },
              "\(width()) wide")
        check("…then offers only the icons", tip() == "Show Only the Sidebar’s Icons", tip())
        let review = row(.rules(.toReview)).flatMap { outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SidebarCell }
        check("…To Review’s row named with its count, the one count the sidebar shows", app.state.reviewCount == 0
                  || review?.accessibilityLabel() == "To Review, \(SidebarCell.count(app.state.reviewCount, "rule", "rules"))",
              review?.accessibilityLabel() ?? "none")
        let allRules = row(.rules(.all)).flatMap { outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SidebarCell }
        check("…and All Rules’ without one", allRules?.accessibilityLabel() == "All Rules", allRules?.accessibilityLabel() ?? "none")
        controller.split.splitView.setPosition(300, ofDividerAt: 0)
        controller.toggleSidebarStyle(nil)
        let backToRail = await waitFor { abs(width() - rail) < 1 && sidebar.isMinimized }
        controller.toggleSidebarStyle(nil)
        let hiddenAgain = await waitFor { item.isCollapsed }
        controller.toggleSidebarStyle(nil)
        let asWide = await waitFor { !item.isCollapsed && abs(width() - 300) < 1 }
        check("…then the rail, hidden, and the full sidebar again as wide as it was", backToRail && hiddenAgain && asWide, "\(width()) wide")
        let next = nextLaunch()
        check("…as GuardDog opens next time too", next.sidebarStyle == .full && next.sidebarWidth == 300 && !next.sidebarHidden,
              "\(next.sidebarStyle), \(next.sidebarWidth)")

        // Hidden from the menu, and shown again.
        controller.split.toggleSidebar(nil)
        let hidden = await waitFor { item.isCollapsed && app.settings.sidebarHidden }
        check("View ▸ Hide Sidebar hides it, as GuardDog opens next time too", hidden)
        controller.toggleSidebarStyle(nil)
        let shown = await waitFor { !item.isCollapsed && !app.settings.sidebarHidden && abs(width() - 300) < 1 }
        check("…and the header’s Sidebar button shows the full sidebar again as it was", shown && app.settings.sidebarStyle == .full, "\(width()) wide")

        // The rest of the self-test starts from the full sidebar's first width.
        controller.split.splitView.setPosition(SidebarController.initialWidth, ofDividerAt: 0)
        controller.split.splitView.layoutSubtreeIfNeeded()
    }

    /// The inspector: closed as GuardDog first opens, then open or closed as it was left. The rest of the self-test runs
    /// with it open.
    static func checkInspector(_ app: AppModel, _ controller: MainWindowController) async {
        let item = controller.inspectorItem
        let width = { item.viewController.view.frame.width }
        let nextLaunch = { AppSettings(defaults: DebugLaunchOptions.sampleDefaults, sharedDefaults: DebugLaunchOptions.sampleDefaults) }
        check("the inspector starts closed", item.isCollapsed && !app.settings.inspectorShown)
        controller.toggleInspector(nil)
        let opened = await waitFor { !item.isCollapsed && app.settings.inspectorShown && abs(width() - 300) < 1 }
        check("…the header’s Inspector button opens it, 300 points wide, and it’s open as GuardDog opens next time too",
              opened && nextLaunch().inspectorShown, "\(item.isCollapsed ? "closed" : "open"), \(width()) wide")
        controller.toggleInspector(nil)
        let closed = await waitFor { item.isCollapsed && !app.settings.inspectorShown }
        check("…and closes it, and it’s closed next time", closed && !nextLaunch().inspectorShown)
        controller.toggleInspector(nil)
        _ = await waitFor { !item.isCollapsed }
    }

    /// The header: what it holds on the connections (Allow and Deny only while what's chosen can be decided), on the
    /// rules' pages and on DNS; the page's title and backdrop; and its controls taking clicks in the title bar's band.
    static func checkHeader(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let sidebar = monitor.sidebar
        let chosen = monitor.selections
        defer {
            monitor.selections = chosen
            monitor.sidebar = sidebar
        }
        monitor.sidebar = .allConnections
        monitor.selections = []
        let connections = await waitFor { controller.headerItems == [.sidebar, .layout, .search, .inspector] }
        check("on the connections, with nothing chosen, the header has the Sidebar button, the View, the search and the Inspector button",
              connections, "\(controller.headerItems)")
        check("…under the title All Connections, on the Monitor’s backdrop",
              WindowHeaderView.title(app) == "All Connections" && controller.chrome.backdrop == .monitor,
              "\(WindowHeaderView.title(app) ?? "no title"), \(controller.chrome.backdrop)")
        var decidable: MonitorSelection?
        for summary in monitor.apps where decidable == nil {
            monitor.selections = [.app(summary.id)]
            if controller.canPerform(#selector(MainWindowController.allowSelection(_:))) { decidable = .app(summary.id) }
        }
        check("with a row chosen that can be decided, Allow and Deny are there, between the View and the search",
              decidable != nil && controller.headerItems == [.sidebar, .layout, .allow, .deny, .search, .inspector], "\(controller.headerItems)")
        monitor.selections = []

        monitor.sidebar = .rules(.toReview)
        check("on a rules page, New Rule, the search and the Inspector button, under its title, on its own backdrop", await waitFor {
            controller.headerItems == [.sidebar, .newRule, .search, .inspector] && controller.chrome.backdrop == .review
        } && WindowHeaderView.title(app) == "To Review", "\(controller.headerItems), \(controller.chrome.backdrop)")
        monitor.sidebar = .dns
        check("on DNS, the search and the Inspector button", await waitFor {
            controller.headerItems == [.sidebar, .search, .inspector] && controller.chrome.backdrop == .dns
        }, "\(controller.headerItems)")
        let backdrops: [(SidebarItem, Backdrop)] = [(.allConnections, .monitor), (.app("x"), .monitor), (.dns, .dns), (.rules(.all), .rules),
                                                    (.rules(.toReview), .review), (.rules(.temporary), .temporary),
                                                    (.rules(.recentChanges), .recentChanges), (.rules(.denied), .denied), (.cleanUp, .cleanUp),
                                                    (.groups, .groups), (.group(UUID()), .groups), (.blocklists, .blocklists),
                                                    (.blocklist(UUID()), .blocklists), (.profiles, .profiles), (.profile(UUID()), .profiles),
                                                    (.networks, .networks)]
        check("each page has its backdrop", backdrops.allSatisfy { $0.0.backdrop == $0.1 })

        // The Inspector button, at the header's end, in the band where the title bar was.
        monitor.sidebar = .allConnections
        guard let window = controller.window, let header = controller.content.windowHeader, let frame = window.contentView?.superview else {
            check("the window has its header", false)
            return
        }
        _ = await waitFor { controller.headerItems.contains(.layout) }
        frame.layoutSubtreeIfNeeded()
        let rect = header.convert(header.bounds, to: nil)
        let point = NSPoint(x: rect.maxX - WindowChromeMetrics.edge - 2 - 17, y: window.frame.height - 24)
        let hit = frame.hitTest(point)
        check("the header’s controls take clicks, even in the title bar’s band", hit?.isDescendant(of: header) == true,
              hit.map { "\(type(of: $0))" } ?? "nothing")
    }
}
#endif

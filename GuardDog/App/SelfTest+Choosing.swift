#if DEBUG
import AppKit
import GuardDogKit

extension SelfTest {
    /// Several rows chosen at once in Details: a click, ⌘-click adding a row and taking it away, ⇧-click choosing the rows
    /// between, none chosen showing everything; the Monitor and the list agreeing both ways and through reloads; the
    /// header's capsule and its ✕; the inspector's figures; Allow and Deny making a rule a row (none for a host whose app
    /// is chosen too); the context menu and ⌘C for all of them; and the statistics counting only what's chosen.
    static func checkChoosingSeveral(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let layout = app.settings.monitorLayout
        monitor.sidebar = .allConnections
        monitor.search = ""
        monitor.mapPlaces = []
        monitor.selections = []
        await showLayout(.details, app, controller)
        defer {
            monitor.selections = []
            app.settings.monitorLayout = layout
        }
        let outline = controller.content.list.outlineView
        check("the Details list lets several rows be chosen, or none", outline.allowsMultipleSelection && outline.allowsEmptySelection)
        outline.collapseItem(nil, collapseChildren: true)
        let scope = { (row: Int) in (outline.item(atRow: row) as? ConnectionListController.Row)?.node.scope }
        let appRows = { (0..<outline.numberOfRows).filter { scope($0)?.isSingleApp == true } }
        guard await waitFor(5, { appRows().count >= 3 }), let first = scope(appRows()[0]) else {
            check("…with three apps listed", false, "\(appRows().count)")
            return
        }
        let header = { MonitorHeader(monitor: monitor, setup: app.setup, settings: app.settings) }

        // Choosing a row, then adding one and taking it away (as ⌘-click does), then none.
        choose(outline, appRows()[0])
        let one = await waitFor { monitor.selections == [first] && monitor.selection == first }
        let third = scope(appRows()[2]) ?? first
        choose(outline, appRows()[2], adding: true)
        let two = await waitFor { monitor.selections.count == 2 && monitor.selection == nil }
        check("a row chosen, and another added as ⌘-click adds it: the Monitor has both, in the order chosen",
              one && two && monitor.selections == [first, third], "\(monitor.selections)")
        check("…and the header names them, with ✕", header().chosenText == "\(monitor.title(of: first)) and \(monitor.title(of: third))",
              header().chosenText ?? "none")
        outline.deselectRow(appRows()[2])
        let backToOne = await waitFor { monitor.selections == [first] }
        outline.deselectRow(appRows()[0])
        let none = await waitFor { monitor.selections.isEmpty && outline.selectedRowIndexes.isEmpty }
        check("a row taken away as ⌘-click takes it; the last one too, so none is chosen and everything shows",
              backToOne && none && header().chosenText == nil, "\(monitor.selections)")

        // The rows between (⇧-click).
        // (The apps' rows: macOS's row may sit between them, and chooses its programs.)
        outline.selectRowIndexes(IndexSet(appRows()[0...2]), byExtendingSelection: false)
        let between = await waitFor { monitor.selections.count == 3 }
        check("the rows between chosen, as ⇧-click chooses them: the Monitor has all three", between, "\(monitor.selections.count) chosen")

        // The Monitor to the list, and kept as the list reloads.
        let chosen = [appRows()[0], appRows()[2]].compactMap(scope)
        monitor.selections = chosen
        let shown = await waitFor { outline.selectedRowIndexes == IndexSet([appRows()[0], appRows()[2]]) }
        let revision = monitor.revision
        let kept = await waitFor { monitor.revision > revision + 1 }
            && outline.selectedRowIndexes.count == 2 && monitor.selections == chosen
        check("rows chosen in the Monitor are chosen in the list, and stay chosen as it reloads", shown && kept,
              "\(outline.selectedRowIndexes.count) chosen in the list")

        // A plain click on one of them chooses it alone at once, and it stays chosen past the time a double-click takes
        // (AppKit would choose a row only then, by its place in the list, which the traffic may have given another).
        plainClick(outline, row: appRows()[2])
        let alone = outline.selectedRowIndexes == IndexSet(integer: appRows()[2]) && monitor.selections == [chosen[1]]
        _ = await waitFor(NSEvent.doubleClickInterval + 0.3) { false }
        check("a click on one of the rows chosen chooses it alone, at once, and it stays chosen",
              alone && monitor.selections == [chosen[1]] && outline.selectedRowIndexes == IndexSet(integer: appRows()[2]),
              "\(monitor.selections)")
        monitor.selections = chosen
        _ = await waitFor { outline.selectedRowIndexes.count == 2 }

        // What the inspector adds up: the hosts of either row.
        let union = monitor.hosts(inAny: chosen)
        let each = chosen.map { monitor.hosts(in: $0) }
        check("the inspector’s figures add up the rows chosen",
              !union.isEmpty && union.count == each.reduce(0) { $0 + $1.count }
                  && union.reduce(0) { $0 + $1.sent } == each.joined().reduce(0) { $0 + $1.sent })

        // Allow and Deny: a rule a row; none for a host whose app is chosen too.
        let actions = app.actions
        if let appKey = chosen[0].app, let host = monitor.hosts.first(where: { $0.app == appKey }) {
            let withHost = actions.rules(for: [chosen[0], .host(app: appKey, host: host.id)], action: .deny, duration: nil)
            check("a host chosen with its app adds no rule of its own", withHost.count == 1, "\(withHost.count) rules")
        }
        check("Connection ▸ Deny is offered for the rows chosen", controller.canPerform(#selector(MainWindowController.denySelection(_:))))
        let before = Set(app.state.rules.map(\.id))
        controller.denySelection(nil)
        let made = { app.state.rules.filter { !before.contains($0.id) } }
        let both = await waitFor { made().count == 2 }
        check("…and denies both, a rule each", both && made().allSatisfy { $0.action == .deny && $0.origin == .monitor }, "\(made().count) rules")
        try? await app.state.delete(made().map(\.id))

        // The context menu and ⌘C act on them all.
        if let menu = outline.menu {
            menu.delegate?.menuNeedsUpdate?(menu)
            let titles = menu.items.map(\.title)
            check("the context menu acts on every row chosen",
                  titles.first == "2 Rows Chosen" && ["Allow", "Deny", "Copy Names", "Remove from List…"].allSatisfy(titles.contains)
                      && !titles.contains("Focus on This") && !titles.contains("New Rule…"), titles.joined(separator: ", "))
        }
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        controller.content.list.copy(nil)
        let copied = pasteboard.string(forType: .string)
        check("⌘C copies their names, a line each",
              copied == chosen.map { monitor.title(of: $0) }.joined(separator: "\n"), copied ?? "nothing")
        pasteboard.clearContents()
        if let saved { pasteboard.setString(saved, forType: .string) }

        // The statistics count only what's chosen, until none is.
        await showLayout(.statistics, app, controller)
        let model = app.statistics
        let apps = Set(chosen.compactMap(\.app))
        let narrowed = await waitFor(10) { model.shown?.chosen == chosen && model.statistics != nil && !model.isLoading }
        let counted = Set(model.statistics?.apps.top.map(\.id) ?? [])
        check("the statistics count only the rows chosen, and the header says which",
              narrowed && !counted.isEmpty && counted.isSubset(of: apps) && header().chosenText != nil,
              "\(counted.sorted()) of \(apps.sorted())")
        header().showEverything()
        let everything = await waitFor(10) { model.shown?.chosen == [] && model.statistics != nil && !model.isLoading }
        check("…and the header’s ✕ chooses none: everything counts again",
              everything && monitor.selections.isEmpty && (model.statistics?.figures.apps ?? 0) > apps.count,
              "\(model.statistics?.figures.apps ?? 0) apps")
    }

    /// Chooses a row of the list as a click does, or adds it to the rows chosen as ⌘-click does. (The list's own clicks
    /// are AppKit's; what's checked is that the Monitor follows them.)
    private static func choose(_ outline: NSOutlineView, _ row: Int, adding: Bool = false) {
        guard row >= 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: adding)
    }

    /// A plain click on a row, as the pointer makes it (its mouse-up waiting in the queue, for AppKit's tracking).
    private static func plainClick(_ outline: NSOutlineView, row: Int) {
        guard let window = outline.window, row >= 0 else { return }
        let rect = outline.rect(ofRow: row)
        let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: true)
        outline.mouseDown(with: down)
    }
}
#endif

#if DEBUG
import AppKit
import GuardDogKit

extension SelfTest {
    /// The Monitor's figures change every second. While the rows stay the same, the Details list and the sidebar update
    /// what their rows show in the cells already there, rather than making every row again: that kept GuardDog's main
    /// thread busy for nothing, a quarter of the time with real traffic.
    static func checkLiveUpdates(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let layout = app.settings.monitorLayout
        let meterStyle = app.settings.meterStyle
        monitor.sidebar = .allConnections
        monitor.search = ""
        await showLayout(.details, app, controller)
        defer {
            app.settings.meterStyle = meterStyle
            app.settings.monitorLayout = layout
        }
        let list = controller.content.list
        let outline = list.outlineView
        let sidebar = controller.sidebar.outlineView
        guard await waitFor(5, { outline.numberOfRows > 0 && sidebar.numberOfRows > 0 }) else {
            check("the Details list and the sidebar show rows", false)
            return
        }
        // Every row's cells, as themselves (made first, should the sidebar be hidden just now).
        let cells = { (view: NSOutlineView, make: Bool) -> [ObjectIdentifier] in
            (0..<view.numberOfRows).flatMap { row in
                (0..<view.numberOfColumns).compactMap { column in view.view(atColumn: column, row: row, makeIfNecessary: make).map(ObjectIdentifier.init) }
            }
        }
        let before = cells(outline, false), sidebarBefore = cells(sidebar, true)
        list.reload()
        controller.sidebar.reload()
        check("a reload with the same rows keeps every cell of the Details list, updating it where it is",
              !before.isEmpty && cells(outline, false) == before, "\(before.count) cells before, \(cells(outline, false).count) after")
        let sidebarAfter = cells(sidebar, false)
        check("…and of the sidebar", !sidebarBefore.isEmpty && sidebarAfter == sidebarBefore,
              "\(sidebarBefore.count) cells before, \(sidebarAfter.count) after, \(zip(sidebarBefore, sidebarAfter).filter { $0 != $1 }.count) changed")

        // A change the meters show: the same cells show it.
        let meters = { () -> [MeterCell] in
            let column = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(ConnectionListController.Column.meter.rawValue))
            guard column >= 0 else { return [] }
            return (0..<outline.numberOfRows).compactMap { outline.view(atColumn: column, row: $0, makeIfNecessary: false) as? MeterCell }
        }
        let shown = meters()
        let other: MeterStyle = meterStyle == .rate ? .total : .rate
        let word = other == .rate ? "Sending" : "Sent"
        app.settings.meterStyle = other
        let followed = await waitFor(3) { !shown.isEmpty && shown.allSatisfy { $0.toolTip?.hasPrefix(word) == true } }
        check("a change the meters show reaches the meters already there", followed && meters().map(ObjectIdentifier.init) == shown.map(ObjectIdentifier.init),
              shown.first?.toolTip ?? "no meters")
    }
}
#endif

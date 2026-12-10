#if DEBUG
import AppKit
import GuardDogKit

/// macOS's row, in the Details list and the Map view's panel, against the sample filter: macOS's own background programs
/// (software updates, name lookups, ssh, the VPN's tunnel) are listed under one macOS row, while the apps that come with
/// macOS (Mail, Terminal) stay apps of their own. The row sums its programs up and sorts among the apps; its control
/// shows their states together and acts on all of them, asking first before denying them; choosing it chooses them; it
/// stays open or closed, and chosen, as the lists reload; and a search that leaves none of them takes it away. The
/// rules and what's shown end as they were.
extension SelfTest {
    static func checkMacOSGroup(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor, state = app.state
        let kept = (layout: app.settings.monitorLayout, sidebar: monitor.sidebar, search: monitor.search, grouping: monitor.grouping,
                    order: monitor.order)
        monitor.sidebar = .allConnections
        monitor.search = ""
        monitor.grouping = .app
        monitor.mapPlaces = []
        monitor.selections = []
        let rulesBefore = state.rules
        let services = Set([SampleTraffic.softwareUpdate, SampleTraffic.mDNSResponder, SampleTraffic.sshd, SampleTraffic.vpnTunnel].map(\.key))
        let listed = await waitFor(20) {
            let keys = Set(monitor.apps.map(\.id))
            return services.isSubset(of: keys) && keys.contains(SampleTraffic.mail.key) && keys.contains(SampleTraffic.terminal.key)
        }
        if listed {
            await checkMacOSInDetails(app, controller, services)
            await checkMacOSInMapPanel(app, controller, services)
        } else {
            check("the sample lists macOS’s programs, Mail and Terminal, for macOS’s row", false, monitor.apps.map(\.identity.displayName).joined(separator: ", "))
        }

        // As it was: the rules made deleted, those they replaced back, and what's shown.
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        check("…and macOS’s rules are taken back", await putBack(rulesBefore, state))
        controller.window?.makeFirstResponder(nil)
        monitor.selections = []
        monitor.sidebar = kept.sidebar
        monitor.search = kept.search
        monitor.grouping = kept.grouping
        monitor.order = kept.order
        app.settings.monitorLayout = kept.layout
    }

    // MARK: Details

    private static func checkMacOSInDetails(_ app: AppModel, _ controller: MainWindowController, _ services: Set<String>) async {
        let monitor = app.monitor
        await showLayout(.details, app, controller)
        let list = controller.content.list
        let outline = list.outlineView
        typealias Row = ConnectionListController.Row
        let topRows = { (0..<outline.numberOfChildren(ofItem: nil)).compactMap { outline.child($0, ofItem: nil) as? Row } }
        let topApp = { (key: String) in topRows().contains { $0.node.scope == .app(key) } }
        outline.collapseItem(nil, collapseChildren: true)

        check("Details: macOS’s programs sit under one macOS row, while Mail and Terminal stay apps of their own", await waitFor {
            guard let macOS = list.macOSRow, macOS.parent == nil, topRows().contains(where: { $0 === macOS }) else { return false }
            return Set(macOS.children.compactMap(\.node.scope.app)) == services && macOS.children.allSatisfy { $0.parent === macOS }
                && topApp(SampleTraffic.mail.key) && topApp(SampleTraffic.terminal.key) && !services.contains(where: topApp)
        }, topRows().map(\.id).joined(separator: ", "))
        guard let macOS = list.macOSRow else { return }

        let node = macOS.node, children = macOS.children.map(\.node)
        check("…its figures are its programs’ together",
              node.sent == children.reduce(0) { $0 + $1.sent } && node.received == children.reduce(0) { $0 + $1.received }
                  && node.totalConnections == children.reduce(0) { $0 + $1.totalConnections }
                  && node.verdicts.allowed == children.reduce(0) { $0 + $1.verdicts.allowed }
                  && node.verdicts.denied == children.reduce(0) { $0 + $1.verdicts.denied })
        let index = outline.row(forItem: macOS)
        let nameColumn = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(ConnectionListController.Column.name.rawValue))
        let ruleColumn = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(ConnectionListController.Column.rule.rawValue))
        let nameCell = outline.view(atColumn: nameColumn, row: index, makeIfNecessary: true) as? NameCell
        let spoken = nameCell?.accessibilityLabel() ?? ""
        check("…VoiceOver calls it “macOS, \(services.count) programs”, with a Mac for its icon",
              spoken.hasPrefix("macOS, \(services.count) programs") && nameCell?.imageView?.image === MacOSRow.icon, spoken)
        let ruleCell = outline.view(atColumn: ruleColumn, row: index, makeIfNecessary: true) as? RuleStateCell
        let button = ruleCell?.subviews.compactMap { $0 as? NSButton }.first
        check("…and its rule button can allow or deny them", button?.isEnabled == true)

        // By name, it sorts as "macOS"; by traffic, by its programs' together.
        monitor.order = .name
        let byName = await waitFor {
            let names = topRows().map { row in row.node.isMacOS ? "macOS" : monitor.identity(row.node.scope.app ?? "")?.displayName ?? "" }
            return zip(names, names.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != .orderedDescending }
        }
        monitor.order = .traffic
        let byTraffic = await waitFor {
            let totals = topRows().map { $0.node.sent + $0.node.received }
            return zip(totals, totals.dropFirst()).allSatisfy { $0 >= $1 } && topRows().contains { $0.node.isMacOS }
        }
        check("…sorting among the apps: as “macOS” by name, by its programs’ traffic together by traffic", byName && byTraffic)
        monitor.order = .name

        // Open and closed, through reloads.
        outline.expandItem(list.macOSRow)
        var revision = monitor.revision
        monitor.refreshSoon(immediately: true)
        let open = await waitFor { monitor.revision > revision + 1 && list.macOSRow === macOS && outline.isItemExpanded(macOS) }
        outline.collapseItem(macOS)
        revision = monitor.revision
        monitor.refreshSoon(immediately: true)
        let closed = await waitFor { monitor.revision > revision + 1 && list.macOSRow === macOS && !outline.isItemExpanded(macOS) }
        check("…it stays open, and closed, as the list reloads", open && closed)

        // Choosing it chooses its programs; it stays chosen, and closed, through reloads.
        outline.selectRowIndexes(rowIndexes(outline, macOS), byExtendingSelection: false)
        let programs = Set(macOS.children.map(\.node.scope))
        let chose = await waitFor { Set(monitor.selections) == programs }
        revision = monitor.revision
        let stays = await waitFor {
            monitor.revision > revision + 1 && outline.selectedRowIndexes == rowIndexes(outline, macOS) && !outline.isItemExpanded(macOS)
        }
        check("…choosing it chooses its programs, for the map and the inspector, and it stays chosen as the list reloads",
              chose && stays && monitor.selectionsTitle == "macOS", "\(monitor.selections.count) chosen, \(monitor.selectionsTitle ?? "none")")

        // Its context menu: what can be done to all of its programs at once.
        let menu = outline.menu ?? NSMenu()
        menu.delegate?.menuNeedsUpdate?(menu)
        let titles = menu.items.map(\.title)
        check("…its context menu offers what suits several programs at once",
              titles.contains("Allow") && titles.contains("Deny") && titles.contains("Copy Names") && !titles.contains("New Rule…")
                  && !titles.contains("Focus on This") && !titles.contains("Show in Finder"), titles.joined(separator: ", "))
        await checkMacOSDecisionsInDetails(app, controller, services, menu: menu)

        // A program new to it while it's chosen is chosen with it.
        let sshd = MonitorSelection.app(SampleTraffic.sshd.key)
        monitor.search = "-app:sshd"
        _ = await waitFor { list.macOSRow?.children.count == services.count - 1 }
        outline.selectRowIndexes(rowIndexes(outline, list.macOSRow), byExtendingSelection: false)
        _ = await waitFor { monitor.selections.count == services.count - 1 }
        monitor.search = ""
        check("…and a program new to it while it’s chosen is chosen with it", await waitFor {
            list.macOSRow?.children.count == services.count && monitor.selections.contains(sshd)
                && outline.selectedRowIndexes == rowIndexes(outline, list.macOSRow)
        }, "\(monitor.selections.count) chosen")
        monitor.selections = []

        // A search that leaves none of macOS's programs takes the row away; one that leaves one keeps it, for that one.
        monitor.search = "app:Mail"
        let gone = await waitFor { list.macOSRow == nil && topRows().count == 1 }
        monitor.search = "app:softwareupdated"
        let one = await waitFor { list.macOSRow?.children.count == 1 }
        let oneSpoken = list.macOSRow.flatMap { row in
            (outline.view(atColumn: nameColumn, row: outline.row(forItem: row), makeIfNecessary: true) as? NameCell)?.accessibilityLabel()
        } ?? ""
        monitor.search = ""
        check("…a search that leaves none of macOS’s programs takes the row away, one that leaves one keeps it for that one",
              gone && one && oneSpoken.hasPrefix("macOS, 1 program"), oneSpoken)
        _ = await waitFor { list.macOSRow?.children.count == services.count }
        outline.collapseItem(nil, collapseChildren: true)
    }

    /// Allow and Deny for macOS's row, from Details' context menu and the Connection menu with it chosen: denying asks
    /// first, and each decides the programs its control in the Map view's panel does, never mDNSResponder, whose name
    /// lookups are always allowed. The rules are put back after each.
    private static func checkMacOSDecisionsInDetails(_ app: AppModel, _ controller: MainWindowController, _ services: Set<String>,
                                                     menu: NSMenu) async {
        let monitor = app.monitor, state = app.state
        let rules = state.rules
        let resolver = SampleTraffic.mDNSResponder.key
        let decided = Set(services.filter { $0 != resolver })
        let made = { (key: String, action: RuleAction, forever: Bool) in
            state.rules.contains { rule in
                rule.process.program?.identity.key == key && rule.action == action && rule.origin == .monitor && rule.remote == .any
                    && (rule.lifetime == .forever) == forever && !rules.contains { $0.id == rule.id }
            }
        }
        func confirm() async -> Bool {
            let asks = await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == MacOSRow.alertIdentifier }
            if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
            return asks
        }
        func newFor(_ key: String) -> Bool {
            state.rules.contains { rule in rule.process.program?.identity.key == key && !rules.contains { $0.id == rule.id } }
        }

        // Its context menu's Deny ▸ Forever.
        let deny = menu.items.first { $0.title == "Deny" }?.submenu
        if let deny, deny.indexOfItem(withTitle: "Forever") >= 0 { deny.performActionForItem(at: deny.indexOfItem(withTitle: "Forever")) }
        let menuAsks = await confirm()
        let menuDenied = await waitFor { decided.allSatisfy { made($0, .deny, true) } }
        try? await Task.sleep(for: .milliseconds(300))
        check("…denying it from Details asks first, then denies the programs its control in the Map view’s panel does, "
              + "and makes no rule for mDNSResponder, whose name lookups are always allowed",
              menuAsks && menuDenied && !newFor(resolver) && Set(monitor.macOSDecided(Array(services))) == decided,
              state.rules.filter { rule in !rules.contains { $0.id == rule.id } }.map(\.sentence).joined(separator: "; "))
        let back = await putBack(rules, state)

        // Connection ▸ Deny for 5 Minutes, and Allow, with it chosen.
        controller.denySelectionForAWhile(nil)
        let commandAsks = await confirm()
        let commandDenied = await waitFor { decided.allSatisfy { made($0, .deny, false) } }
        try? await Task.sleep(for: .milliseconds(300))
        let commandSpared = !newFor(resolver)
        let backAgain = await putBack(rules, state)
        controller.allowSelection(nil)
        let allowed = await waitFor { decided.allSatisfy { made($0, .allow, true) } }
        try? await Task.sleep(for: .milliseconds(300))
        check("…and so do Connection ▸ Deny for 5 Minutes and Allow with it chosen, sparing mDNSResponder too",
              back && backAgain && commandAsks && commandDenied && commandSpared && allowed && !newFor(resolver) && controller.window?.attachedSheet == nil,
              state.rules.filter { rule in !rules.contains { $0.id == rule.id } }.map(\.sentence).joined(separator: "; "))
        _ = await putBack(rules, state)
    }

    /// The rules as they were: those made since deleted, those they took the place of added again.
    private static func putBack(_ rules: [Rule], _ state: FilterState) async -> Bool {
        let made = state.rules.filter { rule in !rules.contains { $0.id == rule.id } }.map(\.id)
        let replaced = rules.filter { rule in !state.rules.contains { $0.id == rule.id } }
        if !made.isEmpty { try? await state.delete(made) }
        if !replaced.isEmpty { try? await state.add(replaced) }
        return await waitFor { Set(state.rules.map(\.id)) == Set(rules.map(\.id)) }
    }

    // MARK: The Map view's panel

    private static func checkMacOSInMapPanel(_ app: AppModel, _ controller: MainWindowController, _ services: Set<String>) async {
        let monitor = app.monitor, state = app.state
        controller.showMapLayout(nil)
        guard await waitFor(5, { macOSPanel(in: controller) != nil }), let panel = macOSPanel(in: controller) else {
            check("the Map view’s panel shows, for macOS’s row", false)
            return
        }
        let outline = panel.outlineView
        let topApp = { (key: String) in panel.rows.contains { $0.isApp && $0.appKey == key } }
        check("the Map view’s panel: macOS’s programs sit under one macOS row, while Mail and Terminal stay apps of their own", await waitFor {
            guard let macOS = panel.macOSRow, macOS.parent == nil, panel.rows.contains(where: { $0 === macOS }) else { return false }
            return Set(macOS.children.map(\.appKey)) == services && macOS.children.allSatisfy { $0.parent === macOS }
                && topApp(SampleTraffic.mail.key) && topApp(SampleTraffic.terminal.key) && !services.contains(where: topApp)
                && Set(panel.appRows.map(\.appKey)) == Set(monitor.apps.map(\.id))
        }, panel.rows.map(\.id).joined(separator: ", "))
        guard let macOS = panel.macOSRow, let cell = panel.cell(for: macOS) else { return }

        check("…its meter sums its programs’ traffic, and its control shows their states together",
              macOS.sent == macOS.children.reduce(0) { $0 + $1.sent } && macOS.received == macOS.children.reduce(0) { $0 + $1.received }
                  && macOS.toggle == RuleToggleState.combined(macOS.children.map(\.toggle)) && cell.toggle.toggleState == macOS.toggle,
              "\(macOS.toggle) from \(macOS.children.map(\.toggle))")
        let spoken = cell.accessibilityLabel() ?? ""
        check("…VoiceOver calls it “macOS, \(services.count) programs”, with a Mac for its icon, and says what its control does",
              spoken.hasPrefix("macOS, \(services.count) programs") && cell.imageView?.image === MacOSRow.icon
                  && cell.toggle.accessibilityLabel()?.contains("macOS’s") == true, "\(spoken); \(cell.toggle.accessibilityLabel() ?? "")")

        panel.options.order = .name
        let byName = await waitFor {
            let names = panel.rows.map { MapPanelText.name(of: $0, monitor: monitor) }
            return names.contains("macOS") && zip(names, names.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != .orderedDescending }
        }
        panel.options.order = .data
        let byData = await waitFor { zip(panel.rows, panel.rows.dropFirst()).allSatisfy { $0.sent + $0.received >= $1.sent + $1.received } }
        panel.options.order = .traffic
        let byTraffic = await waitFor {
            guard let macOS = panel.macOSRow else { return false }
            return macOS.lastActivity == macOS.children.map(\.lastActivity).max()
        }
        check("…sorting among the apps: as “macOS” by name, by its programs’ data together by amount of data, and by the latest of their traffic by traffic",
              byName && byData && byTraffic)

        // Open and closed, through reloads.
        panel.expand(macOS)
        var revision = monitor.revision
        monitor.refreshSoon(immediately: true)
        let open = await waitFor { monitor.revision > revision + 1 && panel.macOSRow === macOS && outline.isItemExpanded(macOS) }
        panel.expand(macOS, false)
        revision = monitor.revision
        monitor.refreshSoon(immediately: true)
        let closed = await waitFor { monitor.revision > revision + 1 && panel.macOSRow === macOS && !outline.isItemExpanded(macOS) }
        check("…it stays open, and closed, as the panel reloads", open && closed)

        // Choosing it chooses its programs, and Details follows.
        outline.selectRowIndexes(rowIndexes(outline, macOS), byExtendingSelection: false)
        let programs = Set(macOS.children.flatMap(\.scopes))
        let chose = await waitFor { Set(monitor.selections) == programs }
        revision = monitor.revision
        let stays = await waitFor {
            monitor.revision > revision + 1 && panel.chosenRows.map(\.id) == [macOS.id] && !outline.isItemExpanded(macOS)
        }
        let details = controller.content.list
        let detailsFollows = await waitFor {
            guard let row = details.macOSRow else { return false }
            return details.outlineView.selectedRowIndexes == rowIndexes(details.outlineView, row)
        }
        check("…choosing it chooses its programs, as several rows chosen, and Details chooses its macOS row",
              chose && stays && detailsFollows, "\(monitor.selections.count) chosen")
        let menu = NSMenu()
        panel.fill(menu, clickedRow: outline.row(forItem: macOS))
        let titles = menu.items.map(\.title)
        check("…its context menu offers what suits several programs at once",
              titles.contains("Allow") && titles.contains("Deny") && titles.contains("Copy Names") && !titles.contains("New Rule…")
                  && !titles.contains("Focus on This") && !titles.contains("Show in Finder"), titles.joined(separator: ", "))

        // Denying asks first; Cancel changes nothing. (By name, so the rows stay put; the row's control as it is now: the
        // panel's cells are reused as its rows move.)
        panel.options.order = .name
        _ = await waitFor { panel.rows.map { MapPanelText.name(of: $0, monitor: monitor) }.contains("macOS") }
        func control() -> RuleToggle? { panel.macOSRow.flatMap(panel.cell(for:))?.toggle }
        let deciding = panel.deciding(macOS)
        let rules = state.rules
        control()?.choose(.deny)
        let asks = await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == MacOSRow.alertIdentifier }
        let words = controller.window?.attachedSheet.map { texts(in: $0.contentView) }?.joined(separator: " ") ?? ""
        check("denying macOS’s row asks first, saying macOS’s programs keep the time, updates and iCloud working",
              asks && words.contains("time") && words.contains("software updates") && words.contains("iCloud"), words)
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        try? await Task.sleep(for: .milliseconds(400))
        check("…and Cancel changes nothing", state.rules.map(\.id) == rules.map(\.id) && controller.window?.attachedSheet == nil)

        // Deny: every one of its programs (but the name lookups, always allowed), in one change. A rule that comes first
        // may still allow one of them (macOS's services on the local network, say): the row shows what the rules do.
        control()?.choose(.deny)
        _ = await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == MacOSRow.alertIdentifier }
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        let deniedAll = await waitFor {
            deciding.allSatisfy { row in
                state.rules.contains { $0.process.program?.identity.key == row.appKey && $0.action == .deny && $0.remote == .any && $0.origin == .monitor }
            }
        }
        let shownDenied = await waitFor {
            deciding.contains { $0.toggle.side == .deny } && macOS.toggle == RuleToggleState.combined(macOS.children.map(\.toggle))
                && macOS.toggle.side != .allow && control()?.toggleState == macOS.toggle
        }
        check("…Deny denies each of its programs, in one change, and its control shows their states together",
              deciding.count == services.count - 1 && deniedAll && shownDenied,
              "\(deciding.count) programs, \(macOS.toggle) from " + macOS.children.map { "\($0.appKey): \($0.toggle)" }.joined(separator: ", "))
        check("…the name lookups, always allowed, are left as they are",
              !state.rules.contains { $0.process.program?.identity.key == SampleTraffic.mDNSResponder.key && $0.origin == .monitor })

        // Allow: no question.
        control()?.choose(.allow)
        let allowed = await waitFor {
            deciding.allSatisfy { $0.toggle.side == .allow } && macOS.toggle.side == .allow && controller.window?.attachedSheet == nil
        }
        check("…allowing doesn’t ask, and allows them all, in place of the denials", allowed && !state.rules.contains { rule in
            rule.action == .deny && rule.origin == .monitor && deciding.contains { $0.appKey == rule.process.program?.identity.key }
        }, "\(macOS.toggle) from " + macOS.children.map { "\($0.appKey): \($0.toggle)" }.joined(separator: ", "))

        // Space, with it chosen, flips it as its control does: denying asks first.
        outline.selectRowIndexes(rowIndexes(outline, macOS), byExtendingSelection: false)
        let before = state.rules.map(\.id)
        panel.flipChosenRows()
        let spaceAsks = await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == MacOSRow.alertIdentifier }
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        try? await Task.sleep(for: .milliseconds(300))
        check("…Space denies it too, after asking", spaceAsks && state.rules.map(\.id) == before)
        controller.denySelection(nil)
        let commandAsks = await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == MacOSRow.alertIdentifier }
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        try? await Task.sleep(for: .milliseconds(300))
        check("…and so does Connection ▸ Deny (⌥⌘D) with it chosen", commandAsks && state.rules.map(\.id) == before)
        monitor.selections = []
        panel.options.order = .traffic

        monitor.search = "app:Mail"
        let gone = await waitFor { panel.macOSRow == nil && panel.rows.count == 1 }
        monitor.search = ""
        let back = await waitFor { panel.macOSRow != nil }
        check("…and a search that leaves none of macOS’s programs takes its row away", gone && back)
    }

    /// The Map layout's panel.
    private static func macOSPanel(in controller: MainWindowController) -> MapPanelController? {
        func outline(in view: NSView) -> MapPanelOutlineView? {
            if let found = view as? MapPanelOutlineView { return found }
            return view.subviews.lazy.compactMap(outline(in:)).first
        }
        guard controller.content.mapSplit?.isHidden == false, let hosting = controller.content.mapSplit?.arrangedSubviews.first else { return nil }
        return outline(in: hosting)?.delegate as? MapPanelController
    }

    /// The row's index, as a set (none when it isn't shown).
    private static func rowIndexes(_ outline: NSOutlineView, _ item: Any?) -> IndexSet {
        let index = item.map { outline.row(forItem: $0) } ?? -1
        return index >= 0 ? IndexSet(integer: index) : IndexSet()
    }

    /// The words in a view, for an alert's.
    private static func texts(in view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { texts(in: $0) }
    }
}
#endif

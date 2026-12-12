import AppKit
import GuardDogKit
import SwiftUI

/// The sidebar: GuardDog's name, then MONITOR (All Connections and DNS) and RULES (All Rules, To Review, Temporary,
/// Recent Changes, Denied, Clean Up, the rule groups, the blocklists, the profiles and the networks), and at its foot
/// what the filter is doing and the profile that's on, each opening its menu; on a dark panel floating over the
/// backdrop, each page's symbol on a frosted tile. The apps are listed beside the map and in the details, not here.
/// While the Monitor is focused on one app, All Connections stays chosen, and clicking it shows every app again.
/// Rules dragged from a list onto a group or a profile are filed there (⌥ copies them). Minimized, it's a narrow
/// rail of icons, each named in its tooltip.
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let monitor: MonitorModel
    let state: FilterState
    let actions: RuleActions
    let setup: FilterSetup
    let outlineView = SidebarOutlineView()

    /// A row of the sidebar. Rows are kept and reused by key, so the sidebar keeps what's chosen as it reloads.
    final class Node: NSObject {
        enum Kind: Hashable {
            case group(String)
            case allConnections
            case rules(RulesScope)
            case cleanUp
            case ruleGroups
            case ruleGroup(UUID)
            case blocklists
            case blocklist(UUID)
            case profiles
            case profile(UUID)
            case networks
            case dns
        }

        let kind: Kind
        var children: [Node] = []

        init(_ kind: Kind) { self.kind = kind }

        /// A heading: MONITOR or RULES.
        var isHeading: Bool {
            if case .group = kind { true } else { false }
        }

        /// A group, list or profile, under Rule Groups, Blocklists or Profiles.
        var isNested: Bool {
            switch kind {
            case .ruleGroup, .blocklist, .profile: true
            default: false
            }
        }
    }

    /// The rail's width: room for an icon, and for the window's buttons above it.
    static let railWidth: CGFloat = 88
    /// The full sidebar's narrowest and widest, and its width at first.
    static let fullWidths: ClosedRange<CGFloat> = 200...420
    static let initialWidth: CGFloat = 240

    /// The rail: the icons alone, centered, each named in its tooltip, with a line between MONITOR and RULES. A group's,
    /// list's or profile's own row waits for the full sidebar: Rule Groups, Blocklists or Profiles stands for it.
    var isMinimized = false {
        didSet {
            guard isMinimized != oldValue, isViewLoaded else { return }
            titleHost?.isHidden = isMinimized
            updateFoot()
            reload()
        }
    }

    private let monitorGroup = Node(.group("Monitor"))
    private let rulesGroup = Node(.group("Rules"))
    private let allConnections = Node(.allConnections)
    private let ruleNodes = RulesScope.allCases.map { Node(.rules($0)) }
    private let cleanUpNode = Node(.cleanUp)
    private let groupsNode = Node(.ruleGroups)
    private let blocklistsNode = Node(.blocklists)
    private let profilesNode = Node(.profiles)
    private let networksNode = Node(.networks)
    private let dnsNode = Node(.dns)
    private var libraryNodes: [Node.Kind: Node] = [:]
    private var isReloading = false
    /// The rows as last loaded (the rail or the full sidebar, and every row's kind in order): while they're the same,
    /// what they show is updated in place.
    private var loadedShape: [String]?
    /// GuardDog's name, over the rows of the full sidebar.
    private var titleHost: NSView?
    /// What the filter is doing and the profile that's on, under the rows.
    private var footHost: NSHostingView<SidebarFoot>?

    init(monitor: MonitorModel, state: FilterState, actions: RuleActions, setup: FilterSetup) {
        self.monitor = monitor
        self.state = state
        self.actions = actions
        self.setup = setup
        super.init(nibName: nil, bundle: nil)
        monitorGroup.children = [allConnections, dnsNode]
        rulesGroup.children = ruleNodes + [cleanUpNode, groupsNode, blocklistsNode, profilesNode, networksNode]
    }

    private var groups: [Node] { [monitorGroup, rulesGroup] }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.headerView = nil
        // Drawn here rather than as a source list: the rows' own frosted highlight, on the panel's dark ground.
        outlineView.style = .plain
        outlineView.selectionHighlightStyle = .regular
        outlineView.draggingDestinationFeedbackStyle = .regular
        outlineView.backgroundColor = .clear
        outlineView.rowSizeStyle = .custom
        outlineView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineView.indentationPerLevel = 0
        outlineView.floatsGroupRows = false
        outlineView.focusRingType = .none
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.setAccessibilityLabel("Sidebar")
        outlineView.target = self
        outlineView.action = #selector(clickedRow(_:))
        outlineView.registerForDraggedTypes([.string])
        outlineView.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 2, left: 0, bottom: 6, right: 0)

        let title = NSHostingView(rootView: SidebarTitle())
        title.sizingOptions = []
        title.isHidden = isMinimized
        titleHost = title
        let foot = NSHostingView(rootView: makeFoot())
        foot.sizingOptions = [.intrinsicContentSize]
        foot.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        foot.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footHost = foot

        let rows = SidebarFade(scroll)
        let inside = NSView()
        for part in [title, rows, foot] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            inside.addSubview(part)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: inside.topAnchor, constant: 10),
            title.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -12),
            title.heightAnchor.constraint(equalToConstant: 50),
            rows.leadingAnchor.constraint(equalTo: inside.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: inside.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: foot.topAnchor),
            foot.leadingAnchor.constraint(equalTo: inside.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: inside.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: inside.bottomAnchor),
        ])
        // The rows start under the name, or at the rail's top.
        scrollTop = rows.topAnchor.constraint(equalTo: inside.topAnchor, constant: isMinimized ? 8 : 66)
        scrollTop?.isActive = true

        let metrics = WindowChromeMetrics.self
        let panel = PanelView(look: .sidebar, radius: metrics.sidebarRadius, holding: inside)
        let pane = PanelPane(panel, insets: NSEdgeInsets(top: metrics.sidebarTop, left: metrics.edge, bottom: metrics.edge, right: 0))
        // The sidebar is dark whatever the Mac's look, as TidyPaws' and HealthyPaws' are.
        pane.appearance = NSAppearance(named: .darkAqua)
        view = pane
        reload()
        outlineView.expandItem(nil, expandChildren: true)
        select(monitor.sidebar)
        follow(self, read: { controller in
            _ = controller.monitor.revision
            _ = controller.monitor.sidebar
            _ = controller.state.rules
            _ = controller.state.library
            _ = controller.state.settings.activeProfileID
            _ = controller.state.settings.dns.isOn
        }, changed: { $0.reload() })
    }

    /// Where the rows start: under the name, or at the rail's top.
    private var scrollTop: NSLayoutConstraint?

    private func makeFoot() -> SidebarFoot {
        SidebarFoot(setup: setup, state: state, compact: isMinimized) { [weak self] menu, frame in
            self?.openMenu(menu, by: frame)
        }
    }

    private func updateFoot() {
        footHost?.rootView = makeFoot()
        scrollTop?.constant = isMinimized ? 8 : 66
    }

    /// The foot's menus, as the toolbar's Mode and Profile menus had them: above the pill, or beside the rail's
    /// button. Their commands go to the window, which checks and enables them.
    private func openMenu(_ kind: SidebarMenu, by frame: CGRect) {
        guard let host = footHost else { return }
        let menu = kind == .mode ? MenuBuilder.modeMenu() : MenuBuilder.profilesMenu()
        if !isMinimized { menu.minimumWidth = frame.width }
        let height = menu.size.height
        // The frame is measured from the foot's top left.
        let top = isMinimized ? frame.maxY - height : frame.minY - 6 - height
        let x = isMinimized ? frame.maxX + 8 : frame.minX
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: host.isFlipped ? top : host.bounds.height - top), in: host)
    }

    /// A row for an item of the library, kept by its kind so it stays the same row (and stays chosen or open).
    private func libraryNode(_ kind: Node.Kind) -> Node {
        if let node = libraryNodes[kind] { return node }
        let node = Node(kind)
        libraryNodes[kind] = node
        return node
    }

    /// The rows again (their counts, and the library's groups, lists and profiles), keeping what's chosen. While the
    /// rows are the same, as they are as the Monitor's figures change each second, only what they show is updated.
    func reload() {
        let library = state.library
        groupsNode.children = library.groups.map { libraryNode(.ruleGroup($0.id)) }
        blocklistsNode.children = library.blocklists.map { libraryNode(.blocklist($0.id)) }
        profilesNode.children = library.profiles.map { libraryNode(.profile($0.id)) }
        let shape = [isMinimized ? "rail" : "full"] + groups.flatMap { group in
            [group] + group.children.flatMap { [$0] + $0.children } }.map { "\($0.kind)" }
        isReloading = true
        defer { isReloading = false }
        if shape == loadedShape {
            outlineView.enumerateAvailableRowViews { rowView, index in
                guard let node = outlineView.item(atRow: index) as? Node, let cell = rowView.view(atColumn: 0) as? NSView else { return }
                configure(cell, node)
            }
        } else {
            loadedShape = shape
            outlineView.reloadData()
            for group in groups { outlineView.expandItem(group) }
        }
        // A group, list or profile that's chosen shows inside its open parent.
        switch monitor.sidebar {
        case .group: outlineView.expandItem(groupsNode)
        case .blocklist: outlineView.expandItem(blocklistsNode)
        case .profile: outlineView.expandItem(profilesNode)
        default: break
        }
        select(monitor.sidebar)
    }

    private func select(_ item: SidebarItem) {
        let node: Node? = switch item {
        case .allConnections: allConnections
        case let .rules(scope): ruleNodes.first { $0.kind == .rules(scope) }
        // Focused on one app, the Monitor is still All Connections, narrowed: that row stays chosen.
        case let .app(id): monitor.allApps.contains { $0.id == id } ? allConnections : nil
        case .cleanUp: cleanUpNode
        case .groups: groupsNode
        case let .group(id): groupsNode.children.first { $0.kind == .ruleGroup(id) }
        case .blocklists: blocklistsNode
        case let .blocklist(id): blocklistsNode.children.first { $0.kind == .blocklist(id) }
        case .profiles: profilesNode
        case let .profile(id): profilesNode.children.first { $0.kind == .profile(id) }
        case .networks: networksNode
        case .dns: dnsNode
        }
        guard let node else {
            // The app's connections have all gone, or the group, list or profile was deleted: back to their lists.
            switch item {
            case .app: monitor.sidebar = .allConnections
            case .group: monitor.sidebar = .groups
            case .blocklist: monitor.sidebar = .blocklists
            case .profile: monitor.sidebar = .profiles
            default: break
            }
            return
        }
        // On the rail, a group, list or profile is chosen through its parent's row.
        let row = outlineView.row(forItem: isMinimized ? railNode(node) : node)
        guard row >= 0, outlineView.selectedRow != row else { return }
        // Choosing the row here only shows what's chosen: it mustn't choose it again (which would end an app's focus).
        let wasReloading = isReloading
        isReloading = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        isReloading = wasReloading
    }

    /// The row that stands for a group, list or profile on the rail: Rule Groups, Blocklists or Profiles.
    private func railNode(_ node: Node) -> Node {
        switch node.kind {
        case .ruleGroup: groupsNode
        case .blocklist: blocklistsNode
        case .profile: profilesNode
        default: node
        }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return groups.count }
        if isMinimized, !node.isHeading { return 0 }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return groups[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        if node.isHeading { return true }
        return !isMinimized && !node.children.isEmpty
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? Node)?.isHeading ?? false
    }

    /// No disclosure triangles: Rule Groups, Blocklists and Profiles have a chevron of their own at their end, and the
    /// headings are always open.
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        (item as? Node)?.isHeading != true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !self.outlineView(outlineView, isGroupItem: item)
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? Node else { return 38 }
        if node.isHeading { return isMinimized ? (node === groups.first ? 2 : 18) : (node === groups.first ? 24 : 32) }
        if isMinimized { return 44 }
        return node.isNested ? 32 : 40
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = outlineView.makeView(withIdentifier: SidebarRowView.identifier, owner: self) as? SidebarRowView ?? SidebarRowView()
        row.isRail = isMinimized
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView as? SidebarRowView)?.lightCell()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let cell: NSTableCellView
        if node.isHeading {
            cell = outlineView.makeView(withIdentifier: SidebarHeadingCell.identifier, owner: self) as? SidebarHeadingCell ?? SidebarHeadingCell()
        } else {
            cell = sidebarCell(outlineView)
        }
        configure(cell, node)
        return cell
    }

    func outlineViewItemDidExpand(_ notification: Notification) { disclosed(notification) }
    func outlineViewItemDidCollapse(_ notification: Notification) { disclosed(notification) }

    /// A row opened or closed, by its chevron or the keyboard: its chevron turns.
    private func disclosed(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0, let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) else { return }
        configure(cell, node)
    }

    /// Rule Groups, Blocklists and Profiles, opened or closed by their chevron.
    private func toggle(_ node: Node) {
        if outlineView.isItemExpanded(node) {
            outlineView.animator().collapseItem(node)
        } else {
            outlineView.animator().expandItem(node)
        }
    }

    /// What a row shows, in its cell: as the cell is made, and as what it shows changes. Of the counts, only To
    /// Review's shows, as a badge.
    private func configure(_ view: NSView, _ node: Node) {
        if case let .group(title) = node.kind {
            (view as? SidebarHeadingCell)?.configure(title: title, asLine: isMinimized, first: node === groups.first)
            return
        }
        guard let cell = view as? SidebarCell else { return }
        switch node.kind {
        case .group:
            break
        case .allConnections:
            cell.configure(title: "All Connections", symbol: "network")
        case let .rules(scope):
            let review = scope == .toReview ? state.reviewCount : 0
            cell.configure(title: scope.title, symbol: scope.symbol, badge: review, dot: review > 0 ? .white : nil,
                           spoken: review > 0 ? [SidebarCell.count(review, "rule", "rules")] : [])
        default:
            configureLibraryCell(cell, node)
        }
    }

    /// Clean Up, the groups, the blocklists, the profiles, the networks, and each group, list and profile. A dot on a
    /// group's or a list's tile (and on the rail, on Rule Groups' or Blocklists') says one couldn't update, and on the
    /// rail, a dot on Profiles' that a profile is on.
    private func configureLibraryCell(_ cell: SidebarCell, _ node: Node) {
        let library = state.library
        let failed = ["an update failed"]
        let alarm = NSColor(Theme.onBackdropAlarm)
        let disclosure = { node.children.isEmpty || self.isMinimized ? SidebarCell.Disclosure.none
            : self.outlineView.isItemExpanded(node) ? .open : .closed }
        let toggle = { [weak self, weak node] in
            guard let self, let node else { return }
            self.toggle(node)
        }
        switch node.kind {
        case .cleanUp:
            cell.configure(title: "Clean Up", symbol: SidebarSymbols.cleanUp)
        case .ruleGroups:
            let failing = library.groups.contains { $0.subscription?.lastError != nil }
            cell.configure(title: "Rule Groups", symbol: SidebarSymbols.groups, dot: failing && isMinimized ? alarm : nil,
                           disclosure: disclosure(), spoken: failing ? failed : [], onDisclose: toggle)
        case let .ruleGroup(id):
            guard let group = library.group(id) else { return }
            let failed = group.subscription?.lastError != nil
            cell.configure(title: group.name, symbol: SidebarSymbols.group(group), nested: true, dot: failed ? alarm : nil,
                           dimmed: !group.isEnabled,
                           spoken: [group.isEnabled ? nil : "off", failed ? "update failed" : nil].compactMap { $0 },
                           toolTip: group.subscription?.lastError.map { "Couldn’t update: \($0)" })
        case .blocklists:
            let failing = library.blocklists.contains { $0.subscription?.lastError != nil }
            cell.configure(title: "Blocklists", symbol: SidebarSymbols.blocklists, dot: failing && isMinimized ? alarm : nil,
                           disclosure: disclosure(), spoken: failing ? failed : [], onDisclose: toggle)
        case let .blocklist(id):
            guard let list = library.blocklist(id) else { return }
            let failed = list.subscription?.lastError != nil
            cell.configure(title: list.name, symbol: SidebarSymbols.blocklist, nested: true, dot: failed ? alarm : nil,
                           dimmed: !list.isEnabled,
                           spoken: [list.isEnabled ? nil : "off", failed ? "update failed" : nil].compactMap { $0 },
                           toolTip: list.subscription?.lastError.map { "Couldn’t update: \($0)" } ?? (list.isLocal ? "Kept on this Mac, from a file" : nil))
        case .profiles:
            cell.configure(title: "Profiles", symbol: SidebarSymbols.profiles,
                           dot: state.activeProfile != nil && isMinimized ? NSColor(Theme.onBackdropGood) : nil,
                           disclosure: disclosure(), spoken: state.activeProfile.map { ["\($0.name) is on"] } ?? [], onDisclose: toggle)
        case let .profile(id):
            guard let profile = library.profile(id) else { return }
            let isOn = state.settings.activeProfileID == id
            cell.configure(title: profile.name, symbol: isOn ? "checkmark.circle.fill" : SidebarSymbols.profile, nested: true,
                           spoken: isOn ? ["on"] : [])
        case .networks:
            cell.configure(title: "Networks", symbol: SidebarSymbols.networks, toolTip: library.currentNetwork.map { "Now on \($0.name)" })
        case .dns:
            let on = state.settings.dns.isOn
            cell.configure(title: "DNS", symbol: SidebarSymbols.dns, spoken: on ? [] : ["off"],
                           toolTip: on ? "GuardDog’s DNS proxy answers every app’s lookups" : "GuardDog’s DNS proxy is off")
        default:
            break
        }
    }

    private func sidebarCell(_ outlineView: NSOutlineView) -> SidebarCell {
        let identifier = isMinimized ? SidebarCell.railIdentifier : SidebarCell.identifier
        return outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarCell ?? SidebarCell(compact: isMinimized)
    }

    /// A click on a row that's chosen already doesn't change the selection, but it can still change the page: All
    /// Connections while the Monitor is focused on one app shows every app again, and on the rail, Rule Groups,
    /// Blocklists or Profiles while one of theirs shows goes back to the list.
    @objc private func clickedRow(_ sender: Any?) {
        guard outlineView.clickedRow >= 0, let node = outlineView.item(atRow: outlineView.clickedRow) as? Node,
              let item = page(node.kind), item != monitor.sidebar else { return }
        monitor.sidebar = item
    }

    /// The page a row shows; none for a heading.
    private func page(_ kind: Node.Kind) -> SidebarItem? {
        switch kind {
        case .allConnections: .allConnections
        case let .rules(scope): .rules(scope)
        case .cleanUp: .cleanUp
        case .ruleGroups: .groups
        case let .ruleGroup(id): .group(id)
        case .blocklists: .blocklists
        case let .blocklist(id): .blocklist(id)
        case .profiles: .profiles
        case let .profile(id): .profile(id)
        case .networks: .networks
        case .dns: .dns
        case .group: nil
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading, let node = outlineView.item(atRow: outlineView.selectedRow) as? Node,
              let item = page(node.kind) else { return }
        monitor.sidebar = item
    }

    // MARK: Dropping rules

    /// Where rules dropped on a row go: a group of the person's own, a profile, or (on Rule Groups and Profiles) no
    /// group and every profile.
    private func dropTarget(_ item: Any?) -> RuleDropTarget? {
        guard let node = item as? Node else { return nil }
        switch node.kind {
        case let .ruleGroup(id): return state.library.group(id)?.kind == .local ? .group(id) : nil
        case .ruleGroups: return .group(nil)
        case let .profile(id): return .profile(id)
        case .profiles: return .profile(nil)
        default: return nil
        }
    }

    private func draggedRules(_ info: NSDraggingInfo) -> [UUID]? {
        info.draggingPasteboard.string(forType: .string).flatMap(RuleDrag.ids)
    }

    /// ⌥ copies the rules; otherwise they move.
    private var copies: Bool { NSEvent.modifierFlags.contains(.option) }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let ids = draggedRules(info), dropTarget(item) != nil, actions.canFile(ids, copy: copies) else { return [] }
        outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
        // The operation shown is one the list allows; whether the rules move or are copied goes by ⌥.
        let allowed = info.draggingSourceOperationMask
        for operation: NSDragOperation in copies ? [.copy, .generic, .move] : [.move, .generic, .copy] where allowed.contains(operation) {
            return operation
        }
        return []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let ids = draggedRules(info), let target = dropTarget(item) else { return false }
        actions.file(ids, in: target, copy: copies)
        return true
    }
}

/// The sidebar's rows, fading out at the top or bottom where more of them are scrolled out of sight, rather than cut off
/// under the name or at the foot.
final class SidebarFade: NSView {
    private let scroll: NSScrollView
    private let gradient = CAGradientLayer()
    private static let length: CGFloat = 16

    init(_ scroll: NSScrollView) {
        self.scroll = scroll
        super.init(frame: .zero)
        wantsLayer = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        // Scrolled, or rows shown or hidden: the fade follows.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        if let rows = scroll.documentView {
            rows.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(update), name: NSView.frameDidChangeNotification,
                                                   object: rows)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        update()
    }

    @objc private func update() {
        guard let layer, let table = scroll.documentView as? NSTableView else { return }
        let shown = scroll.contentView.bounds
        let rowsEnd = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        let moreAbove = shown.minY > 1
        let moreBelow = shown.maxY < rowsEnd - 1
        guard moreAbove || moreBelow, bounds.height > Self.length * 3 else {
            layer.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let solid = CGColor(gray: 0, alpha: 1), clear = CGColor(gray: 0, alpha: 0)
        let edge = Self.length / bounds.height
        gradient.frame = layer.bounds
        // From the top down: the layer isn't flipped, so its top is y = 1.
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.colors = [moreAbove ? clear : solid, solid, solid, moreBelow ? clear : solid]
        gradient.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        layer.mask = gradient
        CATransaction.commit()
    }
}

/// The sidebar's rows, laid out by their cells from edge to edge: no room kept for disclosure triangles, nor any
/// indent by level (a group's, list's or profile's own row indents itself).
final class SidebarOutlineView: NSOutlineView {
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let frame = super.frameOfCell(atColumn: column, row: row)
        return NSRect(x: bounds.minX, y: frame.minY, width: bounds.width, height: frame.height)
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }
}

/// A sidebar row's ground: a frosted highlight while it's chosen, and nothing otherwise, whether or not the window is
/// the one in use. White words on the highlight read at 6:1 or better over every backdrop.
final class SidebarRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarRow")
    /// On the rail, the highlight is a square around the icon.
    var isRail = false {
        didSet { if isRail != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isSelected: Bool {
        didSet { lightCell() }
    }

    /// The row's tile lit while it's chosen. (Asked of the row's subviews: AppKit chooses a row before its cell is in.)
    func lightCell() {
        for case let cell as SidebarCell in subviews { cell.isChosen = isSelected }
    }

    // The cells draw their own colours, the same chosen or not.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {}

    override func drawSelection(in dirtyRect: NSRect) {
        highlight(fill: 0.14, edge: 0.14)
    }

    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        highlight(fill: 0.22, edge: 0.6)
    }

    private func highlight(fill: CGFloat, edge: CGFloat) {
        let rect: NSRect
        if isRail {
            let side = min(bounds.height - 2, 50)
            rect = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        } else {
            rect = bounds.insetBy(dx: 8, dy: 1)
        }
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
        NSColor.white.withAlphaComponent(fill).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(edge).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// A sidebar row: the page's symbol on a frosted tile, its name in white, To Review's count in a white badge, and for
/// Rule Groups, Blocklists and Profiles a chevron that opens and closes them. On the rail (`compact`), the tile alone,
/// centered, with a dot for what needs a look; the name and the rest are in its tooltip.
final class SidebarCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
    static let railIdentifier = NSUserInterfaceItemIdentifier("SidebarRailCell")

    /// Whether a row with rows under it is open: its chevron.
    enum Disclosure { case none, closed, open }

    let isCompact: Bool
    /// Set while the row is chosen: its tile is lit.
    var isChosen = false {
        didSet { if isChosen != oldValue { updateIcon() } }
    }

    private let icon = NSHostingView(rootView: SectionIcon(symbol: "circle"))
    private let title = NSTextField(labelWithString: "")
    private let badge = SidebarBadge()
    private let dot = SidebarDot()
    private let chevron = NSButton()
    private var iconSize: NSLayoutConstraint?
    private var iconLeading: NSLayoutConstraint?
    private var symbol = "circle"
    private var nested = false
    private var onDisclose: (() -> Void)?

    init(compact: Bool = false) {
        isCompact = compact
        super.init(frame: .zero)
        identifier = compact ? Self.railIdentifier : Self.identifier
        // The cell's own label says what the icon, the badge and the dot show.
        icon.setAccessibilityElement(false)
        badge.setAccessibilityElement(false)
        dot.setAccessibilityElement(false)
        icon.sizingOptions = []
        for view in [icon, dot] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let size = icon.widthAnchor.constraint(equalToConstant: compact ? 34 : 28)
        iconSize = size
        NSLayoutConstraint.activate([
            size,
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.centerXAnchor.constraint(equalTo: icon.trailingAnchor, constant: -2),
            dot.centerYAnchor.constraint(equalTo: icon.topAnchor, constant: 2),
            dot.widthAnchor.constraint(equalToConstant: 9),
            dot.heightAnchor.constraint(equalToConstant: 9),
        ])
        if compact {
            icon.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
            updateIcon()
            return
        }
        textField = title
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chevron.isBordered = false
        chevron.imagePosition = .imageOnly
        chevron.contentTintColor = .white
        chevron.target = self
        chevron.action = #selector(disclose(_:))
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        let ends = NSStackView(views: [badge, chevron])
        ends.spacing = 6
        ends.setHuggingPriority(.required, for: .horizontal)
        for view in [title, ends] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let leading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15)
        iconLeading = leading
        NSLayoutConstraint.activate([
            leading,
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            ends.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            ends.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            ends.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 16),
        ])
        updateIcon()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `badge`: To Review's count, in a white badge. `nested`: a group's, list's or profile's own row, indented under
    /// its parent with a smaller tile. `dot`: on the tile, for what needs a look. `spoken` is what VoiceOver says after
    /// the name, in words: the badge's count, and what the dot and a dimmed name show ("off", "update failed").
    /// `toolTip`: one of the row's own; on the rail, under its name. Only what changed is set again.
    func configure(title text: String, symbol name: String, badge count: Int = 0, nested isNested: Bool = false,
                   dot dotColor: NSColor? = nil, dimmed: Bool = false, disclosure: Disclosure = .none, spoken: [String] = [],
                   toolTip own: String? = nil, onDisclose: (() -> Void)? = nil) {
        if title.stringValue != text { title.stringValue = text }
        // A group or list that's off: its name quieter (white at 0.7 still reads at 5:1 or better on the sidebar),
        // its tile faded.
        let textColor: NSColor = dimmed ? .white.withAlphaComponent(0.7) : .white
        if title.textColor != textColor { title.textColor = textColor }
        if symbol != name || nested != isNested {
            symbol = name
            nested = isNested
            updateIcon()
        }
        let alpha: CGFloat = dimmed ? 0.5 : 1
        if icon.alphaValue != alpha { icon.alphaValue = alpha }
        badge.count = isCompact ? 0 : count
        // To Review's badge says its count on the full sidebar; the rail has its dot.
        let dotColor = !isCompact && count > 0 ? nil : dotColor
        if dot.color != dotColor { dot.color = dotColor }
        self.onDisclose = onDisclose
        if !isCompact { show(disclosure, name: text) }
        let label = ([text] + spoken).joined(separator: ", ")
        if accessibilityLabel() != label { setAccessibilityLabel(label) }
        // On the rail, the tooltip names the row: "To Review (3 rules)".
        let name = isCompact ? (spoken.isEmpty ? text : "\(text) (\(spoken.joined(separator: ", ")))") : nil
        let tip = [name, own].compactMap { $0 }.joined(separator: "\n")
        let wanted = tip.isEmpty ? nil : tip
        if toolTip != wanted { toolTip = wanted }
    }

    private func updateIcon() {
        let size: CGFloat = isCompact ? 34 : nested ? 24 : 28
        if iconSize?.constant != size { iconSize?.constant = size }
        let leading: CGFloat = nested ? 33 : 15
        if iconLeading?.constant != leading { iconLeading?.constant = leading }
        icon.rootView = SectionIcon(symbol: symbol, selected: isChosen, size: size)
    }

    private func show(_ disclosure: Disclosure, name: String) {
        chevron.isHidden = disclosure == .none
        guard disclosure != .none else { return }
        let open = disclosure == .open
        let spoken = open ? "Hide \(name)" : "Show \(name)"
        if chevron.accessibilityLabel() != spoken {
            let image = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: spoken)
            chevron.image = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .bold))
            chevron.setAccessibilityLabel(spoken)
            chevron.toolTip = spoken
        }
    }

    @objc private func disclose(_ sender: Any?) { onDisclose?() }

    /// "1 rule", "12 rules".
    static func count(_ count: Int, _ one: String, _ many: String) -> String {
        count == 1 ? "1 \(one)" : "\(count.formatted()) \(many)"
    }

    /// A large count, briefly: 950, 12K, 1.2M.
    static func compact(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName).precision(.significantDigits(1...2)))
    }
}

/// To Review's count: a white capsule with dark words (17:1).
final class SidebarBadge: NSView {
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            label.stringValue = count > 0 ? SidebarCell.compact(count) : ""
            isHidden = count == 0
        }
    }

    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        label.textColor = NSColor(Theme.pawInk)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            widthAnchor.constraint(greaterThanOrEqualTo: heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.white.cgColor
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

/// The dot on a row's tile: rules to review (on the rail), a group or list that couldn't update, or (on the rail) a
/// profile that's on. Ringed in the sidebar's dark, so it stands out from the tile.
final class SidebarDot: NSView {
    var color: NSColor? {
        didSet {
            isHidden = color == nil
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = color?.cgColor
        layer?.borderColor = NSColor.black.withAlphaComponent(0.45).cgColor
        layer?.borderWidth = 1.5
    }
}

/// A heading of the sidebar, Monitor or Rules, in white at 0.88 (7:1 or better on the sidebar); on the rail, a short
/// line between the two (and nothing above the first).
final class SidebarHeadingCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarHeading")
    private let title = NSTextField(labelWithString: "")
    private let line = NSBox()

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        textField = title
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = NSColor(Theme.onBackdropSecondary)
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .white.withAlphaComponent(0.22)
        for view in [title, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 17),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            line.centerXAnchor.constraint(equalTo: centerXAnchor),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.widthAnchor.constraint(equalToConstant: 28),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(title text: String, asLine: Bool, first: Bool) {
        if title.stringValue != text { title.stringValue = text }
        if title.isHidden != asLine { title.isHidden = asLine }
        if line.isHidden != (!asLine || first) { line.isHidden = !asLine || first }
        if accessibilityLabel() != text { setAccessibilityLabel(text) }
    }
}

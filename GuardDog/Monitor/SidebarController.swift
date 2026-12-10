import AppKit
import GuardDogKit

/// The sidebar: MONITOR (All Connections and DNS) and RULES (All Rules, To Review, Temporary, Recent Changes, Denied,
/// Clean Up, the rule groups, the blocklists, the profiles and the networks). The apps are listed beside the map and
/// in the details, not here. While the Monitor is focused on one app, All Connections stays chosen, and clicking it
/// shows every app again. Rules dragged from a list onto a group or a profile are filed there (⌥ copies them).
/// Minimized, it's a narrow rail of icons, each named in its tooltip.
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let monitor: MonitorModel
    let state: FilterState
    let actions: RuleActions
    let outlineView = NSOutlineView()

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
            outlineView.indentationPerLevel = isMinimized ? 0 : fullIndentation
            reload()
        }
    }

    /// How far the full sidebar's rows are indented under their headings.
    private var fullIndentation: CGFloat = 0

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
    /// their counts are updated in place.
    private var loadedShape: [String]?

    init(monitor: MonitorModel, state: FilterState, actions: RuleActions) {
        self.monitor = monitor
        self.state = state
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
        monitorGroup.children = [allConnections, dnsNode]
        rulesGroup.children = ruleNodes + [cleanUpNode, groupsNode, blocklistsNode, profilesNode, networksNode]
    }

    private var groups: [Node] { [monitorGroup, rulesGroup] }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Name"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.floatsGroupRows = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.setAccessibilityLabel("Sidebar")
        outlineView.target = self
        outlineView.action = #selector(clickedRow(_:))
        outlineView.registerForDraggedTypes([.string])
        outlineView.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        fullIndentation = outlineView.indentationPerLevel
        if isMinimized { outlineView.indentationPerLevel = 0 }
        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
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

    /// The rail's headings are lines, with no Show or Hide button beside them.
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        !isMinimized
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !self.outlineView(outlineView, isGroupItem: item)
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

    /// What a row shows, in its cell: as the cell is made, and as its counts change.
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
            let open = monitor.totals.open
            cell.configure(title: "All Connections", image: AppIcons.symbol("network"),
                           badge: open, symbol: true, spoken: open > 0 ? ["\(open) open"] : [])
        case let .rules(scope):
            let count = switch scope {
            case .all: state.rules.count
            case .toReview: state.reviewCount
            case .temporary: state.temporaryCount
            case .recentChanges, .denied: state.rules.count { scope.includes($0) }
            }
            let review = scope == .toReview && count > 0
            cell.configure(title: scope.title, image: AppIcons.symbol(scope.symbol), badge: count,
                           symbol: true, badgeColor: review ? Theme.shieldTextNS : nil, dot: review ? Theme.shieldTextNS : nil,
                           spoken: count > 0 ? [SidebarCell.count(count, "rule", "rules")] : [])
        default:
            configureLibraryCell(cell, node.kind)
        }
    }

    /// Clean Up, the groups, the blocklists, the profiles, the networks, and each group, list and profile. On the rail,
    /// a dot on Rule Groups or Blocklists says one of theirs couldn't update, and on Profiles that a profile is on.
    private func configureLibraryCell(_ cell: SidebarCell, _ kind: Node.Kind) {
        let library = state.library
        let symbol = { (name: String) in AppIcons.symbol(name) }
        let failed = ["an update failed"]
        switch kind {
        case .cleanUp:
            cell.configure(title: "Clean Up", image: symbol(SidebarSymbols.cleanUp), badge: 0, symbol: true)
        case .ruleGroups:
            let failing = library.groups.contains { $0.subscription?.lastError != nil }
            cell.configure(title: "Rule Groups", image: symbol(SidebarSymbols.groups), badge: 0, symbol: true,
                           dot: failing ? Theme.dangerNS : nil, spoken: failing ? failed : [])
        case let .ruleGroup(id):
            guard let group = library.group(id) else { return }
            let failed = group.subscription?.lastError != nil
            let rules = state.rules.count { $0.groupID == id }
            cell.configure(title: group.name, image: symbol(SidebarSymbols.group(group)), badge: rules, symbol: true,
                           badgeColor: failed ? Theme.dangerNS : nil, dimmed: !group.isEnabled,
                           spoken: [rules > 0 ? SidebarCell.count(rules, "rule", "rules") : nil, group.isEnabled ? nil : "off",
                                    failed ? "update failed" : nil].compactMap { $0 },
                           toolTip: group.subscription?.lastError.map { "Couldn’t update: \($0)" })
        case .blocklists:
            let failing = library.blocklists.contains { $0.subscription?.lastError != nil }
            cell.configure(title: "Blocklists", image: symbol(SidebarSymbols.blocklists), badge: 0, symbol: true,
                           dot: failing ? Theme.dangerNS : nil, spoken: failing ? failed : [])
        case let .blocklist(id):
            guard let list = library.blocklist(id) else { return }
            let failed = list.subscription?.lastError != nil
            cell.configure(title: list.name, image: symbol(SidebarSymbols.blocklist), badge: 0, symbol: true,
                           badgeText: failed ? "!" : (list.entryCount > 0 ? SidebarCell.compact(list.entryCount) : nil),
                           badgeColor: failed ? Theme.dangerNS : nil, dimmed: !list.isEnabled,
                           spoken: [list.entryCount > 0 ? SidebarCell.count(list.entryCount, "entry", "entries") : nil, list.isEnabled ? nil : "off",
                                    failed ? "update failed" : nil].compactMap { $0 },
                           toolTip: list.subscription?.lastError.map { "Couldn’t update: \($0)" } ?? (list.isLocal ? "Kept on this Mac, from a file" : nil))
        case .profiles:
            cell.configure(title: "Profiles", image: symbol(SidebarSymbols.profiles), badge: 0, symbol: true,
                           badgeText: state.activeProfile?.name, badgeColor: Theme.successNS,
                           dot: state.activeProfile == nil ? nil : Theme.successNS,
                           spoken: state.activeProfile.map { ["\($0.name) is on"] } ?? [])
        case let .profile(id):
            guard let profile = library.profile(id) else { return }
            let isOn = state.settings.activeProfileID == id
            cell.configure(title: profile.name, image: symbol(isOn ? "checkmark.circle.fill" : SidebarSymbols.profile), badge: 0, symbol: true,
                           badgeText: isOn ? "On" : nil, badgeColor: Theme.successNS, spoken: isOn ? ["on"] : [])
        case .networks:
            let count = library.networks.count
            cell.configure(title: "Networks", image: symbol(SidebarSymbols.networks), badge: count, symbol: true,
                           spoken: count > 0 ? ["\(count) known"] : [], toolTip: library.currentNetwork.map { "Now on \($0.name)" })
        case .dns:
            let on = state.settings.dns.isOn
            cell.configure(title: "DNS", image: symbol(SidebarSymbols.dns), badge: 0, symbol: true, badgeText: on ? nil : "Off",
                           spoken: on ? [] : ["off"], toolTip: on ? "GuardDog’s DNS proxy answers every app’s lookups" : "GuardDog’s DNS proxy is off")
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

/// A sidebar row: an icon, a name, and a count of open connections at the end. On the rail (`compact`), the icon
/// alone, centered, with a dot for what needs a look; the name and the rest are in its tooltip.
final class SidebarCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
    static let railIdentifier = NSUserInterfaceItemIdentifier("SidebarRailCell")
    let isCompact: Bool
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private let dot = SidebarDot()

    init(compact: Bool = false) {
        isCompact = compact
        super.init(frame: .zero)
        identifier = compact ? Self.railIdentifier : Self.identifier
        imageView = icon
        // The cell's own label says what the icon, the badge and the dot show.
        icon.setAccessibilityElement(false)
        badge.setAccessibilityElement(false)
        dot.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
        ])
        if compact {
            dot.translatesAutoresizingMaskIntoConstraints = false
            addSubview(dot)
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: centerXAnchor),
                dot.centerXAnchor.constraint(equalTo: icon.trailingAnchor, constant: 1),
                dot.centerYAnchor.constraint(equalTo: icon.topAnchor, constant: 1),
                dot.widthAnchor.constraint(equalToConstant: 7),
                dot.heightAnchor.constraint(equalToConstant: 7),
            ])
            return
        }
        textField = title
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badge.textColor = .secondaryLabelColor
        badge.alignment = .right
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [title, badge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `spoken` is what VoiceOver says after the name, in words: the badge's count, and what its color, the dimmed name
    /// and the rail's dot show ("off", "update failed"). `dot`: the rail's dot, for what needs a look.
    /// `toolTip`: one of the row's own; on the rail, under its name. Only what changed is set again.
    func configure(title text: String, image: NSImage?, badge count: Int, symbol: Bool, badgeText: String? = nil, badgeColor: NSColor? = nil,
                   dot dotColor: NSColor? = nil, dimmed: Bool = false, spoken: [String] = [], toolTip own: String? = nil) {
        if title.stringValue != text { title.stringValue = text }
        let textColor: NSColor = dimmed ? .secondaryLabelColor : .labelColor
        if title.textColor != textColor { title.textColor = textColor }
        if icon.image !== image { icon.image = image }
        let tint = symbol ? Theme.accentNS : nil
        if icon.contentTintColor != tint { icon.contentTintColor = tint }
        let alpha: CGFloat = dimmed ? 0.5 : 1
        if icon.alphaValue != alpha { icon.alphaValue = alpha }
        let shown = badgeText ?? (count > 0 ? "\(count)" : "")
        if badge.stringValue != shown { badge.stringValue = shown }
        let badgeTint = badgeColor ?? .secondaryLabelColor
        if badge.textColor != badgeTint { badge.textColor = badgeTint }
        let dotColor = isCompact ? dotColor : nil
        if dot.color != dotColor { dot.color = dotColor }
        let label = ([text] + spoken).joined(separator: ", ")
        if accessibilityLabel() != label { setAccessibilityLabel(label) }
        // On the rail, the tooltip names the row: "To Review (3 rules)".
        let name = isCompact ? (spoken.isEmpty ? text : "\(text) (\(spoken.joined(separator: ", ")))") : nil
        let tip = [name, own].compactMap { $0 }.joined(separator: "\n")
        let wanted = tip.isEmpty ? nil : tip
        if toolTip != wanted { toolTip = wanted }
    }

    /// "1 rule", "12 rules".
    static func count(_ count: Int, _ one: String, _ many: String) -> String {
        count == 1 ? "1 \(one)" : "\(count.formatted()) \(many)"
    }

    /// A large count, briefly: 950, 12K, 1.2M.
    static func compact(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName).precision(.significantDigits(1...2)))
    }
}

/// The rail's dot on an icon: rules to review, a group or list that couldn't update, or a profile that's on.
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

    // Here the color is resolved for the light or dark appearance on screen.
    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = color?.cgColor
    }
}

/// A heading of the sidebar, MONITOR or RULES; on the rail, a short line between the two (and nothing above the first).
final class SidebarHeadingCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarHeading")
    private let title = NSTextField(labelWithString: "")
    private let line = NSBox()

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        textField = title
        line.boxType = .separator
        for view in [title, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.centerXAnchor.constraint(equalTo: centerXAnchor),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.widthAnchor.constraint(equalToConstant: 28),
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

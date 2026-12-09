import AppKit
import GuardDogKit

/// The sidebar: MONITOR (All Connections), RULES (All Rules, To Review, Temporary, Clean Up, the rule groups, the
/// blocklists, the profiles and the networks) and APPS (each app that has connected, with how many connections it has
/// open). Choosing an app shows only its connections. Rules dragged from a list onto a group or a profile are filed
/// there (⌥ copies them).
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
            case app(String)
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
        var summary: AppSummary?
        var children: [Node] = []

        init(_ kind: Kind) { self.kind = kind }
    }

    private let monitorGroup = Node(.group("Monitor"))
    private let rulesGroup = Node(.group("Rules"))
    private let appsGroup = Node(.group("Apps"))
    private let allConnections = Node(.allConnections)
    private let ruleNodes = RulesScope.allCases.map { Node(.rules($0)) }
    private let cleanUpNode = Node(.cleanUp)
    private let groupsNode = Node(.ruleGroups)
    private let blocklistsNode = Node(.blocklists)
    private let profilesNode = Node(.profiles)
    private let networksNode = Node(.networks)
    private let dnsNode = Node(.dns)
    private var appNodes: [String: Node] = [:]
    private var libraryNodes: [Node.Kind: Node] = [:]
    private var isReloading = false

    init(monitor: MonitorModel, state: FilterState, actions: RuleActions) {
        self.monitor = monitor
        self.state = state
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
        monitorGroup.children = [allConnections, dnsNode]
        rulesGroup.children = ruleNodes + [cleanUpNode, groupsNode, blocklistsNode, profilesNode, networksNode]
    }

    private var groups: [Node] { [monitorGroup, rulesGroup, appsGroup] }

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
        outlineView.registerForDraggedTypes([.string])
        outlineView.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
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

    /// The apps again, keeping what's chosen.
    func reload() {
        appsGroup.children = monitor.allApps.map { summary in
            let node = appNodes[summary.id] ?? Node(.app(summary.id))
            node.summary = summary
            appNodes[summary.id] = node
            return node
        }
        let alive = Set(monitor.allApps.map(\.id))
        appNodes = appNodes.filter { alive.contains($0.key) }
        let library = state.library
        groupsNode.children = library.groups.map { libraryNode(.ruleGroup($0.id)) }
        blocklistsNode.children = library.blocklists.map { libraryNode(.blocklist($0.id)) }
        profilesNode.children = library.profiles.map { libraryNode(.profile($0.id)) }
        isReloading = true
        outlineView.reloadData()
        for group in groups { outlineView.expandItem(group) }
        // A group, list or profile that's chosen shows inside its open parent.
        switch monitor.sidebar {
        case .group: outlineView.expandItem(groupsNode)
        case .blocklist: outlineView.expandItem(blocklistsNode)
        case .profile: outlineView.expandItem(profilesNode)
        default: break
        }
        select(monitor.sidebar)
        isReloading = false
    }

    private func select(_ item: SidebarItem) {
        let node: Node? = switch item {
        case .allConnections: allConnections
        case let .rules(scope): ruleNodes.first { $0.kind == .rules(scope) }
        case let .app(id): appNodes[id]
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
        let row = outlineView.row(forItem: node)
        if row >= 0, outlineView.selectedRow != row { outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return groups.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return groups[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        if case .group = node.kind { return true }
        return !node.children.isEmpty
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? Node).map { if case .group = $0.kind { true } else { false } } ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !self.outlineView(outlineView, isGroupItem: item)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        switch node.kind {
        case let .group(title):
            let cell = outlineView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("Header"), owner: self) as? NSTableCellView
                ?? Self.headerCell()
            cell.textField?.stringValue = title
            return cell
        case .allConnections:
            let cell = sidebarCell(outlineView)
            let open = monitor.totals.open
            cell.configure(title: "All Connections", image: NSImage(systemSymbolName: "network", accessibilityDescription: nil),
                           badge: open, symbol: true, spoken: open > 0 ? ["\(open) open"] : [])
            return cell
        case let .rules(scope):
            let cell = sidebarCell(outlineView)
            let count = switch scope {
            case .all: state.rules.count
            case .toReview: state.reviewCount
            case .temporary: state.temporaryCount
            case .recentChanges, .denied: state.rules.count { scope.includes($0) }
            }
            cell.configure(title: scope.title, image: NSImage(systemSymbolName: scope.symbol, accessibilityDescription: nil), badge: count,
                           symbol: true, badgeColor: scope == .toReview && count > 0 ? Theme.shieldTextNS : nil,
                           spoken: count > 0 ? [SidebarCell.count(count, "rule", "rules")] : [])
            return cell
        case .app:
            let cell = sidebarCell(outlineView)
            if let summary = node.summary {
                cell.configure(title: summary.identity.displayName, image: AppIcons.icon(for: summary.identity), badge: summary.openConnections,
                               symbol: false, spoken: summary.openConnections > 0 ? ["\(summary.openConnections) open"] : [])
                cell.toolTip = summary.identity.path
            }
            return cell
        default:
            let cell = sidebarCell(outlineView)
            configureLibraryCell(cell, node.kind)
            return cell
        }
    }

    /// Clean Up, the groups, the blocklists, the profiles, the networks, and each group, list and profile.
    private func configureLibraryCell(_ cell: SidebarCell, _ kind: Node.Kind) {
        let library = state.library
        let symbol = { (name: String) in NSImage(systemSymbolName: name, accessibilityDescription: nil) }
        cell.toolTip = nil
        switch kind {
        case .cleanUp:
            cell.configure(title: "Clean Up", image: symbol(SidebarSymbols.cleanUp), badge: 0, symbol: true)
        case .ruleGroups:
            cell.configure(title: "Rule Groups", image: symbol(SidebarSymbols.groups), badge: 0, symbol: true)
        case let .ruleGroup(id):
            guard let group = library.group(id) else { return }
            let failed = group.subscription?.lastError != nil
            let rules = state.rules.count { $0.groupID == id }
            cell.configure(title: group.name, image: symbol(SidebarSymbols.group(group)), badge: rules, symbol: true,
                           badgeColor: failed ? Theme.dangerNS : nil, dimmed: !group.isEnabled,
                           spoken: [rules > 0 ? SidebarCell.count(rules, "rule", "rules") : nil, group.isEnabled ? nil : "off",
                                    failed ? "update failed" : nil].compactMap { $0 })
            cell.toolTip = group.subscription?.lastError.map { "Couldn’t update: \($0)" }
        case .blocklists:
            cell.configure(title: "Blocklists", image: symbol(SidebarSymbols.blocklists), badge: 0, symbol: true)
        case let .blocklist(id):
            guard let list = library.blocklist(id) else { return }
            let failed = list.subscription.lastError != nil
            cell.configure(title: list.name, image: symbol(SidebarSymbols.blocklist), badge: 0, symbol: true,
                           badgeText: failed ? "!" : (list.entryCount > 0 ? SidebarCell.compact(list.entryCount) : nil),
                           badgeColor: failed ? Theme.dangerNS : nil, dimmed: !list.isEnabled,
                           spoken: [list.entryCount > 0 ? SidebarCell.count(list.entryCount, "entry", "entries") : nil, list.isEnabled ? nil : "off",
                                    failed ? "update failed" : nil].compactMap { $0 })
            cell.toolTip = list.subscription.lastError.map { "Couldn’t update: \($0)" }
        case .profiles:
            cell.configure(title: "Profiles", image: symbol(SidebarSymbols.profiles), badge: 0, symbol: true,
                           badgeText: state.activeProfile?.name, badgeColor: Theme.successNS,
                           spoken: state.activeProfile.map { ["\($0.name) is on"] } ?? [])
        case let .profile(id):
            guard let profile = library.profile(id) else { return }
            let isOn = state.settings.activeProfileID == id
            cell.configure(title: profile.name, image: symbol(isOn ? "checkmark.circle.fill" : SidebarSymbols.profile), badge: 0, symbol: true,
                           badgeText: isOn ? "On" : nil, badgeColor: Theme.successNS, spoken: isOn ? ["on"] : [])
        case .networks:
            let count = library.networks.count
            cell.configure(title: "Networks", image: symbol(SidebarSymbols.networks), badge: count, symbol: true,
                           spoken: count > 0 ? ["\(count) known"] : [])
            cell.toolTip = library.currentNetwork.map { "Now on \($0.name)" }
        case .dns:
            let on = state.settings.dns.isOn
            cell.configure(title: "DNS", image: symbol(SidebarSymbols.dns), badge: 0, symbol: true, badgeText: on ? nil : "Off",
                           spoken: on ? [] : ["off"])
            cell.toolTip = on ? "GuardDog’s DNS proxy answers every app’s lookups" : "GuardDog’s DNS proxy is off"
        default:
            break
        }
    }

    private func sidebarCell(_ outlineView: NSOutlineView) -> SidebarCell {
        outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: self) as? SidebarCell ?? SidebarCell()
    }

    private static func headerCell() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier("Header")
        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading, let node = outlineView.item(atRow: outlineView.selectedRow) as? Node else { return }
        switch node.kind {
        case .allConnections: monitor.sidebar = .allConnections
        case let .rules(scope): monitor.sidebar = .rules(scope)
        case let .app(id): monitor.sidebar = .app(id)
        case .cleanUp: monitor.sidebar = .cleanUp
        case .ruleGroups: monitor.sidebar = .groups
        case let .ruleGroup(id): monitor.sidebar = .group(id)
        case .blocklists: monitor.sidebar = .blocklists
        case let .blocklist(id): monitor.sidebar = .blocklist(id)
        case .profiles: monitor.sidebar = .profiles
        case let .profile(id): monitor.sidebar = .profile(id)
        case .networks: monitor.sidebar = .networks
        case .dns: monitor.sidebar = .dns
        case .group: break
        }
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

/// A sidebar row: an icon, a name, and a count of open connections at the end.
final class SidebarCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        imageView = icon
        textField = title
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badge.textColor = .secondaryLabelColor
        badge.alignment = .right
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        // The cell's own label says what the icon and the badge show.
        icon.setAccessibilityElement(false)
        badge.setAccessibilityElement(false)
        for view in [icon, title, badge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `spoken` is what VoiceOver says after the name, in words: the badge's count, and what its color and the dimmed
    /// name show ("off", "update failed").
    func configure(title text: String, image: NSImage?, badge count: Int, symbol: Bool, badgeText: String? = nil, badgeColor: NSColor? = nil,
                   dimmed: Bool = false, spoken: [String] = []) {
        title.stringValue = text
        title.textColor = dimmed ? .secondaryLabelColor : .labelColor
        icon.image = image
        icon.contentTintColor = symbol ? Theme.accentNS : nil
        icon.alphaValue = dimmed ? 0.5 : 1
        badge.stringValue = badgeText ?? (count > 0 ? "\(count)" : "")
        badge.textColor = badgeColor ?? .secondaryLabelColor
        setAccessibilityLabel(([text] + spoken).joined(separator: ", "))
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

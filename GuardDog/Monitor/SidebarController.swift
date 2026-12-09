import AppKit
import GuardDogKit

/// The sidebar: MONITOR (All Connections) and APPS (each app that has connected, with how many connections it has open).
/// Choosing an app shows only its connections.
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let monitor: MonitorModel
    let outlineView = NSOutlineView()

    /// A row of the sidebar. Rows are kept and reused by key, so the sidebar keeps what's chosen as it reloads.
    final class Node: NSObject {
        enum Kind: Equatable {
            case group(String)
            case allConnections
            case app(String)
        }

        let kind: Kind
        var summary: AppSummary?
        var children: [Node] = []

        init(_ kind: Kind) { self.kind = kind }
    }

    private let monitorGroup = Node(.group("Monitor"))
    private let appsGroup = Node(.group("Apps"))
    private let allConnections = Node(.allConnections)
    private var appNodes: [String: Node] = [:]
    private var isReloading = false

    init(monitor: MonitorModel) {
        self.monitor = monitor
        super.init(nibName: nil, bundle: nil)
        monitorGroup.children = [allConnections]
    }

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
        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
        reload()
        outlineView.expandItem(nil, expandChildren: true)
        select(monitor.sidebar)
        follow(self, read: { _ = $0.monitor.revision }, changed: { $0.reload() })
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
        isReloading = true
        outlineView.reloadData()
        outlineView.expandItem(monitorGroup)
        outlineView.expandItem(appsGroup)
        select(monitor.sidebar)
        isReloading = false
    }

    private func select(_ item: SidebarItem) {
        let node: Node? = switch item {
        case .allConnections: allConnections
        case let .app(id): appNodes[id]
        }
        guard let node else {
            // The app's connections have all gone: back to all of them.
            if case .app = item { monitor.sidebar = .allConnections }
            return
        }
        let row = outlineView.row(forItem: node)
        if row >= 0, outlineView.selectedRow != row { outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return 2 }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return index == 0 ? monitorGroup : appsGroup }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Node).map { if case .group = $0.kind { true } else { false } } ?? false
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
            cell.configure(title: "All Connections", image: NSImage(systemSymbolName: "network", accessibilityDescription: nil),
                           badge: monitor.totals.open, symbol: true)
            return cell
        case .app:
            let cell = sidebarCell(outlineView)
            if let summary = node.summary {
                cell.configure(title: summary.identity.displayName, image: AppIcons.icon(for: summary.identity), badge: summary.openConnections,
                               symbol: false)
                cell.toolTip = summary.identity.path
            }
            return cell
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
        case let .app(id): monitor.sidebar = .app(id)
        case .group: break
        }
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

    func configure(title text: String, image: NSImage?, badge count: Int, symbol: Bool) {
        title.stringValue = text
        icon.image = image
        icon.contentTintColor = symbol ? Theme.accentNS : nil
        badge.stringValue = count > 0 ? "\(count)" : ""
        setAccessibilityLabel(count > 0 ? "\(text), \(count) open" : text)
    }
}

import AppKit
import GuardDogKit

/// The connections, app by app: each app's row sums up its connections, and opens to show the hosts it reached. Each
/// row says how many connections there are and how many are open, how much was sent and received, and when it was last
/// active. Clicking a column's title orders the list by it.
final class ConnectionListController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation {
    let monitor: MonitorModel
    let settings: AppSettings
    let outlineView = NSOutlineView()

    /// A row: an app, or one of its hosts. Rows are kept by key and reused, so the list keeps what's open and chosen as
    /// it reloads.
    final class Row: NSObject {
        let id: String
        var app: AppSummary?
        var host: HostSummary?
        var hosts: [Row] = []

        init(id: String) { self.id = id }
    }

    enum Column: String, CaseIterable {
        case name, connections, sent, received, last

        var title: String {
            switch self {
            case .name: "App or Host"
            case .connections: "Connections"
            case .sent: "Sent"
            case .received: "Received"
            case .last: "Last Active"
            }
        }

        var order: TrafficOrder {
            switch self {
            case .name: .name
            case .connections: .connections
            case .sent, .received: .traffic
            case .last: .lastActivity
            }
        }
    }

    private var rows: [Row] = []
    private var appRows: [String: Row] = [:]
    private var hostRows: [String: Row] = [:]
    private var isReloading = false
    private var lastSidebar: SidebarItem?
    private let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    init(monitor: MonitorModel, settings: AppSettings) {
        self.monitor = monitor
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column == .name)
            switch column {
            // The name takes what the others leave: they fit beside it in the narrowest window.
            case .name:
                tableColumn.width = 200
                tableColumn.minWidth = 160
                tableColumn.resizingMask = [.autoresizingMask, .userResizingMask]
            case .connections:
                tableColumn.width = 100
                tableColumn.minWidth = 80
                tableColumn.resizingMask = .userResizingMask
            case .sent, .received:
                tableColumn.width = 80
                tableColumn.minWidth = 64
                tableColumn.resizingMask = .userResizingMask
            case .last:
                tableColumn.width = 96
                tableColumn.minWidth = 80
                tableColumn.resizingMask = .userResizingMask
            }
            if column != .name { tableColumn.headerCell.alignment = .right }
            outlineView.addTableColumn(tableColumn)
        }
        outlineView.outlineTableColumn = outlineView.tableColumns[0]
        outlineView.style = .inset
        outlineView.usesAlternatingRowBackgroundColors = true
        outlineView.rowHeight = 24
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outlineView.allowsMultipleSelection = false
        if MainWindowController.remembersLayout {
            outlineView.autosaveName = "GuardDogConnectionList"
            outlineView.autosaveTableColumns = true
        }
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(toggleRow(_:))
        outlineView.menu = makeContextMenu()
        outlineView.setAccessibilityLabel("Connections")
        if let column = Column.allCases.first(where: { $0.order == monitor.order }) {
            outlineView.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: column == .name)]
        }
        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        view = scroll
        reload()
        follow(self, read: { _ = $0.monitor.revision }, changed: { $0.reload() })
    }

    // MARK: Reloading

    /// The rows again, keeping what's open and chosen. Choosing an app in the sidebar opens its row.
    func reload() {
        let selected = monitor.selection
        rows = monitor.apps.map { app in
            let row = appRows[app.id] ?? Row(id: app.id)
            row.app = app
            row.hosts = app.hosts.map { host in
                let hostRow = hostRows[host.id] ?? Row(id: host.id)
                hostRow.host = host
                hostRow.app = app
                hostRows[host.id] = hostRow
                return hostRow
            }
            appRows[app.id] = row
            return row
        }
        let liveApps = Set(rows.map(\.id))
        let liveHosts = Set(rows.flatMap(\.hosts).map(\.id))
        appRows = appRows.filter { liveApps.contains($0.key) }
        hostRows = hostRows.filter { liveHosts.contains($0.key) }

        isReloading = true
        outlineView.reloadData()
        if monitor.sidebar != lastSidebar {
            lastSidebar = monitor.sidebar
            if case .app = monitor.sidebar, let row = rows.first { outlineView.expandItem(row) }
        }
        select(selected)
        isReloading = false
    }

    /// Opens an app's row, to show its hosts.
    func expand(appID: String) {
        if let row = appRows[appID] { outlineView.expandItem(row) }
    }

    /// How many rows show, apps and the hosts of the open ones.
    var visibleRowCount: Int { outlineView.numberOfRows }

    private func select(_ selection: MonitorSelection?) {
        guard let selection else {
            outlineView.deselectAll(nil)
            return
        }
        let row: Row? = switch selection {
        case let .app(id): appRows[id]
        case let .host(_, host): hostRows[host]
        }
        guard let row else {
            monitor.selection = nil
            outlineView.deselectAll(nil)
            return
        }
        let index = outlineView.row(forItem: row)
        if index >= 0 {
            outlineView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else if case .host = selection, let parent = row.app.flatMap({ appRows[$0.id] }) {
            // The host's app is closed: its app stays chosen.
            let parentIndex = outlineView.row(forItem: parent)
            if parentIndex >= 0 { outlineView.selectRowIndexes(IndexSet(integer: parentIndex), byExtendingSelection: false) }
        }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let row = item as? Row else { return rows.count }
        return row.host == nil ? row.hosts.count : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let row = item as? Row else { return rows[index] }
        return row.hosts[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let row = item as? Row else { return false }
        return row.host == nil && !row.hosts.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let key = outlineView.sortDescriptors.first?.key, let column = Column(rawValue: key) else { return }
        monitor.order = column.order
        settings.order = column.order
    }

    // MARK: Cells

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? Row, let identifier = tableColumn?.identifier, let column = Column(rawValue: identifier.rawValue) else { return nil }
        if column == .name {
            let cell = outlineView.makeView(withIdentifier: NameCell.identifier, owner: self) as? NameCell ?? NameCell()
            if let host = row.host {
                cell.configure(title: host.name, detail: hostDetail(host), image: hostImage(host), monospaced: IPAddress(host.name) != nil)
            } else if let app = row.app {
                cell.configure(title: app.identity.displayName, detail: appDetail(app), image: AppIcons.icon(for: app.identity), monospaced: false)
            }
            return cell
        }
        let cell = outlineView.makeView(withIdentifier: ValueCell.identifier, owner: self) as? ValueCell ?? ValueCell()
        let open = row.host?.openConnections ?? row.app?.openConnections ?? 0
        let total = row.host?.totalConnections ?? row.app?.totalConnections ?? 0
        switch column {
        case .connections:
            cell.configure(open > 0 ? "\(open) open · \(total)" : "\(total)", color: .labelColor)
        case .sent:
            cell.configure(ByteText.string(row.host?.sent ?? row.app?.sent ?? 0), color: .labelColor)
        case .received:
            cell.configure(ByteText.string(row.host?.received ?? row.app?.received ?? 0), color: .labelColor)
        case .last:
            let last = row.host?.lastActivity ?? row.app?.lastActivity ?? .distantPast
            cell.configure(open > 0 ? "Now" : relative.localizedString(for: last, relativeTo: Date()), color: open > 0 ? Theme.successNS : .secondaryLabelColor)
        case .name:
            break
        }
        return cell
    }

    private func appDetail(_ app: AppSummary) -> String {
        let hosts = app.hosts.count
        return "\(app.identity.signer.title) · \(hosts) \(hosts == 1 ? "host" : "hosts")"
    }

    private func hostDetail(_ host: HostSummary) -> String {
        var parts: [String] = []
        if host.direction == .incoming { parts.append("Incoming") }
        let ports = host.ports.prefix(3).map(String.init).joined(separator: ", ") + (host.ports.count > 3 ? "…" : "")
        parts.append(host.transports.map(\.title).joined(separator: "/") + " " + ports)
        if host.scope == .localNetwork { parts.append("Local network") }
        if let via = host.viaNames.first { parts.append("via " + via) }
        return parts.joined(separator: " · ")
    }

    private func hostImage(_ host: HostSummary) -> NSImage? {
        let symbol = host.direction == .incoming ? "arrow.down.left.circle" : (host.scope == .localNetwork ? "house" : "globe")
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    // MARK: Choosing

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading else { return }
        guard let row = outlineView.item(atRow: outlineView.selectedRow) as? Row else {
            monitor.selection = nil
            return
        }
        if let host = row.host, let app = row.app {
            monitor.selection = .host(app: app.id, host: host.id)
        } else if let app = row.app {
            monitor.selection = .app(app.id)
        }
    }

    @objc func toggleRow(_ sender: Any?) {
        let item = outlineView.item(atRow: outlineView.clickedRow)
        guard let row = item as? Row, row.host == nil else { return }
        if outlineView.isItemExpanded(row) { outlineView.collapseItem(row) } else { outlineView.expandItem(row) }
    }

    // MARK: Copying

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy Name", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy Address", action: #selector(copyAddress(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy Path", action: #selector(copyPath(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show in Finder", action: #selector(showInFinder(_:)), keyEquivalent: "")
        return menu
    }

    /// The row right-clicked, else the one chosen.
    private var targetRow: Row? {
        let index = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        return outlineView.item(atRow: index) as? Row
    }

    /// Edit ▸ Copy (⌘C): the host's name, or the app's.
    @objc func copy(_ sender: Any?) {
        guard let row = targetRow else { return }
        put(row.host?.name ?? row.app?.identity.displayName)
    }

    @objc func copyAddress(_ sender: Any?) {
        put(targetRow?.host?.addresses.joined(separator: "\n"))
    }

    @objc func copyPath(_ sender: Any?) {
        put(targetRow?.app?.identity.path)
    }

    @objc func showInFinder(_ sender: Any?) {
        guard let identity = targetRow?.app?.identity else { return }
        let path = identity.appPath ?? identity.path
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func put(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let row = targetRow else { return false }
        switch menuItem.action {
        case #selector(copyAddress(_:)): return row.host?.addresses.isEmpty == false
        case #selector(copyPath(_:)), #selector(showInFinder(_:)): return row.app?.identity.path.isEmpty == false
        default: return true
        }
    }
}

/// The first column: an icon, a name, and a line about it beside the name.
final class NameCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("NameCell")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        imageView = icon
        textField = title
        title.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 11)
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, title, detail] {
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
            detail.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(title text: String, detail line: String, image: NSImage?, monospaced: Bool) {
        title.stringValue = text
        title.font = monospaced ? Theme.codeFont(12.5) : .systemFont(ofSize: 13)
        detail.stringValue = line
        icon.image = image
        icon.contentTintColor = image?.isTemplate == true ? .secondaryLabelColor : nil
        setAccessibilityLabel("\(text), \(line)")
    }
}

/// A number, on the right of its column.
final class ValueCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ValueCell")
    private let field = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        textField = field
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        field.lineBreakMode = .byTruncatingHead
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ text: String, color: NSColor) {
        field.stringValue = text
        field.textColor = color
    }
}

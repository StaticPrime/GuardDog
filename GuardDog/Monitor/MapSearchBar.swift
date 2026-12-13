import AppKit
import GuardDogKit

/// Over the Map view's list: the Monitor's search, the same one the window header's field edits (so the two always
/// agree), with three menus at its right end: which way the connections go, what was decided about them, and the time
/// the list, the map and the chart cover. A softly filled rounded field on the page's panel, following the Mac's light or
/// dark, its edge orange while it has the keyboard. The direction's and the verdict's buttons are filled with GuardDog's
/// orange while they narrow what's shown; the time's says its time, and is filled only for From Now, a past page or a
/// range. ⌘F comes here while the Map view shows; Esc clears the search (and, with nothing in it, gives the list the
/// keyboard), as ↓ and Return do.
final class MapSearchBar: NSView, NSTextFieldDelegate {
    /// The three menus, in their order along the field.
    enum Kind: CaseIterable {
        case direction, verdict, time

        /// What VoiceOver calls its button, and its tooltip starts with.
        var name: String {
            switch self {
            case .direction: "Direction"
            case .verdict: "Verdict"
            case .time: "Time"
            }
        }
    }

    static let height: CGFloat = 30
    static let radius: CGFloat = 9
    /// What the field (and the order button beside it) is filled with: the panel, a shade darker or lighter. The search
    /// typed in it reads at 14.7:1 in light and 9.6:1 in dark, and its placeholder at 5:1 and 4.6:1.
    static let fill = Theme.dynamic(light: 0x1D1F21, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.08)
    static let fillNS = Theme.dynamicNS(light: 0x1D1F21, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.08)

    let monitor: MonitorModel
    let field = MapSearchTextField()
    private let magnifier = NSImageView()
    private let clearButton = NSButton()
    private(set) var buttons: [Kind: MapFilterButton] = [:]
    /// Whether the field has the keyboard: its edge turns orange.
    private var isEditing = false { didSet { if isEditing != oldValue { needsDisplay = true } } }

    init(monitor: MonitorModel) {
        self.monitor = monitor
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: Self.height))

        magnifier.image = AppIcons.symbol("magnifyingglass")
        magnifier.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        magnifier.contentTintColor = Theme.textTertiaryNS
        magnifier.setAccessibilityElement(false)
        addSubview(magnifier)

        field.delegate = self
        field.stringValue = monitor.search
        field.toolTip = "Search apps, hosts, addresses, ports, places and networks (⌘F). app:Safari, host:example.com, ip:, port:, city:, "
            + "country: and org: narrow a word; a leading - leaves out what matches."
        field.setAccessibilityLabel("Search")
        field.setAccessibilityHelp("Narrows the list and the map to the apps and hosts that match, as the window’s search does")
        field.onFocus = { [weak self] focused in self?.isEditing = focused }
        addSubview(field)

        clearButton.image = AppIcons.symbol("xmark.circle.fill")
        clearButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        clearButton.isBordered = false
        clearButton.imagePosition = .imageOnly
        clearButton.contentTintColor = Theme.textTertiaryNS
        clearButton.target = self
        clearButton.action = #selector(clearSearch)
        clearButton.toolTip = "Clear the Search (Esc)"
        clearButton.setAccessibilityLabel("Clear the Search")
        clearButton.refusesFirstResponder = true
        addSubview(clearButton)

        for kind in Kind.allCases {
            let button = MapFilterButton(name: kind.name)
            button.makeMenu = { [weak self] in self?.menu(for: kind) ?? NSMenu() }
            buttons[kind] = button
            addSubview(button)
        }
        field.nextKeyView = buttons[.direction]
        buttons[.direction]?.nextKeyView = buttons[.verdict]
        buttons[.verdict]?.nextKeyView = buttons[.time]

        updateSearch()
        updateButtons()
        follow(self, read: { _ = $0.monitor.search }, changed: { $0.updateSearch() })
        follow(self, read: { bar in
            let monitor = bar.monitor
            _ = (monitor.direction, monitor.verdict, monitor.page, monitor.pageEnd, monitor.chosenRange, monitor.fromNow)
        }, changed: { $0.updateButtons() })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    // MARK: Drawing and laying out

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: Self.radius - 0.75, yRadius: Self.radius - 0.75)
        Self.fillNS.setFill()
        shape.fill()
        guard isEditing else { return }
        Theme.accentNS.setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var right = bounds.maxX - 4
        for kind in Kind.allCases.reversed() {
            guard let button = buttons[kind] else { continue }
            let width = button.preferredWidth
            right -= width
            button.frame = NSRect(x: right, y: ((height - MapFilterButton.height) / 2).rounded(), width: width, height: MapFilterButton.height)
            right -= 2
        }
        right -= 3
        if !clearButton.isHidden {
            right -= 16
            clearButton.frame = NSRect(x: right, y: ((height - 16) / 2).rounded(), width: 16, height: 16)
            right -= 3
        }
        magnifier.frame = NSRect(x: 9, y: ((height - 14) / 2).rounded(), width: 14, height: 14)
        let fieldHeight = field.intrinsicContentSize.height
        field.frame = NSRect(x: 27, y: ((height - fieldHeight) / 2).rounded(), width: max(24, right - 27), height: fieldHeight)
    }

    /// A click on the field's edge or its magnifying glass starts typing, as in any search field.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }

    // MARK: The search

    /// ⌘F while the Map view shows: the keyboard to the field, its words chosen. False when it isn't on screen.
    @discardableResult func focus() -> Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return window.makeFirstResponder(field)
    }

    /// Typing: the Monitor's search, which narrows the list and the map at once, as the window header's field does.
    func controlTextDidChange(_ notification: Notification) {
        if monitor.search != field.stringValue { monitor.search = field.stringValue }
        updateClearButton()
    }

    /// Esc clears the search, or with nothing in it gives the list the keyboard; ↓ and Return give it the keyboard.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            if field.stringValue.isEmpty { giveListTheKeyboard() } else { clearSearch() }
            return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
            giveListTheKeyboard()
            return true
        default:
            return false
        }
    }

    @objc func clearSearch() {
        field.stringValue = ""
        monitor.search = ""
        updateClearButton()
    }

    /// The panel's list, beside the field in the panel.
    private func giveListTheKeyboard() {
        var ancestor = superview
        while let view = ancestor {
            if let list = Self.list(in: view) {
                window?.makeFirstResponder(list)
                return
            }
            ancestor = view.superview
        }
    }

    private static func list(in view: NSView) -> MapPanelOutlineView? {
        if let list = view as? MapPanelOutlineView { return list }
        for subview in view.subviews {
            if let list = list(in: subview) { return list }
        }
        return nil
    }

    /// The search changed elsewhere (the window header's field, Focus on This, a click on the map): the field shows it.
    private func updateSearch() {
        if field.stringValue != monitor.search { field.stringValue = monitor.search }
        updateClearButton()
    }

    private func updateClearButton() {
        let hidden = field.stringValue.isEmpty
        guard clearButton.isHidden != hidden else { return }
        clearButton.isHidden = hidden
        needsLayout = true
    }

    // MARK: The menus' buttons

    /// What each button shows and says, and whether it's filled: the menu narrows what's shown.
    private func updateButtons() {
        var resized = false
        for kind in Kind.allCases {
            guard let button = buttons[kind] else { continue }
            let width = button.preferredWidth
            button.update(symbol: symbol(for: kind), label: kind == .time ? timeLabel : nil, isOn: isOn(kind), value: value(for: kind))
            resized = resized || button.preferredWidth != width
        }
        if resized { needsLayout = true }
    }

    /// Whether a button is filled: one way only, one verdict; for the time, only what's easy to forget is on (From Now,
    /// a past page, a range dragged across the chart), not Show All or a "Last …", which its letters say.
    func isOn(_ kind: Kind) -> Bool {
        switch kind {
        case .direction: monitor.direction != nil
        case .verdict: monitor.verdict != .all
        case .time:
            switch MapTimeChoice.current(monitor) {
            case .fromNow?, nil: true
            case .all?, .last?: false
            }
        }
    }

    /// What a menu has chosen, in words: "Incoming", "Denied", "Last 10 minutes".
    func value(for kind: Kind) -> String {
        switch kind {
        case .direction:
            return Self.directionTitle(monitor.direction)
        case .verdict:
            return monitor.verdict.title
        case .time:
            switch MapTimeChoice.current(monitor) {
            case .all?: return "Show All"
            case let .last(page)?: return MonitorChartPanel.shown(page, endingAt: nil)
            case .fromNow?: return "From Now, since " + (monitor.fromNow ?? Date()).formatted(date: .omitted, time: .standard)
            case nil: return MonitorChartPanel.describe(monitor.timeRange)
            }
        }
    }

    /// The time in a few letters, beside the clock: "10m", "1h", "24h", "3d", "1w", "30d", "All", "Now"; a past page or a
    /// range dragged across the chart, which the menu doesn't offer, "Past" or "Range".
    var timeLabel: String {
        switch MapTimeChoice.current(monitor) {
        case .all?: "All"
        case let .last(page)?: page.shortTitle
        case .fromNow?: "Now"
        case nil: monitor.chosenRange != nil ? "Range" : "Past"
        }
    }

    private func symbol(for kind: Kind) -> String {
        switch kind {
        case .direction: Self.directionSymbol(monitor.direction)
        case .verdict: Self.verdictSymbol(monitor.verdict)
        case .time: monitor.fromNow != nil ? "stopwatch" : "clock"
        }
    }

    static func directionTitle(_ direction: FlowDirection?) -> String {
        switch direction {
        case nil: "Both Ways"
        case .incoming?: "Incoming"
        case .outgoing?: "Outgoing"
        }
    }

    static func directionSymbol(_ direction: FlowDirection?) -> String {
        switch direction {
        case nil: "arrow.left.arrow.right"
        case .incoming?: "arrow.down.left"
        case .outgoing?: "arrow.up.right"
        }
    }

    static func verdictSymbol(_ verdict: VerdictFilter) -> String {
        switch verdict {
        case .all: "shield.lefthalf.filled"
        case .allowed: "checkmark.circle"
        case .denied: "hand.raised"
        case .toReview: "tray.full"
        case .told: "bell"
        }
    }

    // MARK: The menus

    /// A menu, made as it opens, with a checkmark on what's chosen. Choosing what's chosen again lets go of it (both
    /// ways, any verdict); the time menu's choices each show their time.
    func menu(for kind: Kind) -> NSMenu {
        let menu = NSMenu(title: kind.name)
        menu.autoenablesItems = false
        let monitor = monitor
        func add(_ title: String, _ symbol: String?, on: Bool, _ action: @escaping () -> Void) {
            let item = closureMenuItem(title, action)
            item.image = symbol.flatMap(AppIcons.symbol)
            // From macOS 27, menus hide their items' images unless asked: these say which way, which verdict, From Now.
            if #available(macOS 27, *), item.image != nil { item.preferredImageVisibility = .visible }
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        switch kind {
        case .direction:
            add("Both Ways", Self.directionSymbol(nil), on: monitor.direction == nil) { monitor.direction = nil }
            menu.addItem(.separator())
            for direction in [FlowDirection.incoming, .outgoing] {
                add(Self.directionTitle(direction), Self.directionSymbol(direction), on: monitor.direction == direction) {
                    monitor.direction = monitor.direction == direction ? nil : direction
                }
            }
        case .verdict:
            for verdict in [VerdictFilter.all, .denied, .allowed, .toReview, .told] {
                if verdict == .denied || verdict == .told { menu.addItem(.separator()) }
                add(verdict.title, Self.verdictSymbol(verdict), on: monitor.verdict == verdict) {
                    monitor.verdict = monitor.verdict == verdict ? .all : verdict
                }
            }
        case .time:
            let current = MapTimeChoice.current(monitor)
            for choice in MapTimeChoice.menu {
                if choice == .last(.month) || choice == .fromNow { menu.addItem(.separator()) }
                add(choice.title, choice == .fromNow ? "stopwatch" : nil, on: current == choice) { choice.choose(in: monitor) }
            }
            // ⌘K, as in the View menu (shown here, and working while the menu is open).
            if let fromNow = menu.items.last {
                fromNow.keyEquivalent = "k"
                fromNow.keyEquivalentModifierMask = .command
            }
        }
        return menu
    }
}

/// A choice of the Map view's time menu.
enum MapTimeChoice: Hashable {
    /// Everything the history keeps: the chart's longest page, a year, ending now.
    case all
    /// The last `page` of time, ending now.
    case last(ChartPage)
    /// From Now (⌘K): only what happens from this moment on.
    case fromNow

    /// The menu's choices, in its order.
    static let menu: [MapTimeChoice] = [.all, .last(.month), .last(.week), .last(.threeDays), .last(.day), .last(.fiveHours), .last(.hour),
                                        .last(.tenMinutes), .last(.fiveMinutes), .last(.twoMinutes), .fromNow]

    var title: String {
        switch self {
        case .all: "Show All"
        case .fromNow: "From Now"
        case let .last(page):
            switch page {
            case .minute: "Last Minute"
            case .twoMinutes: "Last 2 Minutes"
            case .fiveMinutes: "Last 5 Minutes"
            case .tenMinutes: "Last 10 Minutes"
            case .hour: "Last Hour"
            case .fiveHours: "Last 5 Hours"
            case .day: "Last 24 Hours"
            case .threeDays: "Last 3 Days"
            case .week: "Last Week"
            case .month: "Last 30 Days"
            case .year: "Last 52 Weeks"
            }
        }
    }

    /// What the time menu shows chosen: From Now, else the page shown if it ends now (the year's is Show All). Nil for a
    /// past page or a range dragged across the chart, which the menu doesn't offer.
    static func current(_ monitor: MonitorModel) -> MapTimeChoice? {
        if monitor.fromNow != nil { return .fromNow }
        guard monitor.pageEnd == nil, monitor.chosenRange == nil else { return nil }
        return monitor.page == .year ? .all : .last(monitor.page)
    }

    /// Shows its time, through the chart's page (so the chart under the list shows it too). From Now chosen again shows
    /// everything again.
    func choose(in monitor: MonitorModel) {
        switch self {
        case .all: monitor.showLast(.year)
        case let .last(page): monitor.showLast(page)
        case .fromNow: monitor.toggleFromNow()
        }
    }
}

/// The field the search is typed in: borderless, in the bar's rounded field.
final class MapSearchTextField: NSTextField {
    /// Called as it gets or loses the keyboard.
    var onFocus: ((Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 12.5)
        textColor = Theme.textPrimaryNS
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        placeholderAttributedString = NSAttributedString(string: "Search", attributes: [
            .foregroundColor: Theme.textTertiaryNS, .font: NSFont.systemFont(ofSize: 12.5),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?(true) }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus?(false)
    }

    /// Whether the keyboard is in it (in its field editor).
    var isTyping: Bool {
        guard let editor = window?.firstResponder as? NSTextView else { return false }
        return editor.delegate === self
    }
}

/// One of the search field's menus: its icon (and for the time, a few letters), filled with GuardDog's orange while its
/// choice is on (see `MapSearchBar.isOn`). A click, Space or VoiceOver's press opens the menu under it.
final class MapFilterButton: NSButton {
    static let height: CGFloat = 20
    /// Called each time the menu opens, so it shows what's chosen now.
    var makeMenu: () -> NSMenu = { NSMenu() }
    private(set) var isOn = false
    private(set) var label: String?
    private var symbolName = ""
    private var hovering = false { didSet { if hovering != oldValue { updateBackground() } } }
    private let name: String

    init(name: String) {
        self.name = name
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: Self.height))
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        title = ""
        wantsLayer = true
        layer?.cornerCurve = .continuous
        target = self
        action = #selector(openMenu)
        setAccessibilityRole(.menuButton)
        setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Its width: the icon's room, and the label's.
    var preferredWidth: CGFloat {
        guard let label, !label.isEmpty else { return 22 }
        let text = (label as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 10.5)]).width
        return (14 + 3 + text + 13).rounded(.up)
    }

    func update(symbol: String, label: String?, isOn: Bool, value: String) {
        if symbol != symbolName {
            symbolName = symbol
            image = AppIcons.symbol(symbol)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        }
        self.label = label
        title = label ?? ""
        imagePosition = label == nil ? .imageOnly : .imageLeading
        self.isOn = isOn
        contentTintColor = isOn ? Theme.onAccentNS : Theme.textSecondaryNS
        toolTip = "\(name): \(value)"
        setAccessibilityValue(value)
        setAccessibilityHelp("Opens the \(name.lowercased()) menu")
        updateBackground()
    }

    private func updateBackground() {
        let color: NSColor = isOn ? (hovering ? Theme.accentFillNS.withAlphaComponent(0.88) : Theme.accentFillNS)
            : hovering ? Self.hoverNS : .clear
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = color.cgColor }
    }

    private static let hoverNS = Theme.dynamicNS(light: 0x1D1F21, dark: 0xE4E6E8, lightAlpha: 0.08, darkAlpha: 0.12)

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// The menu opens as the button is pressed, as a pop-up button's does.
    override func mouseDown(with event: NSEvent) {
        openMenu()
    }

    @objc func openMenu() {
        let menu = makeMenu()
        hovering = false
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
    }
}

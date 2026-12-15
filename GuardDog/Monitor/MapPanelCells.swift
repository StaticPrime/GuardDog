import AppKit
import GuardDogKit

/// A row of the Map view's panel: the app's icon (or a globe for a host), its name, its badges, its traffic and its
/// allow-or-deny control.
final class MapPanelCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("MapPanelCell")

    /// A small mark beside the name, an icon (the panel is narrow): an extension, a blocklist, the developer's
    /// explanation. One with a word says it beside its icon too, while the row's whole name fits with it. One with a menu
    /// opens it when clicked.
    struct Badge {
        var symbol: String
        var tint: NSColor
        var help: String
        var spoken: String
        /// What it is in a word ("Blocklist"), shown when there's room.
        var word: String? = nil
        var menu: (() -> NSMenu?)?
    }

    /// What a row shows.
    struct Content {
        var title: String
        /// A few words after the name, smaller: how many programs macOS's row has.
        var detail: String? = nil
        var isHost: Bool
        var monospaced: Bool
        var image: NSImage?
        var badges: [Badge]
        /// Live: the last few seconds' rates, oldest first, as shares of the busiest; nil while the history shows.
        var samples: [RateSample]?
        /// While the history shows: the row's data sent and received, as shares of the busiest row's.
        var totals: RateSample
        /// The figures beside the meter: sent over received.
        var figures: (sent: String, received: String)
        var traffic: String
        var toggle: RuleToggleState
        var canDecide: Bool
        /// What a press of the control does.
        var flipAction: RuleAction
        var allowLabel: String
        var denyLabel: String
        /// What the control shows, in words, when the state's own don't fit the row.
        var toggleExplanation: String? = nil
    }

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let badgeStack = NSStackView()
    private var badgeViews: [RowBadge] = []
    private var badges: [Badge] = []
    let meter = TrafficSparkView()
    private let figures = NSTextField(labelWithString: "")
    let toggle = RuleToggle()
    private var iconSize: NSLayoutConstraint?
    private var meterToFigures: NSLayoutConstraint?
    private var meterToToggle: NSLayoutConstraint?
    private var showsFigures = false
    private var spoken = ""

    /// Wide enough for the figures beside the meter (the panel can be widened).
    static let figuresWidth: CGFloat = 290

    /// The row's gaps and widths, left to right: the constraints lay it out with them, and the badges' words are fitted
    /// with them.
    private enum Metrics {
        static let lead: CGFloat = 1
        static let afterIcon: CGFloat = 5
        static let beforeBadges: CGFloat = 3
        static let beforeMeter: CGFloat = 5
        static let beforeFigures: CGFloat = 4
        static let figures: CGFloat = 52
        static let beforeToggle: CGFloat = 6
        static let trail: CGFloat = 3
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        imageView = icon
        textField = title
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        icon.setAccessibilityElement(false)
        icon.imageScaling = .scaleProportionallyUpOrDown
        badgeStack.orientation = .horizontal
        badgeStack.spacing = 3
        badgeStack.detachesHiddenViews = true
        badgeStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeStack.setHuggingPriority(.required, for: .horizontal)
        figures.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        figures.alignment = .right
        figures.maximumNumberOfLines = 2
        figures.lineBreakMode = .byClipping
        figures.setAccessibilityElement(false)
        figures.isHidden = true
        meter.setAccessibilityElement(false)
        for view in [icon, title, badgeStack, meter, figures, toggle] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let iconSize = icon.widthAnchor.constraint(equalToConstant: 18)
        self.iconSize = iconSize
        meterToFigures = meter.trailingAnchor.constraint(equalTo: figures.leadingAnchor, constant: -Metrics.beforeFigures)
        let meterToToggle = meter.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -Metrics.beforeToggle)
        self.meterToToggle = meterToToggle
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.lead),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconSize,
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.afterIcon),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeStack.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: Metrics.beforeBadges),
            badgeStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeStack.trailingAnchor.constraint(lessThanOrEqualTo: meter.leadingAnchor, constant: -Metrics.beforeMeter),
            meter.centerYAnchor.constraint(equalTo: centerYAnchor),
            meter.widthAnchor.constraint(equalToConstant: TrafficSparkView.width),
            meter.heightAnchor.constraint(equalToConstant: 16),
            meterToToggle,
            figures.widthAnchor.constraint(equalToConstant: Metrics.figures),
            figures.centerYAnchor.constraint(equalTo: centerYAnchor),
            figures.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -Metrics.beforeToggle),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.trail),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggle.widthAnchor.constraint(equalToConstant: RuleToggle.size.width),
            toggle.heightAnchor.constraint(equalToConstant: RuleToggle.size.height),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// What the row last showed: each part is set again only when it changes (the panel draws its rows again twice a
    /// second, mostly with the same names and pictures).
    private var shownTitle: (title: String, detail: String?, isHost: Bool, monospaced: Bool)?
    private var shownFigures: (sent: String, received: String)?

    private static let appFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let hostFont = NSFont.systemFont(ofSize: 12)
    private static let addressFont = Theme.codeFont(11.5)
    private static let detailFont = NSFont.systemFont(ofSize: 10.5)
    private static let figuresFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
    private static let truncating: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return paragraph
    }()
    private static let figuresParagraph: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        paragraph.maximumLineHeight = 11
        return paragraph
    }()

    func configure(_ content: Content) {
        if shownTitle.map({ $0 != (content.title, content.detail, content.isHost, content.monospaced) }) ?? true {
            shownTitle = (content.title, content.detail, content.isHost, content.monospaced)
            let titleFont = content.monospaced ? Self.addressFont : content.isHost ? Self.hostFont : Self.appFont
            title.font = titleFont
            title.textColor = .labelColor
            title.lineBreakMode = content.isHost ? .byTruncatingMiddle : .byTruncatingTail
            if let detail = content.detail {
                let text = NSMutableAttributedString(string: content.title, attributes: [.font: titleFont, .foregroundColor: NSColor.labelColor,
                                                                                        .paragraphStyle: Self.truncating])
                text.append(NSAttributedString(string: "  " + detail, attributes: [.font: Self.detailFont, .foregroundColor: NSColor.secondaryLabelColor,
                                                                                  .paragraphStyle: Self.truncating]))
                title.attributedStringValue = text
            } else {
                title.stringValue = content.title
            }
        }
        if icon.image !== content.image {
            icon.image = content.image
            icon.contentTintColor = content.image?.isTemplate == true ? .secondaryLabelColor : nil
        }
        iconSize?.constant = content.isHost ? 14 : 18
        badges = content.badges
        showBadges()
        meter.show(samples: content.samples, totals: content.totals)
        if meter.toolTip != content.traffic {
            meter.toolTip = content.traffic
            figures.toolTip = content.traffic
        }
        if shownFigures.map({ $0 != content.figures }) ?? true {
            shownFigures = content.figures
            let figureText = NSMutableAttributedString()
            figureText.append(NSAttributedString(string: content.figures.sent + "\n", attributes: [.font: Self.figuresFont, .foregroundColor: Theme.accentTextNS,
                                                                                                  .paragraphStyle: Self.figuresParagraph]))
            figureText.append(NSAttributedString(string: content.figures.received, attributes: [.font: Self.figuresFont, .foregroundColor: Theme.shieldTextNS,
                                                                                                .paragraphStyle: Self.figuresParagraph]))
            figures.attributedStringValue = figureText
        }
        toggle.configure(content.toggle, canDecide: content.canDecide, flipAction: content.flipAction, allowLabel: content.allowLabel,
                         denyLabel: content.denyLabel, explanation: content.toggleExplanation)
        // The row, as VoiceOver reads it ("macOS, 12 programs, …"); the control is its own element, saying what it does.
        let spoken = ([content.title] + [content.detail].compactMap { $0 } + content.badges.map(\.spoken) + [content.traffic, content.toggle.title])
            .joined(separator: ", ")
        if spoken != self.spoken {
            self.spoken = spoken
            setAccessibilityLabel(spoken)
        }
    }

    /// The figures show while the panel is wide enough, and the badges' words while the name fits beside them.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let wide = bounds.width >= Self.figuresWidth
        if wide != showsFigures {
            showsFigures = wide
            figures.isHidden = !wide
            meterToToggle?.isActive = !wide
            meterToFigures?.isActive = wide
        }
        if bounds.width != oldSize.width { showBadges() }
        super.resizeSubviews(withOldSize: oldSize)
    }

    /// Whether the badges' words fit: the whole name, then every badge with its word, between the icon and the meter.
    /// Worked out from the row's width rather than while it's laid out, which a badge changing size would upset.
    private var badgeWordsFit: Bool {
        guard badges.contains(where: { $0.word != nil }), bounds.width > 0 else { return false }
        let toggleStart = bounds.width - Metrics.trail - RuleToggle.size.width
        let meterEnd = bounds.width >= Self.figuresWidth ? toggleStart - Metrics.beforeToggle - Metrics.figures - Metrics.beforeFigures
            : toggleStart - Metrics.beforeToggle
        let titleStart = Metrics.lead + (iconSize?.constant ?? 18) + Metrics.afterIcon
        let room = meterEnd - TrafficSparkView.width - Metrics.beforeMeter - Metrics.beforeBadges - titleStart
        let badgesWidth = badges.reduce(0) { $0 + RowBadge.width($1.word ?? "", symbol: $1.symbol) } + CGFloat(badges.count - 1) * badgeStack.spacing
        return ceil(title.intrinsicContentSize.width) + badgesWidth <= room
    }

    private func showBadges() {
        while badgeViews.count < badges.count {
            let view = RowBadge()
            badgeViews.append(view)
            badgeStack.addArrangedSubview(view)
        }
        let words = badgeWordsFit
        for (index, view) in badgeViews.enumerated() {
            guard index < badges.count else {
                view.isHidden = true
                view.menuProvider = nil
                continue
            }
            let badge = badges[index]
            view.isHidden = false
            view.configure(words ? badge.word ?? "" : "", symbol: badge.symbol, tint: badge.tint, help: badge.help, spoken: badge.spoken)
            view.menuProvider = badge.menu
            view.isEmphasized = backgroundStyle == .emphasized
        }
    }

    /// The words of the badges on screen, for the self-test.
    var badgeTexts: [String] { badgeViews.filter { !$0.isHidden }.compactMap { $0.accessibilityLabel() } }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            for view in badgeViews { view.isEmphasized = backgroundStyle == .emphasized }
            title.textColor = .labelColor
        }
    }
}

/// A row's traffic, small: while live, a bar for each of the last few seconds, data sent above the line in orange and
/// received below it in blue (as the chart draws them); while the history shows, two bars for what was sent and
/// received in the time shown.
final class TrafficSparkView: NSView {
    /// How many seconds the bars cover, and how wide the meter is.
    static let samples = 10
    static let width = CGFloat(samples) * 3 - 1

    /// Shares (0…1) of the busiest, oldest first; nil: show `totals`.
    private var samples: [RateSample]?
    private var totals = RateSample.zero

    func show(samples: [RateSample]?, totals: RateSample) {
        guard samples != self.samples || totals != self.totals else { return }
        self.samples = samples
        self.totals = totals
        needsDisplay = true
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let middle = (bounds.height / 2).rounded()
        let half = middle - 1
        guard let samples else {
            // The history: two bars, sent above received.
            let width = bounds.width
            NSColor.tertiaryLabelColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: middle + 1, width: width, height: 4), xRadius: 2, yRadius: 2).fill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: middle - 5, width: width, height: 4), xRadius: 2, yRadius: 2).fill()
            if totals.sent > 0 {
                Theme.sentNS.setFill()
                NSBezierPath(roundedRect: NSRect(x: 0, y: middle + 1, width: max(3, width * totals.sent), height: 4), xRadius: 2, yRadius: 2).fill()
            }
            if totals.received > 0 {
                Theme.receivedNS.setFill()
                NSBezierPath(roundedRect: NSRect(x: 0, y: middle - 5, width: max(3, width * totals.received), height: 4), xRadius: 2, yRadius: 2).fill()
            }
            return
        }
        // The line, then a bar a second, the newest on the right.
        NSColor.tertiaryLabelColor.withAlphaComponent(0.25).setFill()
        NSRect(x: 0, y: middle - 0.5, width: bounds.width, height: 1).fill()
        let count = Self.samples
        for (offset, sample) in samples.suffix(count).reversed().enumerated() {
            let x = bounds.width - CGFloat(offset + 1) * 3 + 1
            guard x >= 0 else { break }
            if sample.sent > 0 {
                Theme.sentNS.setFill()
                NSRect(x: x, y: middle + 0.5, width: 2, height: max(1, (half * sample.sent).rounded())).fill()
            }
            if sample.received > 0 {
                Theme.receivedNS.setFill()
                let height = max(1, (half * sample.received).rounded())
                NSRect(x: x, y: middle - 0.5 - height, width: 2, height: height).fill()
            }
        }
    }
}

/// The panel's list: Space flips the chosen row's control, Escape lets go of the row, and clicking the chosen row again
/// lets go of it too. Clicks on a row's control or a badge go to them.
final class MapPanelOutlineView: ChoosingOutlineView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clickLetsGo = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Space: the chosen rows' controls flip.
    var onSpace: (() -> Void)?
    /// ⌘C: the chosen rows' names.
    var onCopy: (() -> Void)?
    /// The list is back on screen.
    var onUnhide: (() -> Void)?

    override func viewDidUnhide() {
        super.viewDidUnhide()
        onUnhide?()
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        if event.charactersIgnoringModifiers == " ", modifiers.isEmpty, !selectedRowIndexes.isEmpty {
            onSpace?()
            return
        }
        if event.keyCode == 53, modifiers.isEmpty {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        deselectAll(nil)
    }

    /// The row's control and badges take their clicks.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if responder is RuleToggle || responder is RowBadge { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    @objc func copy(_ sender: Any?) {
        onCopy?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return !selectedRowIndexes.isEmpty }
        return super.validateUserInterfaceItem(item)
    }
}

/// The panel's list's scroll view: knows whether the pointer is over the list, so its rows can keep their places while
/// it is, and says when it leaves.
final class MapPanelScrollView: NSScrollView {
    /// The pointer left the list.
    var onPointerExit: (() -> Void)?
    #if DEBUG
    /// For the self-test: the pointer taken to be over the list (or not), wherever it is.
    var pointerInsideForTest: Bool?
    #endif

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerExit?()
    }

    /// Whether the pointer is over the list, with nothing in front of it there (another window, a menu). Asked as the
    /// list reloads rather than kept from the tracking area's events, which a window closing or a menu opening can leave
    /// unsaid.
    var isPointerInside: Bool {
        #if DEBUG
        if let pointerInsideForTest { return pointerInsideForTest }
        // The self-test and snapshots: not wherever the person's own pointer happens to be.
        if DebugLaunchOptions.isAutomated { return false }
        #endif
        guard let window, window.isVisible, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        let mouse = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0) == window.windowNumber else { return false }
        return bounds.contains(convert(window.convertPoint(fromScreen: mouse), from: nil))
    }
}

import AppKit
import GuardDogKit

/// GuardDog's allow-or-deny control, on each row of the Map view's panel: a small capsule with ✗ on the left and ✓ on
/// the right. The side that decides the row's connections is filled: ✓ in green for allowed, ✗ in red for denied (a
/// hand for a blocklist, ! for code that changed). Neither side filled: no rule yet. Both lightly tinted: some of each.
/// To review: the side in the to-review blue, with a dashed edge. Waiting for an answer: an orange edge that pulses.
/// Clicking ✗ denies and clicking ✓ allows; VoiceOver's press, like Space in the panel, flips it.
final class RuleToggle: NSControl {
    static let size = NSSize(width: 44, height: 20)

    private(set) var toggleState: RuleToggleState = .unset(asks: false)
    /// Whether a rule can be made for the row (not for a program that couldn't be identified).
    private(set) var isDecidable = true
    /// What was chosen: Allow (✓) or Deny (✗).
    var onChoose: ((RuleAction) -> Void)?
    /// "Allow Safari", "Deny example.com for Safari": what each side does, in words.
    private var allowLabel = ""
    private var denyLabel = ""
    /// What a press does (VoiceOver's, or Space in the panel).
    private(set) var flipAction: RuleAction = .allow
    /// What it is and why, when the state's own words don't fit the row (macOS's, which stands for its programs).
    private var explanation: String?
    private var hovered: RuleAction?
    private var pressed: RuleAction?
    private var trackingArea: NSTrackingArea?

    /// Glyphs on a filled side: white in light, dark in dark, so they read on the green, red and blue.
    private static let onFill = Theme.dynamicNS(light: 0xFFFFFF, dark: 0x1C1D20)

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        focusRingType = .none
        refusesFirstResponder = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { Self.size }
    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    func configure(_ state: RuleToggleState, canDecide: Bool, flipAction: RuleAction, allowLabel: String, denyLabel: String,
                   explanation: String? = nil) {
        let changed = state != toggleState || canDecide != isDecidable
        toggleState = state
        isDecidable = canDecide
        self.flipAction = flipAction
        self.allowLabel = allowLabel
        self.denyLabel = denyLabel
        self.explanation = explanation
        let words = explanation ?? state.explanation
        toolTip = canDecide ? words + " Click ✓ to allow, ✗ to deny." : words
        if changed { needsDisplay = true }
        // Waiting for an answer: the control pulses.
        if state == .waiting {
            if layer?.animation(forKey: "pulse") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1
                pulse.toValue = 0.4
                pulse.duration = 0.8
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                layer?.add(pulse, forKey: "pulse")
            }
        } else {
            layer?.removeAnimation(forKey: "pulse")
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = frame.height / 2
        let capsule = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        let middle = frame.midX
        let denySide = NSRect(x: frame.minX, y: frame.minY, width: middle - frame.minX, height: frame.height)
        let allowSide = NSRect(x: middle, y: frame.minY, width: frame.maxX - middle, height: frame.height)
        let faded: CGFloat = isDecidable ? 1 : 0.45

        NSGraphicsContext.saveGraphicsState()
        capsule.addClip()
        NSColor.tertiaryLabelColor.withAlphaComponent(0.14 * faded).setFill()
        frame.fill()
        let look = self.look
        if let fill = look.denyFill {
            fill.withAlphaComponent(fill.alphaComponent * faded).setFill()
            denySide.fill()
        }
        if let fill = look.allowFill {
            fill.withAlphaComponent(fill.alphaComponent * faded).setFill()
            allowSide.fill()
        }
        // The side under the pointer, or pressed, darkens: it's what a click does.
        for (side, rect) in [(RuleAction.deny, denySide), (.allow, allowSide)] where isDecidable && (hovered == side || pressed == side) {
            NSColor.labelColor.withAlphaComponent(pressed == side ? 0.16 : 0.08).setFill()
            rect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // The edge: dashed blue to review, orange while waiting.
        capsule.lineWidth = look.edgeWidth
        if look.dashedEdge { capsule.setLineDash([2.5, 1.5], count: 2, phase: 0) }
        look.edge.withAlphaComponent(look.edge.alphaComponent * faded).setStroke()
        capsule.stroke()
        if look.denyFill == nil, look.allowFill == nil {
            NSColor.separatorColor.withAlphaComponent(faded).setFill()
            NSRect(x: middle - 0.5, y: frame.minY + 4, width: 1, height: frame.height - 8).fill()
        }
        glyph(look.denySymbol, color: look.denyGlyph.withAlphaComponent(faded), in: denySide.offsetBy(dx: 1.5, dy: 0))
        glyph(look.allowSymbol, color: look.allowGlyph.withAlphaComponent(faded), in: allowSide.offsetBy(dx: -1.5, dy: 0))
    }

    private func glyph(_ symbol: String, color: NSColor, in rect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold).applying(.init(hierarchicalColor: color))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        let size = image.size
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }

    /// How a state is drawn: each side's fill and glyph, and the edge.
    private struct Look {
        var denyFill: NSColor?
        var allowFill: NSColor?
        var denySymbol = "xmark"
        var allowSymbol = "checkmark"
        var denyGlyph: NSColor = Theme.textTertiaryNS
        var allowGlyph: NSColor = Theme.textTertiaryNS
        var edge: NSColor = .separatorColor
        var edgeWidth: CGFloat = 1
        var dashedEdge = false
    }

    private var look: Look {
        var look = Look()
        switch toggleState {
        case .unset:
            break
        case let .allowed(review):
            look.allowFill = review ? Theme.shieldNS : Theme.allowedNS
            look.allowGlyph = Self.onFill
            if review { look.edge = Theme.shieldNS; look.dashedEdge = true }
        case let .denied(review):
            look.denyFill = review ? Theme.shieldNS : Theme.deniedNS
            look.denyGlyph = Self.onFill
            if review { look.edge = Theme.shieldNS; look.dashedEdge = true }
        case .blocklisted:
            look.denyFill = Theme.deniedNS
            look.denyGlyph = Self.onFill
            look.denySymbol = "hand.raised.fill"
        case .codeChanged:
            look.denyFill = Theme.deniedNS
            look.denyGlyph = Self.onFill
            look.denySymbol = "exclamationmark"
        case let .mixed(allowed, denied, _):
            if denied > 0 {
                look.denyFill = Theme.deniedNS.withAlphaComponent(0.26)
                look.denyGlyph = Theme.deniedNS
            }
            if allowed > 0 {
                look.allowFill = Theme.allowedNS.withAlphaComponent(0.26)
                look.allowGlyph = Theme.allowedNS
            }
        case .waiting:
            look.edge = Theme.accentNS
            look.edgeWidth = 1.5
            look.denyGlyph = Theme.accentTextNS
            look.allowGlyph = Theme.accentTextNS
        case .exempt:
            look.allowFill = Theme.allowedNS.withAlphaComponent(0.55)
            look.allowGlyph = Self.onFill
            look.allowSymbol = "lock.fill"
        }
        return look
    }

    // MARK: Clicking

    /// The side a point is on.
    private func side(at point: NSPoint) -> RuleAction {
        point.x < bounds.midX ? .deny : .allow
    }

    override func mouseDown(with event: NSEvent) {
        guard isDecidable, isEnabled, let window else { return }
        let side = self.side(at: convert(event.locationInWindow, from: nil))
        pressed = side
        needsDisplay = true
        var inside = true
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let point = convert(next.locationInWindow, from: nil)
            inside = bounds.contains(point) && self.side(at: point) == side
            pressed = inside ? side : nil
            needsDisplay = true
            if next.type == .leftMouseUp { break }
        }
        pressed = nil
        needsDisplay = true
        if inside { choose(side) }
    }

    /// Allow or deny, unless that's what the row is already.
    func choose(_ action: RuleAction) {
        guard isDecidable else { return }
        switch (action, toggleState.side) {
        case (.allow, .allow), (.deny, .deny): return
        default: onChoose?(action)
        }
    }

    /// Space in the panel, and VoiceOver's press: allows what's denied or undecided, denies what's allowed.
    func flip() {
        choose(flipAction)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let side = self.side(at: convert(event.locationInWindow, from: nil))
        if hovered != side {
            hovered = side
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hovered != nil {
            hovered = nil
            needsDisplay = true
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    /// What pressing it does: "Allow Safari", "Deny example.com for Safari".
    override func accessibilityLabel() -> String? { flipAction == .allow ? allowLabel : denyLabel }
    override func accessibilityValue() -> Any? { toggleState.title }
    override func accessibilityHelp() -> String? { explanation ?? toggleState.explanation }
    override func isAccessibilityEnabled() -> Bool { isDecidable }

    override func accessibilityPerformPress() -> Bool {
        guard isDecidable else { return false }
        flip()
        return true
    }

    /// Either way, whatever the row is now.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard isDecidable else { return nil }
        return [(allowLabel, RuleAction.allow), (denyLabel, .deny)].map { name, action in
            NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.choose(action)
                return true
            }
        }
    }
}

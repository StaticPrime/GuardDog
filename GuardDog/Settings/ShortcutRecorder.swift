import AppKit
import GuardDogKit
import SwiftUI

/// A box that records a keyboard shortcut (Settings ▸ Menu Bar): click it and press the keys. Esc stops recording,
/// Delete clears the shortcut, and so does the box's clear button. Keys that would take a plain key from every app, or
/// that macOS keeps for itself, aren't taken: a beep says so, and the box keeps listening.
struct ShortcutRecorder: NSViewRepresentable {
    @Binding var shortcut: HotKey?
    /// What the shortcut does, for VoiceOver: "Open or close the panel".
    let name: String

    func makeNSView(context: Context) -> ShortcutRecorderView {
        let view = ShortcutRecorderView()
        update(view)
        return view
    }

    func updateNSView(_ view: ShortcutRecorderView, context: Context) {
        update(view)
    }

    private func update(_ view: ShortcutRecorderView) {
        view.name = name
        view.shortcut = shortcut
        let binding = $shortcut
        view.onChange = { binding.wrappedValue = $0 }
    }
}

/// The recorder's box: it takes the keyboard while it records, so the keys pressed don't reach the menus.
final class ShortcutRecorderView: NSView {
    var shortcut: HotKey? { didSet { if shortcut != oldValue { changed() } } }
    var name = "" { didSet { if name != oldValue { changed() } } }
    var onChange: ((HotKey?) -> Void)?
    private(set) var isRecording = false { didSet { if isRecording != oldValue { changed() } } }
    /// The modifier keys held while recording, shown before a key is pressed.
    private var held: HotKey.Modifiers = []
    private let clear = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        clear.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
        clear.isBordered = false
        clear.imageScaling = .scaleProportionallyDown
        clear.contentTintColor = .tertiaryLabelColor
        clear.target = self
        clear.action = #selector(clearShortcut)
        addSubview(clear)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        changed()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: 160, height: 22) }
    override var acceptsFirstResponder: Bool { true }
    /// Reached with Tab only while the keyboard reaches every control (Keyboard navigation in System Settings), as
    /// buttons are; so it's never the control a window starts with.
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).fill() }

    override func layout() {
        super.layout()
        let side: CGFloat = 14
        clear.frame = NSRect(x: bounds.maxX - side - 5, y: (bounds.height - side) / 2, width: side, height: side)
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        held = []
        return true
    }

    /// A click starts recording; another stops it.
    override func mouseDown(with event: NSEvent) {
        if isRecording {
            stop()
        } else {
            start()
        }
    }

    private func start() {
        window?.makeFirstResponder(self)
        isRecording = window?.firstResponder === self
    }

    /// Keys with ⌘ come here before they reach the menus: while recording, they're the shortcut.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            // Reached with Tab: Space or Return starts recording, as they press a button.
            if event.keyCode == 0x31 || event.keyCode == 0x24 { start() } else { super.keyDown(with: event) }
            return
        }
        record(event)
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else { return super.flagsChanged(with: event) }
        held = Self.modifiers(event.modifierFlags)
        changed()
    }

    private func record(_ event: NSEvent) {
        let modifiers = Self.modifiers(event.modifierFlags)
        if modifiers.isEmpty {
            switch event.keyCode {
            case HotKey.escapeKeyCode:
                stop()
                return
            case let code where HotKey.deleteKeyCodes.contains(code):
                onChange?(nil)
                stop()
                return
            case 0x30:
                // Tab moves on, as it does from any control.
                stop()
                window?.selectNextKeyView(self)
                return
            default:
                break
            }
        }
        let key = HotKey(keyCode: event.keyCode, modifiers: modifiers, key: event.characters(byApplyingModifiers: [])?.uppercased() ?? "")
        guard key.isValid, !key.key.isEmpty else {
            NSSound.beep()
            return
        }
        onChange?(key)
        stop()
    }

    private func stop() {
        isRecording = false
        held = []
        changed()
    }

    @objc private func clearShortcut() {
        onChange?(nil)
        stop()
    }

    override func accessibilityPerformPress() -> Bool {
        start()
        return true
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> HotKey.Modifiers {
        var modifiers: HotKey.Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }

    /// What the box says: the shortcut, the keys held so far, or what to do.
    var text: String {
        if isRecording { return held.isEmpty ? "Type Shortcut" : HotKey(keyCode: 0xFFFF, modifiers: held, key: "").title }
        return shortcut?.title ?? "Record Shortcut"
    }

    private func changed() {
        // "Open or close the panel" → "…to open or close the panel".
        let what = name.prefix(1).lowercased() + name.dropFirst()
        clear.isHidden = shortcut == nil || isRecording
        clear.setAccessibilityLabel("Clear the shortcut to \(what)")
        setAccessibilityLabel("Shortcut to \(what)")
        setAccessibilityValue(isRecording ? "Recording: press the keys" : (shortcut?.spokenTitle ?? "None"))
        setAccessibilityHelp("Press to record a shortcut. Esc stops recording, Delete clears the shortcut.")
        toolTip = isRecording ? "Press the keys, or Esc to stop. Delete clears the shortcut." : "Click to record a shortcut."
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        box.lineWidth = isRecording ? 2 : 1
        box.stroke()
        let placeholder = shortcut == nil || isRecording
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: placeholder ? .regular : .medium),
            .foregroundColor: isRecording ? NSColor.controlAccentColor : (placeholder ? NSColor.secondaryLabelColor : NSColor.labelColor),
        ]
        let string = text as NSString
        let size = string.size(withAttributes: attributes)
        string.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

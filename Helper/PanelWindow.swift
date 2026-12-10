import AppKit
import SwiftUI

/// The panel in a window of its own, for the panel's keyboard shortcut while the icon is hidden (Settings ▸ Menu Bar):
/// at the top right of the screen, where the panel would open under the icon, floating over other windows on every
/// Space until it's closed (its close button, Esc, or the shortcut again). It can't be moved, and takes clicks without
/// bringing GuardDog Helper forward.
@MainActor
final class PanelWindow: NSObject {
    private(set) var window: NSPanel?
    private let content: () -> NSViewController
    /// What the window is called, for the self-checks.
    static let identifier = NSUserInterfaceItemIdentifier("GuardDogPanelWindow")
    /// How far the window is from the screen's right edge and the menu bar.
    static let margin = NSSize(width: 10, height: 6)

    init(content: @escaping () -> NSViewController) {
        self.content = content
    }

    var isOpen: Bool { window?.isVisible == true }

    /// The window, made if need be, at the top right of the screen with the menu bar.
    @discardableResult
    func prepare() -> NSPanel {
        let panel = window ?? makeWindow()
        window = panel
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - Self.margin.width, y: visible.maxY - size.height - Self.margin.height))
        }
        return panel
    }

    func show() {
        prepare().orderFrontRegardless()
    }

    func close() {
        window?.orderOut(nil)
    }

    private func makeWindow() -> NSPanel {
        let controller = content()
        let size = controller.view.fittingSize
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel, .utilityWindow],
                                  backing: .buffered, defer: false)
        panel.identifier = Self.identifier
        panel.title = "GuardDog"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        // It stays where it opens.
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.animationBehavior = .utilityWindow
        // The panel's header has its own close button, in line with the rest.
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.contentViewController = controller
        // Taking the controller sizes the window to its view, which hasn't been laid out yet: the panel's size, then.
        if size.width > 0, size.height > 0 { panel.setContentSize(size) }
        // As what the panel shows grows and shrinks, the window does too, its top staying where it is.
        if let host = controller as? PanelHostingController {
            host.onSize = { [weak panel] size in
                guard let panel, size.width > 0, size.height > 0 else { return }
                let content = panel.contentRect(forFrameRect: panel.frame)
                let next = NSRect(x: content.maxX - size.width, y: content.maxY - size.height, width: size.width, height: size.height)
                panel.setFrame(panel.frameRect(forContentRect: next), display: true)
            }
        }
        return panel
    }
}

/// A panel that floats, and can take the keyboard when a control needs it without making GuardDog Helper the app in front.
private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Esc closes it, as it does a popover.
    override func cancelOperation(_ sender: Any?) {
        orderOut(sender)
    }
}

/// The panel's view in a window: it says when the panel's size changes, so the window can follow it.
final class PanelHostingController: NSHostingController<HelperPanelView> {
    var onSize: ((NSSize) -> Void)?

    override var preferredContentSize: NSSize {
        didSet {
            if preferredContentSize != oldValue { onSize?(preferredContentSize) }
        }
    }
}

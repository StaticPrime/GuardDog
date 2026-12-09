import AppKit
import SwiftUI

/// The panel in a window of its own ("detached", with the pin in its header, or by dragging it away from the icon): it
/// floats over other windows on every Space, and stays open until it's closed or attached to the icon again. It takes
/// clicks without bringing GuardDog Helper forward. GuardDog Helper remembers whether it was open, and where.
@MainActor
final class DetachedPanel: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    private let content: () -> NSViewController
    /// Called when the person closes the window.
    var onClose: (() -> Void)?
    /// Where the window was moved to is kept for next time (not in sample runs).
    var savesFrame = true
    /// What the window is called, for its saved place and the self-checks.
    static let identifier = NSUserInterfaceItemIdentifier("GuardDogDetachedPanel")

    init(content: @escaping () -> NSViewController) {
        self.content = content
    }

    var isOpen: Bool { window?.isVisible == true }

    /// The window, made if need be. `contentFrame` (on the screen) puts the panel where it was when it was detached;
    /// otherwise it opens where it was last, or at the top right of the screen.
    @discardableResult
    func prepare(at contentFrame: NSRect? = nil) -> NSPanel {
        let panel = window ?? makeWindow()
        window = panel
        if let contentFrame {
            panel.setFrame(panel.frameRect(forContentRect: contentFrame), display: false)
        } else if !panel.setFrameUsingName(Self.identifier.rawValue), let screen = NSScreen.main {
            let size = panel.frame.size
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 8))
        }
        return panel
    }

    func show(at contentFrame: NSRect? = nil) {
        let panel = prepare(at: contentFrame)
        panel.orderFrontRegardless()
    }

    /// Puts the window away, still detached (the icon or the shortcut brings it back).
    func close() {
        window?.orderOut(nil)
    }

    /// Closes the window as its close button does: the panel is attached to the icon again.
    func performClose() {
        window?.performClose(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    func windowDidMove(_ notification: Notification) {
        if savesFrame { window?.saveFrame(usingName: Self.identifier.rawValue) }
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
        panel.isMovableByWindowBackground = true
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
                let next = NSRect(x: content.minX, y: content.maxY - size.height, width: size.width, height: size.height)
                panel.setFrame(panel.frameRect(forContentRect: next), display: true)
            }
        }
        panel.delegate = self
        return panel
    }
}

/// A panel that floats, and can take the keyboard when a control needs it without making GuardDog Helper the app in front.
private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Esc closes it, as it does a popover.
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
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

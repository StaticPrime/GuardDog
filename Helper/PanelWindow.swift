import AppKit
import SwiftUI

/// The panel in a borderless floating window of its own, as TidyPaws' and HealthyPaws' are. Under the icon, it hangs just
/// below it, over other windows on every Space, and takes clicks without bringing GuardDog Helper forward; a click
/// anywhere else, Esc, or the icon again closes it. For the panel's keyboard shortcut while the icon is hidden (Settings
/// ▸ Menu Bar), it opens at the top right of the screen instead, where it would open under the icon, and floats there
/// until it's closed (its close button, Esc, or the shortcut again). Either way it can't be moved, grows and shrinks
/// with what it shows, its top staying where it is, and is drawn dark whatever the Mac's look.
///
/// A tile's details open in a second window beside it, on the side with room, its top level with the panel's. It
/// closes with the panel, and Esc while it has the keyboard closes only it.
@MainActor
final class PanelWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSPanel?
    private(set) var side: NSPanel?
    private let content: () -> NSViewController
    private let sideContent: () -> NSViewController
    private var outsideClicks: Any?
    private var ownClicks: Any?
    /// The window of the icon it hangs from: clicks there are the icon's to answer.
    private weak var anchorWindow: NSWindow?
    /// Opened at the top right of the screen for the shortcut, rather than under the icon.
    private(set) var isInCorner = false
    /// Told as the panel opens (whether in the corner) and closes.
    var onOpen: (_ inCorner: Bool) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// Esc in the details: they're GuardDog Helper's to hide.
    var onSideEscape: () -> Void = {}

    /// What the windows are called, for the self-checks.
    static let identifier = NSUserInterfaceItemIdentifier("GuardDogPanelWindow")
    static let sideIdentifier = NSUserInterfaceItemIdentifier("GuardDogPanelDetails")
    /// How far the panel is from the menu bar under the icon, and from the screen's edge.
    static let gap: CGFloat = 5
    static let edge: CGFloat = 8
    /// How far the panel in the corner is from the screen's right edge and the menu bar.
    static let margin = NSSize(width: 10, height: 6)
    /// How far the details are from the panel.
    static let sideGap: CGFloat = 10

    init(content: @escaping () -> NSViewController, side: @escaping () -> NSViewController) {
        self.content = content
        sideContent = side
    }

    var isOpen: Bool { window?.isVisible == true }

    /// The room below the menu bar the panel may take, so it never runs off the bottom of the screen.
    static func room(on screen: NSScreen?) -> CGFloat {
        guard let screen = screen ?? NSScreen.main else { return 700 }
        return screen.visibleFrame.height - gap - edge
    }

    /// Opens under `button`.
    func show(under button: NSStatusBarButton) {
        let panel = window ?? makeWindow()
        window = panel
        isInCorner = false
        anchorWindow = button.window
        panel.level = .popUpMenu
        onOpen(false)
        place(panel, under: button)
        panel.orderFrontRegardless()
        // Key, so Esc closes it, without bringing GuardDog Helper forward.
        panel.makeKey()
        watchClicks()
    }

    /// Opens at the top right of the screen, for the shortcut while the icon is hidden.
    func showInCorner() {
        let panel = prepare()
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// The window in the corner, made if need be, at the top right of the screen with the menu bar.
    @discardableResult
    func prepare() -> NSPanel {
        let panel = window ?? makeWindow()
        window = panel
        isInCorner = true
        anchorWindow = nil
        stopWatchingClicks()
        panel.level = .floating
        onOpen(true)
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - Self.margin.width, y: visible.maxY - size.height - Self.margin.height))
        }
        return panel
    }

    func close() {
        side?.orderOut(nil)
        stopWatchingClicks()
        guard let window, window.isVisible else { return }
        window.orderOut(nil)
        onClose()
    }

    /// Shows the details beside the panel, while it's open.
    func showSide() {
        guard let window, window.isVisible else { return }
        let panel = side ?? makeWindow(sideContent(), identifier: Self.sideIdentifier) { [weak self] in self?.onSideEscape() }
        side = panel
        panel.level = window.level
        placeSide(panel)
        panel.orderFrontRegardless()
    }

    func closeSide() {
        side?.orderOut(nil)
    }

    private func place(_ panel: NSPanel, under button: NSStatusBarButton) {
        let size = panel.frame.size
        let screen = button.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        var x = visible.maxX - size.width - Self.edge
        if let buttonWindow = button.window {
            let frame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            // Lined up with the icon's left edge, as menu bar menus are, and kept on the screen.
            x = min(max(frame.minX - 8, visible.minX + Self.edge), visible.maxX - size.width - Self.edge)
        }
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: visible.maxY - Self.gap))
    }

    /// Beside the panel, on the left when there's room there, its top level with the panel's.
    private func placeSide(_ panel: NSPanel) {
        guard let window else { return }
        let main = window.frame
        let size = panel.frame.size
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? main
        var x = main.minX - Self.sideGap - size.width
        if x < visible.minX + Self.edge { x = main.maxX + Self.sideGap }
        var top = main.maxY
        // Kept on the screen when it's taller than the room under the panel's top.
        if top - size.height < visible.minY + Self.edge { top = min(visible.maxY, visible.minY + Self.edge + size.height) }
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: top))
    }

    private func makeWindow() -> NSPanel {
        makeWindow(content(), identifier: Self.identifier) { [weak self] in self?.close() }
    }

    private func makeWindow(_ controller: NSViewController, identifier: NSUserInterfaceItemIdentifier,
                            escape: @escaping () -> Void) -> NSPanel {
        let size = controller.view.fittingSize
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.identifier = identifier
        panel.title = "GuardDog"
        // What's in it draws its own backdrop, with rounded corners, and its shadow follows them.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        // It stays where it opens.
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.animationBehavior = .utilityWindow
        panel.onEscape = escape
        panel.delegate = self
        panel.contentViewController = controller
        // Taking the controller sizes the window to its view, which hasn't been laid out yet: the panel's size, then.
        if size.width > 0, size.height > 0 { panel.setContentSize(size) }
        // As what it shows grows and shrinks, the window does too, its top staying where it is.
        if let host = controller as? SizeReporting {
            host.onSize = { [weak self, weak panel] size in
                guard let panel, size.width > 0, size.height > 0 else { return }
                let frame = panel.frame
                panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
                panel.invalidateShadow()
                if let self, panel === self.side { self.placeSide(panel) }
            }
        }
        return panel
    }

    /// Under the icon, clicks in other apps close it, as a menu's do; so do clicks in GuardDog Helper's other windows,
    /// but not the icon's.
    private func watchClicks() {
        stopWatchingClicks()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        ownClicks = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                if event.window !== window, event.window !== self.side, event.window !== self.anchorWindow { self.close() }
            }
            return event
        }
    }

    private func stopWatchingClicks() {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        if let ownClicks { NSEvent.removeMonitor(ownClicks) }
        outsideClicks = nil
        ownClicks = nil
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        close()
    }
}

/// A panel that floats, and takes the keyboard when a control needs it without making GuardDog Helper the app in front.
private final class FloatingPanel: NSPanel {
    var onEscape: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Esc closes it, as it does a menu.
    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }
}

/// A view in a window that says when its size changes, so the window can follow.
@MainActor
protocol SizeReporting: AnyObject {
    var onSize: ((NSSize) -> Void)? { get set }
}

/// The panel's view, or the details', in its window.
final class PanelHostingController<Root: View>: NSHostingController<Root>, SizeReporting {
    var onSize: ((NSSize) -> Void)?

    /// `root`, as big as what it shows.
    static func make(_ root: Root) -> PanelHostingController<Root> {
        let host = PanelHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        host.safeAreaRegions = []
        return host
    }

    override var preferredContentSize: NSSize {
        didSet {
            if preferredContentSize != oldValue { onSize?(preferredContentSize) }
        }
    }
}

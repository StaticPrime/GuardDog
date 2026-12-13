import AppKit
import SwiftUI

// GuardDog's window, drawn as TidyPaws' and HealthyPaws' are: the page's deep backdrop behind everything, a floating
// sidebar panel down the left, the page's header across the top from the middle column to the window's end, a solid
// panel under it for the page, and the inspector as a floating panel on the right. The title bar is hidden and there's
// no toolbar.

/// Where the window's panels sit: from its edges, from one another, and from its header.
enum WindowChromeMetrics {
    /// From the window's left, right and bottom edges, and on either side of a divider between two panels.
    static let edge: CGFloat = 10
    /// The sidebar panel's top: below the window's close, minimize and zoom buttons.
    static let sidebarTop: CGFloat = 40
    /// The header's top, in the title bar's band (its controls still take clicks there), and its height.
    static let headerTop: CGFloat = 12
    static let headerHeight: CGFloat = 50
    /// The top of the panel a page sits on, and of the inspector's: under the header.
    static let panelTop: CGFloat = headerTop + headerHeight + 8
    /// Room at the header's start for the window's buttons, while the sidebar is hidden.
    static let windowButtons: CGFloat = 70
    /// The corners of a page's panel and the inspector's, and of the sidebar's.
    static let panelRadius: CGFloat = 16
    static let sidebarRadius: CGFloat = 20
}

/// What the window's frame shows that its parts share: the page's backdrop, whether the sidebar is hidden and the
/// inspector open, and what the header's Sidebar button does next. The window controller keeps it up to date.
@Observable
final class WindowChrome {
    var backdrop = Backdrop.monitor
    var sidebarHidden = false
    var inspectorShown = false
    /// What the header's Sidebar button does next: "Show Only the Sidebar’s Icons", "Hide the Sidebar" or "Show the
    /// Full Sidebar".
    var sidebarButtonTip = ""
    /// The header's buttons act through the window controller, once it exists.
    @ObservationIgnored weak var controller: MainWindowController?
}

/// How a page sits in the window: on a solid panel that follows the Mac's light or dark (lists and tables), or straight
/// on the backdrop (cards, a landing page). For now every page has its panel; a page that's drawn for the backdrop
/// says so here.
enum PageGround {
    case surface, backdrop

    /// The setup until the filter runs, else the page the sidebar chose, in the layout chosen for the connections.
    /// Pages made of cards, charts and a list or two sit on the backdrop and put their lists on panels of their own:
    /// the setup, the connections' Details and Statistics, and DNS. The rest (the Map and the rules' lists) fill one
    /// solid panel.
    static func of(_ item: SidebarItem, layout: MonitorLayout, running: Bool) -> PageGround {
        guard running else { return .backdrop }
        switch item {
        case .allConnections, .app: return layout == .map ? .surface : .backdrop
        case .dns: return .backdrop
        default: return .surface
        }
    }
}

extension SidebarItem {
    /// The deep gradient the page sits on.
    var backdrop: Backdrop {
        switch self {
        case .allConnections, .app: .monitor
        case .dns: .dns
        case let .rules(scope):
            switch scope {
            case .all: .rules
            case .toReview: .review
            case .temporary: .temporary
            case .recentChanges: .recentChanges
            case .denied: .denied
            }
        case .cleanUp: .cleanUp
        case .groups, .group: .groups
        case .blocklists, .blocklist: .blocklists
        case .profiles, .profile: .profiles
        case .networks: .networks
        }
    }
}

// MARK: - The window's content

/// The window's content: the page's backdrop filling it, and the sidebar, the page and the inspector over it.
final class WindowRootController: NSViewController {
    let chrome: WindowChrome
    let split: NSSplitViewController
    /// The page's header and the page's column: the header starts where the column does and runs to the window's
    /// end, over the inspector's pane too (which starts under it), so the title has the room the inspector leaves.
    let header: () -> (bar: NSView, page: NSView)?

    init(chrome: WindowChrome, split: NSSplitViewController, header: @escaping () -> (bar: NSView, page: NSView)?) {
        self.chrome = chrome
        self.split = split
        self.header = header
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        let backdrop = NSHostingView(rootView: WindowBackdrop(chrome: chrome))
        // The backdrop fills whatever the window is: it never asks for a size.
        backdrop.sizingOptions = []
        backdrop.setAccessibilityElement(false)
        addChild(split)
        for view in [backdrop, split.view] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                view.topAnchor.constraint(equalTo: root.topAnchor),
                view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            ])
        }
        if let (bar, page) = header() {
            let metrics = WindowChromeMetrics.self
            root.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: root.topAnchor, constant: metrics.headerTop),
                bar.heightAnchor.constraint(equalToConstant: metrics.headerHeight),
                bar.leadingAnchor.constraint(equalTo: page.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
        }
        view = root
    }
}

/// The page's backdrop, crossfading to the next page's colour (at once with Reduce Motion). Pages of one colour share one
/// backdrop, so moving between them draws nothing new: two of the same fading past each other would flash.
struct WindowBackdrop: View {
    let chrome: WindowChrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let colors = chrome.backdrop.colors
        let floor = colors.bottom
        ZStack {
            // The page's darkest, under the crossfade.
            floor
            SceneBackdrop(chrome.backdrop)
                .id([colors.top, colors.bottom])
                .transition(.opacity)
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: [colors.top, colors.bottom])
        .accessibilityHidden(true)
        // The window's own colour, seen for a moment as it's resized, goes with it.
        .onChange(of: floor, initial: true) { chrome.controller?.window?.backgroundColor = NSColor(floor) }
    }
}

/// The window's three columns over its backdrop, with clear dividers. The sidebar and the inspector are panes of their
/// own, each drawn as a floating panel, and View ▸ Show Sidebar and Show Inspector show and hide them as they would a
/// standard sidebar and inspector.
final class WindowSplitController: NSSplitViewController {
    override func toggleSidebar(_ sender: Any?) {
        guard let item = splitViewItems.first else { return }
        toggle(item)
    }

    override func toggleInspector(_ sender: Any?) {
        guard splitViewItems.count > 2, let item = splitViewItems.last else { return }
        toggle(item)
    }

    private var moving = false
    private var waiting: [() -> Void] = []

    /// Makes a change to the panes now, or once the pane sliding in or out has finished: started midway, a change is
    /// undone as the slide ends, and the split view can close both panes beside the page.
    func whenStill(_ change: @escaping () -> Void) {
        if moving {
            waiting.append(change)
        } else {
            change()
        }
    }

    /// Shows or hides a pane, sliding it in or out (at once with Reduce Motion).
    func toggle(_ item: NSSplitViewItem) {
        whenStill { [weak self] in self?.slide(item) }
    }

    private func slide(_ item: NSSplitViewItem) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            item.isCollapsed.toggle()
            return
        }
        moving = true
        NSAnimationContext.runAnimationGroup { _ in
            item.animator().isCollapsed.toggle()
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.moving = false
                while !self.moving, !self.waiting.isEmpty { self.waiting.removeFirst()() }
            }
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(toggleSidebar(_:)):
            (item as? NSMenuItem)?.title = splitViewItems.first?.isCollapsed == true ? "Show Sidebar" : "Hide Sidebar"
            return true
        case #selector(toggleInspector(_:)):
            (item as? NSMenuItem)?.title = splitViewItems.last?.isCollapsed == true ? "Show Inspector" : "Hide Inspector"
            return true
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}

/// A split view whose dividers can be dragged but aren't drawn: the panels on either side keep their distance.
final class ClearSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
}

// MARK: - Panels

/// A rounded panel the window's parts sit on, holding a view that it clips to its corners. `surface`: solid
/// `Theme.surface`, following the Mac's light or dark, under a page or the inspector. `sidebar`: the sidebar's dark
/// panel, always the same over the backdrop. `clear`: nothing drawn, for a page drawn on the backdrop.
final class PanelView: NSView {
    enum Look { case surface, sidebar, clear }

    var look: Look {
        didSet {
            guard look != oldValue else { return }
            clip.look = look
            updateShadow()
        }
    }

    private let clip: PanelClipView

    init(look: Look, radius: CGFloat, holding content: NSView) {
        self.look = look
        clip = PanelClipView(look: look, radius: radius)
        super.init(frame: .zero)
        wantsLayer = true
        clip.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clip)
        clip.addSubview(content)
        NSLayoutConstraint.activate([
            clip.leadingAnchor.constraint(equalTo: leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: trailingAnchor),
            clip.topAnchor.constraint(equalTo: topAnchor),
            clip.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            content.topAnchor.constraint(equalTo: clip.topAnchor),
            content.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
        ])
        updateShadow()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        updateShadow()
    }

    /// A surface panel floats over the backdrop on a soft shadow, as `surfacePanel()` does.
    private func updateShadow() {
        guard let layer else { return }
        let floats = look == .surface
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = floats ? 0.3 : 0
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: -6)
        layer.shadowPath = floats ? CGPath(roundedRect: bounds, cornerWidth: clip.radius, cornerHeight: clip.radius, transform: nil) : nil
    }
}

/// The panel itself: its fill, its fine edge, and its corners, which clip what it holds.
private final class PanelClipView: NSView {
    var look: PanelView.Look { didSet { needsDisplay = true } }
    let radius: CGFloat

    init(look: PanelView.Look, radius: CGFloat) {
        self.look = look
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    // The colors are resolved here for the light or dark appearance on screen.
    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        switch look {
        case .surface:
            layer.backgroundColor = Theme.surfaceNS.cgColor
            layer.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
            layer.borderWidth = 1
        case .sidebar:
            layer.backgroundColor = NSColor.black.withAlphaComponent(0.2).cgColor
            layer.borderColor = NSColor.white.withAlphaComponent(0.1).cgColor
            layer.borderWidth = 1
        case .clear:
            layer.backgroundColor = nil
            layer.borderWidth = 0
        }
    }
}

/// A pane of the window holding one panel, inset from the pane's edges.
final class PanelPane: NSView {
    let panel: PanelView

    init(_ panel: PanelView, insets: NSEdgeInsets) {
        self.panel = panel
        super.init(frame: .zero)
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            panel.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The inspector's pane: its contents on a surface panel at the window's right, under the header's line.
final class InspectorPaneController: NSViewController {
    let contents: NSViewController

    init(_ contents: NSViewController) {
        self.contents = contents
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        addChild(contents)
        let metrics = WindowChromeMetrics.self
        let panel = PanelView(look: .surface, radius: metrics.panelRadius, holding: contents.view)
        // The page's panel keeps its distance on the left.
        view = PanelPane(panel, insets: NSEdgeInsets(top: metrics.panelTop, left: 0, bottom: metrics.edge, right: metrics.edge))
    }
}

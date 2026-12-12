import AppKit
import GuardDogKit
import SwiftUI

/// What the header across the top of the window's middle column can hold, in the order it holds them. Every command
/// here is in the menu bar too, with its shortcut.
enum HeaderItem: CaseIterable {
    /// The sidebar's three looks in turn: full, its icons alone, hidden.
    case sidebar
    /// The connections' layout: Map, Details or Statistics.
    case layout
    /// Allow and Deny what's chosen, while it can be decided.
    case allow, deny
    case newRule
    case search
    /// The inspector, shown or hidden.
    case inspector

    /// What VoiceOver calls it.
    var label: String {
        switch self {
        case .sidebar: "Sidebar"
        case .layout: "View"
        case .allow: "Allow"
        case .deny: "Deny"
        case .newRule: "New Rule"
        case .search: "Search"
        case .inspector: "Inspector"
        }
    }

    /// Its tip, with its shortcut. (The Sidebar button's says what it does next, and the View's each layout's.)
    var help: String {
        switch self {
        case .sidebar: "Sidebar"
        case .layout: "View"
        case .allow: "Allow the Chosen App or Host (⌥⌘A)"
        case .deny: "Deny the Chosen App or Host (⌥⌘D)"
        case .newRule: "New Rule (⌘N)"
        case .search: "Search Apps, Hosts, Addresses and Rules (⌘F)"
        case .inspector: "Show or Hide the Inspector (⌃⌘I)"
        }
    }
}

/// The header across the top of the window's middle column, on the backdrop: the page's title, big and rounded, and
/// the controls for the page at the end, frosted, with Allow, Deny and New Rule as paw buttons. Always dark.
struct WindowHeaderView: View {
    let app: AppModel
    let chrome: WindowChrome
    /// The search field, AppKit's, so ⌘F can give it the keyboard.
    let searchField: NSSearchField

    var body: some View {
        let controller = chrome.controller
        let items = controller?.headerItems ?? []
        HStack(spacing: 10) {
            if items.contains(.sidebar) {
                FrostedIconButton(symbol: "sidebar.left", label: HeaderItem.sidebar.label, help: chrome.sidebarButtonTip) {
                    controller?.toggleSidebarStyle(nil)
                }
            }
            title
            Spacer(minLength: 12)
            if items.contains(.layout) {
                LayoutSegments(shown: controller?.layoutShown,
                               enabled: controller?.canPerform(#selector(MainWindowController.showMapLayout(_:))) ?? false) { layout in
                    controller?.showLayout(layout)
                }
            }
            if items.contains(.allow) {
                PawButton(HeaderItem.allow.label, look: .green, compact: true) { controller?.allowSelection(nil) }
                    .help(HeaderItem.allow.help)
            }
            if items.contains(.deny) {
                PawButton(HeaderItem.deny.label, look: .red, compact: true) { controller?.denySelection(nil) }
                    .help(HeaderItem.deny.help)
            }
            if items.contains(.newRule) {
                PawButton(HeaderItem.newRule.label, compact: true) { controller?.newRule(nil) }
                    .help(HeaderItem.newRule.help)
                    .disabled(controller?.canPerform(#selector(MainWindowController.newRule(_:))) != true)
            }
            if items.contains(.search) {
                HeaderSearchField(field: searchField)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 130, idealWidth: 220, maxWidth: 220, minHeight: 34, maxHeight: 34)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                        shape.fill(.white.opacity(0.1))
                        shape.strokeBorder(.white.opacity(0.22))
                    }
            }
            if items.contains(.inspector) {
                FrostedIconButton(symbol: "sidebar.right", label: HeaderItem.inspector.label, help: HeaderItem.inspector.help,
                                  isOn: chrome.inspectorShown) {
                    controller?.toggleInspector(nil)
                }
            }
        }
        // While the sidebar is hidden, the window's own buttons are at the header's start.
        .padding(.leading, chrome.sidebarHidden ? WindowChromeMetrics.windowButtons : WindowChromeMetrics.edge + 2)
        .padding(.trailing, WindowChromeMetrics.edge + 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.onBackdrop)
        .onBackdrop()
        .ignoresSafeArea()
    }

    /// The page's title, and while the Monitor is focused on one app, ✕ to show every app again.
    @ViewBuilder private var title: some View {
        if let text = Self.title(app) {
            HStack(spacing: 8) {
                PageTitle(text, size: 34)
                if case .app = app.monitor.sidebar, app.setup.state.isRunning {
                    Button { app.monitor.sidebar = .allConnections } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(.white.opacity(0.14)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.22)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Show All Apps")
                    .accessibilityLabel("Show All Apps")
                }
            }
        }
    }

    /// The page's title: the sidebar's name for it, or the app, group, list or profile it shows. None while the
    /// filter is set up: the setup has its own.
    static func title(_ app: AppModel) -> String? {
        guard app.setup.state.isRunning else { return nil }
        let library = app.state.library
        switch app.monitor.sidebar {
        case .allConnections: return "All Connections"
        case let .app(key):
            let monitor = app.monitor
            return (monitor.app(key)?.identity ?? monitor.identity(key))?.displayName ?? "All Connections"
        case let .rules(scope): return scope.title
        case .cleanUp: return "Clean Up"
        case .groups: return "Rule Groups"
        case let .group(id): return library.group(id)?.name ?? "Rule Groups"
        case .blocklists: return "Blocklists"
        case let .blocklist(id): return library.blocklist(id)?.name ?? "Blocklists"
        case .profiles: return "Profiles"
        case let .profile(id): return library.profile(id)?.name ?? "Profiles"
        case .networks: return "Networks"
        case .dns: return "DNS"
        }
    }

    /// A layout's tip in the header's View: its name and its shortcut.
    static func layoutHelp(_ layout: MonitorLayout) -> String {
        "\(layout.title) (\(MenuBuilder.layoutShortcut(layout)))"
    }
}

/// The header's View: a frosted segment for each layout, the one shown lit. None is lit while a page other than the
/// connections shows.
private struct LayoutSegments: View {
    let shown: MonitorLayout?
    let enabled: Bool
    let choose: (MonitorLayout) -> Void

    var body: some View {
        let outer = RoundedRectangle(cornerRadius: 11, style: .continuous)
        HStack(spacing: 2) {
            ForEach(MonitorLayout.allCases, id: \.self) { layout in
                let lit = layout == shown
                Button { choose(layout) } label: {
                    Image(systemName: layout.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 38, height: 28)
                        .background {
                            // Symbols only: white on the lit segment stands out at 3:1 or better on every backdrop.
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(lit ? 0.24 : 0))
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(WindowHeaderView.layoutHelp(layout))
                .accessibilityLabel(layout.title)
                .accessibilityAddTraits(lit ? .isSelected : [])
            }
        }
        .padding(3)
        .background {
            outer.fill(.white.opacity(0.1))
            outer.strokeBorder(.white.opacity(0.22))
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(HeaderItem.layout.label)
    }
}

/// A square frosted button with a white symbol, for the window's header and the sidebar's rail. `isOn` lights it, for
/// a pane that's shown.
struct FrostedIconButton: View {
    let symbol: String
    let label: String
    let help: String
    var isOn = false
    var size: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .frame(width: size, height: size)
        }
        .buttonStyle(FrostedButtonStyle(isOn: isOn))
        .help(help)
        .accessibilityLabel(label)
    }
}

/// The frosted look of a button on the backdrop, around whatever it shows: as faint as a frosted pill, so white words
/// on it read at 4.5:1 or better; lit (symbols only) when it's on.
struct FrostedButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        FrostedButton(configuration: configuration, isOn: isOn)
    }
}

private struct FrostedButton: View {
    let configuration: ButtonStyleConfiguration
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .foregroundStyle(Theme.onBackdrop)
            .background {
                shape.fill(.white.opacity(configuration.isPressed ? 0.2 : isOn ? 0.22 : 0.1))
                shape.strokeBorder(.white.opacity(isOn ? 0.32 : 0.22))
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The window's search field in the header. It's AppKit's, kept by the window controller, so ⌘F can give it the
/// keyboard and the Monitor's other searches can show in it.
private struct HeaderSearchField: NSViewRepresentable {
    let field: NSSearchField

    func makeNSView(context: Context) -> NSSearchField { field }
    func updateNSView(_ view: NSSearchField, context: Context) {}
}

/// The header's search field: white words on the header's frosting, whatever the Mac's look, with a placeholder that
/// reads at 4.5:1 or better on every backdrop (white at 0.88 over the frosting).
final class HeaderSearchFieldView: NSSearchField {
    init(placeholder: String) {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        isBezeled = false
        isBordered = false
        drawsBackground = false
        font = .systemFont(ofSize: 13)
        textColor = .white
        placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.88), .font: NSFont.systemFont(ofSize: 13),
        ])
        sendsSearchStringImmediately = true
        setAccessibilityLabel("Search")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The focus ring goes round the frosting the field sits in, 34 points tall and 6 wider each side.
    override var focusRingMaskBounds: NSRect {
        NSRect(x: bounds.minX - 6, y: bounds.midY - 17, width: bounds.width + 12, height: 34)
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 10, yRadius: 10).fill()
    }
}

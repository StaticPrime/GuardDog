import AppKit
import GuardDogKit
import SwiftUI

/// GuardDog ▸ Settings: General (the network filter, the mode, GuardDog Helper and updates), Alerts, Notifications
/// (sounds and notifications), Monitor (the list, the history and the map), Profiles & Networks, DNS, Menu Bar (GuardDog
/// Helper's icon and panel), Security (the administrator lock, server names, other users and the command line),
/// Integrations (working with HealthyPaws), and Advanced (rules to review, the local network).
final class SettingsWindowController: NSWindowController {
    private static var shared: SettingsWindowController?

    enum Pane: Int, CaseIterable {
        case general
        case alerts
        case notifications
        case monitor
        case profiles
        case dns
        case menuBar
        case security
        case integrations
        case advanced

        var title: String {
            switch self {
            case .general: "General"
            case .alerts: "Alerts"
            case .notifications: "Notifications"
            case .monitor: "Monitor"
            case .profiles: "Profiles & Networks"
            case .dns: "DNS"
            case .menuBar: "Menu Bar"
            case .security: "Security"
            case .integrations: "Integrations"
            case .advanced: "Advanced"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .alerts: "exclamationmark.bubble"
            case .notifications: "bell.badge"
            case .monitor: "chart.xyaxis.line"
            case .profiles: SidebarSymbols.profiles
            case .dns: SidebarSymbols.dns
            case .menuBar: "menubar.rectangle"
            case .security: "lock.shield"
            case .integrations: "puzzlepiece.extension"
            case .advanced: "slider.horizontal.3"
            }
        }

        @MainActor func view(_ app: AppModel) -> AnyView {
            switch self {
            case .general: AnyView(GeneralSettings(app: app).settingsPane())
            case .alerts: AnyView(AlertSettings(app: app).settingsPane())
            case .notifications: AnyView(NotificationSettings(app: app).settingsPane())
            case .monitor: AnyView(MonitorSettings(app: app).settingsPane())
            case .profiles: AnyView(ProfileSettings(app: app).settingsPane())
            case .dns: AnyView(DNSSettingsPane(app: app).settingsPane())
            case .menuBar: AnyView(MenuBarSettings(app: app).settingsPane())
            case .security: AnyView(SecuritySettingsPane(app: app).settingsPane())
            case .integrations: AnyView(IntegrationsSettings(app: app).settingsPane())
            case .advanced: AnyView(AdvancedSettings(app: app).settingsPane())
            }
        }
    }

    private let tabs = NSTabViewController()

    static func show(_ app: AppModel, pane: Pane? = nil) {
        let controller = shared ?? SettingsWindowController(app: app)
        shared = controller
        if let pane { controller.tabs.selectedTabViewItemIndex = pane.rawValue }
        if controller.window?.isVisible != true { controller.window?.center() }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private init(app: AppModel) {
        tabs.tabStyle = .toolbar
        for pane in Pane.allCases {
            let host = NSHostingController(rootView: pane.view(app))
            host.sizingOptions = .preferredContentSize
            host.title = pane.title
            let item = NSTabViewItem(viewController: host)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.identifier = NSUserInterfaceItemIdentifier("GuardDogSettings")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

extension View {
    /// A settings pane: as tall as its content, up to what fits on the screen, scrolling beyond that.
    func settingsPane() -> some View {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return self.scrollContentBackground(.hidden)
            .frame(maxHeight: max(360, screen - 160))
            .windowGlass()
    }
}

/// Bindings to the filter's settings: reading the settings as GuardDog last heard them, and asking the filter to change
/// them (an alert says so if it couldn't).
@MainActor
struct FilterSettingsBindings {
    let app: AppModel

    subscript<Value>(_ keyPath: WritableKeyPath<FilterSettings, Value>) -> Binding<Value> {
        Binding(get: { app.state.settings[keyPath: keyPath] }, set: { value in
            let app = app
            app.actions.run("The setting couldn’t be changed.") {
                try await app.state.change { $0[keyPath: keyPath] = value }
            }
        })
    }
}

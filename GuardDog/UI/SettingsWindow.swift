import AppKit
import GuardDogKit
import SwiftUI

/// GuardDog ▸ Settings: General (the network filter, and updates).
final class SettingsWindowController: NSWindowController {
    private static var shared: SettingsWindowController?

    enum Pane: Int, CaseIterable {
        case general

        var title: String {
            switch self {
            case .general: "General"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            }
        }

        @MainActor func view(_ app: AppModel) -> AnyView {
            switch self {
            case .general: AnyView(GeneralSettings(setup: app.setup).settingsPane())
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
        return self.frame(maxHeight: max(360, screen - 160))
    }
}

private struct GeneralSettings: View {
    let setup: FilterSetup
    /// Kept where the update check reads it: GuardDog's own settings, or the sample data's in sample runs.
    @AppStorage(UpdateController.automaticUpdatesKey, store: UpdateController.shared.defaults) private var automaticUpdates = true

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    FilterStatusBadge(setup: setup)
                }
                if case let .running(status) = setup.state {
                    LabeledContent("Version", value: status.build.isEmpty ? status.version : "\(status.version) (\(status.build))")
                    LabeledContent("Running since", value: status.startedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Connections seen", value: status.connectionsSeen.formatted())
                    if case let .failing(reason) = status.identity {
                        Text("The filter can’t tell which apps make connections: \(reason)")
                            .font(.gd(11.5)).foregroundStyle(Theme.danger)
                    }
                }
                HStack {
                    Button("Open System Settings") { setup.openSystemSettings() }
                    Spacer()
                    Button("Reinstall Filter…") { confirmReinstall() }
                        .disabled(setup.state == .checking || setup.state == .installing || setup.state == .notInApplications)
                }
            } header: {
                Text("Network Filter")
            } footer: {
                Text("GuardDog sees connections through a network filter that macOS runs apart from the app, even while GuardDog is closed. It watches, and blocks nothing. You can turn it off in System Settings, under General ▸ Login Items & Extensions ▸ Network Extensions.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                updates
            } header: {
                Text("Updates")
            } footer: {
                Text(AboutView.version)
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    private func confirmReinstall() {
        let alert = NSAlert()
        alert.messageText = "Reinstall GuardDog’s network filter?"
        alert.informativeText = "GuardDog takes its network filter out and puts it back. macOS may ask you to allow it again."
        alert.addButton(withTitle: "Reinstall")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { setup.reinstall() }
    }

    /// Automatic Updates, or what keeps this copy up to date instead.
    @ViewBuilder private var updates: some View {
        switch UpdateController.shared.capability {
        case .appStore:
            Text("The App Store keeps GuardDog up to date. When it has a new version, a banner at the top of the window says so.")
                .font(.gd(11.5)).foregroundStyle(.secondary)
        case let .none(reason):
            automaticToggle
            Text(reason).font(.gd(11.5)).foregroundStyle(.secondary)
        case .updatesItself:
            automaticToggle
        }
    }

    @ViewBuilder private var automaticToggle: some View {
        Toggle("Automatic Updates", isOn: $automaticUpdates)
        Text("When GuardDog opens, it checks for a new version. With Automatic Updates on, it downloads the new version and installs it, then opens again. With it off, a banner at the top of the window says when a new version is available.")
            .font(.gd(11.5)).foregroundStyle(.secondary)
    }
}

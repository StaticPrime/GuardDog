import AppKit
import GuardDogKit
import SwiftUI

/// What a network does when the Mac joins it, as the menus offer it.
enum NetworkChoice: Hashable {
    case nothing, ask
    case activate(UUID?)

    init(_ action: NetworkAction) {
        switch action {
        case .nothing: self = .nothing
        case let .activate(id): self = .activate(id)
        }
    }

    init(_ action: UnknownNetworkAction) {
        switch action {
        case .nothing: self = .nothing
        case .ask: self = .ask
        case let .activate(id): self = .activate(id)
        }
    }

    var networkAction: NetworkAction {
        switch self {
        case .nothing, .ask: .nothing
        case let .activate(id): .activate(id)
        }
    }

    var unknownAction: UnknownNetworkAction {
        switch self {
        case .nothing: .nothing
        case .ask: .ask
        case let .activate(id): .activate(id)
        }
    }
}

/// The menu of what to do when the Mac joins a network: nothing, (ask,) turn profiles off, or turn one on.
struct NetworkChoicePicker: View {
    let title: String
    @Binding var choice: NetworkChoice
    let profiles: [Profile]
    var offersAsk = false

    var body: some View {
        Picker(title, selection: $choice) {
            Text("Do nothing").tag(NetworkChoice.nothing)
            if offersAsk { Text("Ask what to do").tag(NetworkChoice.ask) }
            Divider()
            Text("Turn profiles off").tag(NetworkChoice.activate(nil))
            ForEach(profiles) { Text("Turn on \($0.name)").tag(NetworkChoice.activate($0.id)) }
        }
    }
}

/// The alert for a network GuardDog hasn't seen, when Settings asks for one: a name for it, and what to do when the
/// Mac joins it (now, and each time after).
@MainActor
enum NewNetworkPanel {
    private static var panel: NSPanel?

    static func show(_ network: KnownNetwork, state: FilterState) {
        panel?.close()
        let closer = SheetCloser()
        let host = NSHostingController(rootView: NewNetworkView(network: network, state: state, closer: closer).floatingGlass())
        host.sizingOptions = .preferredContentSize
        let panel = KeyablePanel(contentViewController: host)
        panel.title = "New Network"
        panel.styleMask = [.titled, .closable, .nonactivatingPanel]
        panel.wearGlass()
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.identifier = NSUserInterfaceItemIdentifier("GuardDogNewNetwork")
        panel.isReleasedWhenClosed = false
        closer.window = panel
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardless()
        // Like a connection alert, it takes the keyboard without bringing its app forward, so Return saves and Esc
        // answers Not Now.
        panel.makeKey()
        Self.panel = panel
    }
}

private struct NewNetworkView: View {
    let network: KnownNetwork
    let state: FilterState
    let closer: SheetCloser
    @State private var name: String
    @State private var choice = NetworkChoice.nothing
    @State private var failure: String?
    @State private var isBusy = false

    init(network: KnownNetwork, state: FilterState, closer: SheetCloser) {
        self.network = network
        self.state = state
        self.closer = closer
        _name = State(initialValue: network.wifiName ?? network.name)
    }

    /// The network as the filter knows it now (its Wi-Fi name may have come since).
    private var current: KnownNetwork { state.library.network(network.id) ?? network }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "wifi.router")
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text("The Mac joined a network GuardDog hasn’t seen").font(.gd(14, .semibold)).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.gd(12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name").font(.gd(12)).foregroundStyle(Theme.textSecondary).gridColumnAlignment(.trailing)
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 220)
                }
                GridRow {
                    Text("When joined").font(.gd(12)).foregroundStyle(Theme.textSecondary)
                    NetworkChoicePicker(title: "When joined", choice: $choice, profiles: state.library.profiles)
                        .labelsHidden()
                        .fixedSize()
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.gd(11.5)).foregroundStyle(Theme.danger)
            }
            HStack {
                Spacer()
                Button("Not Now") { closer.close() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isBusy)
            }
        }
        .padding(16)
        .frame(width: 420)
    }

    private var detail: String {
        var text = "Its router is \(network.id)."
        if let wifi = current.wifiName { text = "It’s the Wi-Fi network “\(wifi)”. " + text }
        return text + " Name it, and choose whether joining it turns a profile on. You can change this later in GuardDog’s Networks."
    }

    private func save() {
        var network = current
        network.name = name.trimmingCharacters(in: .whitespaces)
        network.action = choice.networkAction
        isBusy = true
        failure = nil
        Task {
            do {
                try await state.save(network)
                closer.close()
            } catch {
                failure = error.localizedDescription
            }
            isBusy = false
        }
    }
}

import AppKit
import GuardDogKit
import Observation

/// The panel's tiles, in order. Each opens its details beside the panel. The Profile shows only while there are
/// profiles, Blocked while something was blocked in the last five minutes, and Temporary while rules last a while.
enum PanelTile: String, CaseIterable {
    case filter, dns, profile, blocked, temporary, traffic

    var title: String {
        switch self {
        case .filter: "Network Filter"
        case .dns: "DNS"
        case .profile: "Profile"
        case .traffic: "Traffic"
        case .blocked: "Blocked"
        case .temporary: "Temporary"
        }
    }
}

/// What the panel shows, all of it already known to GuardDog Helper: read from it as the panel draws, or made up for the
/// panel's pictures (`PanelSnapshots`).
struct PanelState {
    enum Reach: Equatable {
        case connecting
        case connected
        case unavailable(String)
    }

    var reach = Reach.connecting
    var filterSwitch = FilterSwitch.on
    var mode = FilterMode.ask
    /// The profile that's on, when it sets the mode.
    var modeProfile: String?
    var dnsIsOn = false
    var dnsState: DNSState?
    /// The DNS servers, the first asked first; empty: the network's own.
    var dnsServers: [DNSServer] = []
    var profiles: [Profile] = []
    var activeProfileID: UUID?
    /// Connections waiting for an answer.
    var waiting = 0
    /// Rules waiting to be reviewed.
    var toReview = 0
    /// A newer version of GuardDog.
    var update: String?
    /// Whether any rule plays a sound, and whether those sounds play.
    var hasSoundRules = false
    var playsSounds = true
    var rate: (sent: Double, received: Double) = (0, 0)
    /// Whether the rates show, as Settings ▸ Menu Bar asks.
    var showsRates = true
    /// The last five minutes, five seconds a bar.
    var chart: [ChartBucket] = []
    var chartInterval = DateInterval(start: Date().addingTimeInterval(-300), duration: 300)
    var topApps: [(identity: ProcessIdentity, bytes: UInt64)] = []
    var blocked: [(identity: ProcessIdentity, items: [HelperModel.Blocked])] = []
    /// The rules that last a while, the soonest to end first.
    var temporary: [Rule] = []
    var updateChecks = false
    var isCheckingForUpdates = false

    var isConnected: Bool { reach == .connected }
    var isOn: Bool { filterSwitch.isOn(at: Date()) }
    var activeProfile: Profile? { profiles.first { $0.id == activeProfileID } }

    /// The tiles shown, in rows: two to a row, the last across its row when it's on its own, and Traffic, with its
    /// chart, across a row of its own at the end.
    var tileRows: [[PanelTile]] {
        let list = tiles.filter { $0 != .traffic }
        var rows = stride(from: 0, to: list.count, by: 2).map { Array(list[$0 ..< min($0 + 2, list.count)]) }
        if tiles.contains(.traffic) { rows.append([.traffic]) }
        return rows
    }

    /// The tiles shown, in order.
    var tiles: [PanelTile] {
        guard isConnected else { return [] }
        return PanelTile.allCases.filter { tile in
            switch tile {
            case .profile: !profiles.isEmpty
            case .blocked: !blocked.isEmpty
            case .temporary: !temporary.isEmpty
            default: true
            }
        }
    }
}

extension PanelState {
    /// How things stand in GuardDog Helper now.
    @MainActor
    init(_ helper: HelperDelegate) {
        let state = helper.state
        let model = helper.model
        switch model.connection {
        case .connected: reach = state.isLoaded ? .connected : .connecting
        case .connecting: reach = .connecting
        case let .unavailable(reason): reach = .unavailable(reason)
        }
        filterSwitch = state.settings.filterSwitch
        mode = state.mode
        if let profile = state.activeProfile, profile.mode != nil { modeProfile = profile.name }
        dnsIsOn = state.settings.dns.isOn
        dnsState = model.dnsState
        dnsServers = state.settings.dns.servers
        profiles = state.library.profiles
        activeProfileID = state.settings.activeProfileID
        waiting = state.alerts.count
        toReview = state.reviewCount
        update = helper.updates.available
        updateChecks = helper.updates.checks
        isCheckingForUpdates = helper.updates.isCheckingNow
        hasSoundRules = state.rules.contains { $0.action == .playSound && $0.isEnabled }
        playsSounds = model.preferences.playsSoundRules
        let traffic = helper.traffic
        rate = traffic.rate
        showsRates = model.preferences.panelRates.shows(sent: traffic.rate.sent, received: traffic.rate.received)
        chart = traffic.chart
        chartInterval = traffic.chartInterval
        topApps = traffic.topApps
        blocked = model.blockedApps
        temporary = state.rules.filter { $0.lifetime.isTemporary && $0.isEnabled }
            .sorted { ($0.lifetime.endDate ?? .distantFuture) < ($1.lifetime.endDate ?? .distantFuture) }
    }
}

/// One of the Next Step card's steps: what it's about, and the paw button that does it or opens its page.
struct PanelStep: Equatable {
    enum Action: Equatable {
        case showAlert
        case turnOn
        case open(AppDestination)
        case update
    }

    var id: String
    var symbol: String
    var palette: Palette
    var title: String
    var button: String
    var action: Action

    /// The icon tile's colour, kept as a name so steps compare.
    enum Palette: Equatable { case orange, coral, violet, blue }

    /// The steps, in the order they matter: connections waiting for an answer, the filter off, rules to review, and an
    /// update to GuardDog.
    static func all(_ state: PanelState) -> [PanelStep] {
        guard state.isConnected else { return [] }
        var steps: [PanelStep] = []
        if state.waiting > 0 {
            steps.append(PanelStep(id: "waiting", symbol: "bell.fill", palette: .orange,
                                   title: state.waiting == 1 ? "A connection is waiting for your answer"
                                       : "Connections are waiting for your answer",
                                   button: "Show Alert", action: .showAlert))
        }
        if !state.isOn {
            steps.append(PanelStep(id: "off", symbol: "shield.slash.fill", palette: .coral, title: "The network filter is off",
                                   button: "Turn On", action: .turnOn))
        }
        if state.toReview > 0 {
            steps.append(PanelStep(id: "review", symbol: "tray.full.fill", palette: .violet, title: "Rules to review",
                                   button: "Review Rules", action: .open(.review)))
        }
        if let version = state.update {
            steps.append(PanelStep(id: "update", symbol: "arrow.down.circle.fill", palette: .blue,
                                   title: "GuardDog \(version) is available", button: "Update…", action: .update))
        }
        return steps
    }
}

/// Between GuardDog Helper and the panel: what the panel shows, which tile's details are open, and whether it's in a
/// window of its own. Its pictures change what it shows (`adjust`).
@Observable
@MainActor
final class PanelModel {
    @ObservationIgnored weak var helper: HelperDelegate?
    /// The tile whose details show beside the panel, if one does.
    var detail: PanelTile? {
        didSet { if detail != oldValue { onDetail(detail) } }
    }
    /// In a window of its own at the top right of the screen, rather than under the icon (the panel's shortcut, while
    /// the icon is hidden): it has a close button.
    var inWindow = false
    /// The widgets being added, removed and arranged.
    var editingWidgets = PanelWidgetsView.startsEditing
    /// How tall the panel's middle may grow before it scrolls.
    var scrollHeight: CGFloat = 560
    /// Shows or hides the details beside the panel: set by GuardDog Helper.
    @ObservationIgnored var onDetail: (PanelTile?) -> Void = { _ in }
    /// For the panel's pictures: changes what the panel shows (`-GDPanelState`).
    @ObservationIgnored var adjust: ((inout PanelState) -> Void)?

    init(helper: HelperDelegate? = nil) {
        self.helper = helper
    }

    /// What the panel shows now.
    var state: PanelState {
        var state = helper.map(PanelState.init) ?? PanelState()
        adjust?(&state)
        return state
    }

    /// Shows a tile's details beside the panel, or hides them when they're already showing.
    func toggleDetail(_ tile: PanelTile) {
        detail = detail == tile ? nil : tile
    }

    func perform(_ action: PanelStep.Action) {
        guard let helper else { return }
        switch action {
        case .showAlert: helper.showAlert()
        case .turnOn: setSwitch(.on)
        case let .open(destination): helper.open(destination)
        case .update: helper.updates.install()
        }
    }

    func setSwitch(_ value: FilterSwitch) {
        guard let helper else { return }
        let state = helper.state
        helper.run("The filter couldn’t be switched.") { try await state.change { $0.filterSwitch = value } }
    }

    func setMode(_ mode: FilterMode) {
        guard let helper else { return }
        let state = helper.state
        helper.run("The mode couldn’t be changed.") { try await state.change { $0.mode = mode; $0.hasChosenMode = true } }
    }

    func activateProfile(_ id: UUID?) {
        guard let helper else { return }
        let state = helper.state
        helper.run("The profile couldn’t be switched.") { try await state.activateProfile(id) }
    }
}

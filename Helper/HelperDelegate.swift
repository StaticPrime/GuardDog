import AppKit
import GuardDogKit
import os
import SwiftUI

/// GuardDog Helper's app: it reaches the network filter (and keeps trying while it can't), shows the alerts the filter
/// sends it, and keeps the menu bar icon and its panel up to date.
@MainActor
final class HelperDelegate: NSObject, NSApplicationDelegate {
    let state = FilterState()
    let model = HelperModel()
    private(set) lazy var alerts = AlertPresenter(state: state, role: .helper) { destination in AppDestination.open(destination) }
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var link: FilterLink?
    private var retryDelay: TimeInterval = 2
    private let log = Logger(subsystem: GuardDogBundles.helperIdentifier, category: "Helper")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(togglePanel(_:))
        item.button?.setAccessibilityTitle("GuardDog")
        statusItem = item
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: HelperPanelView(state: state, model: model, helper: self))
        follow(self, read: { helper in
            _ = helper.state.settings
            _ = helper.state.alerts
            _ = helper.model.connection
        }, changed: { $0.updateIcon() })
        updateIcon()
        _ = alerts
        connect()
        // The filter comes back on after "Off for 5 Minutes" without saying so: the icon looks again every few seconds.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateIcon()
                self?.model.forgetOld()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        #if DEBUG
        HelperDebug.runIfRequested(self)
        #endif
    }

    // MARK: The filter

    /// The filter of the GuardDog this helper is inside of, or (in debug runs that ask for it) the sample traffic.
    private func makeLink() -> FilterLink? {
        #if DEBUG
        if HelperDebug.usesSampleData { return SampleFilterLink(presenter: .helper) }
        #endif
        return FilterConnection.forThisApp()
    }

    private func connect() {
        guard link == nil else { return }
        guard let link = makeLink() else {
            model.connection = .unavailable("GuardDog Helper isn’t inside GuardDog’s app.")
            return
        }
        self.link = link
        model.connection = .connecting
        link.onEvents = { [weak self] events in
            guard let self else { return }
            state.apply(events)
            model.apply(events)
        }
        link.onLost = { [weak self] reason in self?.lost(reason) }
        Task {
            do {
                _ = try await link.connect(role: .helper)
                _ = try await link.send(.subscribe(true))
                if case let .snapshot(records) = try await link.send(.snapshot) { model.load(records) }
                await state.attach(link)
                guard self.link === link else { return }
                model.connection = .connected
                retryDelay = 2
                log.info("Connected to GuardDog’s network filter")
            } catch {
                lost(error.localizedDescription)
            }
        }
    }

    /// The filter went away (or never answered): alerts can't be shown, so the icon says so, and GuardDog Helper tries
    /// again, waiting longer each time up to a minute.
    private func lost(_ reason: String) {
        link?.disconnect()
        link = nil
        state.detach()
        model.connection = .unavailable(reason)
        log.info("The network filter isn’t reachable: \(reason, privacy: .public)")
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    // MARK: The menu bar

    /// The icon: a shield half filled while GuardDog asks, plain while it decides silently, slashed while the filter is
    /// off, with an exclamation mark while a connection waits for an answer, and dimmed while the filter can't be reached.
    func updateIcon() {
        guard let button = statusItem?.button else { return }
        let symbol: String
        let description: String
        let settings = state.settings
        if model.connection != .connected {
            symbol = "shield"
            description = "GuardDog: the network filter isn’t reachable"
        } else if !state.alerts(for: .helper).isEmpty {
            symbol = "exclamationmark.shield.fill"
            description = "GuardDog: a connection is waiting for your answer"
        } else if !settings.filterSwitch.isOn(at: Date()) {
            symbol = "shield.slash"
            description = "GuardDog: the filter is off"
        } else if settings.mode == .ask {
            symbol = "shield.lefthalf.filled"
            description = "GuardDog: asking about new connections"
        } else {
            symbol = "shield"
            description = "GuardDog: \(settings.mode.title.lowercased())"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = model.connection != .connected
        button.toolTip = description
    }

    @objc private func togglePanel(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func closePanel() { popover.performClose(nil) }

    /// Opens GuardDog's app somewhere, from the panel.
    func open(_ destination: AppDestination) {
        closePanel()
        AppDestination.open(destination)
    }

    /// Shows the panel, for debug runs.
    func showPanel() {
        if !popover.isShown { togglePanel(nil) }
    }

    /// Runs a change, and says what went wrong if it did.
    func run(_ failure: String, _ body: @escaping () async throws -> Void) {
        Task {
            do {
                try await body()
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = failure
                alert.informativeText = error.localizedDescription
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    /// Allow for 5 Minutes, on an app the panel lists as recently blocked: everything it does, for five minutes, ahead
    /// of the rules that denied it.
    func allowForAWhile(_ identity: ProcessIdentity) {
        let rule = Rule(process: .program(ProgramMatch(identity: identity)), direction: .both, action: .allow, priority: .high,
                        lifetime: .until(Date().addingTimeInterval(300)), origin: .user)
        run("The rule couldn’t be made.") { try await self.state.add([rule]) }
        model.forget(identity)
    }

    func cancel(_ rule: Rule) {
        run("The rule couldn’t be deleted.") { try await self.state.delete([rule.id]) }
    }
}

/// What GuardDog Helper keeps besides the filter's state: whether the filter is reachable, and the connections denied
/// in the last five minutes.
@Observable
@MainActor
final class HelperModel {
    enum Connection: Equatable {
        case connecting
        case connected
        case unavailable(String)
    }

    struct Blocked: Identifiable {
        let id: UUID
        let facts: FlowFacts
        let at: Date
    }

    var connection: Connection = .connecting
    private(set) var blocked: [Blocked] = []
    /// Connections held for an answer, until they're decided.
    @ObservationIgnored private var waiting: [UUID: FlowFacts] = [:]
    static let window: TimeInterval = 5 * 60

    /// What the filter remembers, as GuardDog Helper starts: the connections it denied in the last five minutes, and the
    /// ones still waiting.
    func load(_ records: [FlowRecord]) {
        let cutoff = Date().addingTimeInterval(-Self.window)
        blocked = records.filter { $0.verdict.action == .denied && $0.facts.started >= cutoff }
            .map { Blocked(id: $0.facts.id, facts: $0.facts, at: $0.facts.started) }
            .sorted { $0.at < $1.at }
        waiting = Dictionary(records.filter { $0.verdict.action == .waiting }.map { ($0.facts.id, $0.facts) }, uniquingKeysWith: { a, _ in a })
        forgetOld()
    }

    func apply(_ events: [FilterEvent]) {
        let now = Date()
        for event in events {
            switch event {
            case let .opened(facts, verdict):
                if verdict.action == .denied {
                    blocked.append(Blocked(id: facts.id, facts: facts, at: now))
                } else if verdict.action == .waiting {
                    waiting[facts.id] = facts
                }
            case let .verdict(id, verdict):
                guard let facts = waiting.removeValue(forKey: id) else { continue }
                if verdict.action == .denied { blocked.append(Blocked(id: id, facts: facts, at: now)) }
            case let .closed(traffic):
                waiting[traffic.id] = nil
            default:
                break
            }
        }
        forgetOld()
    }

    /// Only the last five minutes are kept, and at most a few hundred.
    func forgetOld() {
        let cutoff = Date().addingTimeInterval(-Self.window)
        if blocked.contains(where: { $0.at < cutoff }) { blocked.removeAll { $0.at < cutoff } }
        if blocked.count > 500 { blocked.removeFirst(blocked.count - 500) }
    }

    func forget(_ identity: ProcessIdentity) {
        blocked.removeAll { $0.facts.app.key == identity.key }
    }

    /// The recently blocked connections by app, the most recent first.
    var blockedApps: [(identity: ProcessIdentity, items: [Blocked])] {
        let groups = Dictionary(grouping: blocked, by: \.facts.app.key)
        return groups.values
            .compactMap { items -> (ProcessIdentity, [Blocked])? in
                guard let first = items.first else { return nil }
                return (first.facts.app, items.sorted { $0.at > $1.at })
            }
            .sorted { ($0.1.first?.at ?? .distantPast) > ($1.1.first?.at ?? .distantPast) }
            .map { (identity: $0.0, items: $0.1) }
    }
}

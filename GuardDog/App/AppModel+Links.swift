import Foundation
import GuardDogKit

/// `guarddog://` links that say more than where to go, as GuardDog Helper's panel sends them (`AppLink`): the Monitor at
/// the time its chart's frame was clicked, the Monitor with an app or a host it lists as blocked chosen, an app's rules,
/// or the blocklist with an entry.
extension AppModel {
    func open(_ link: AppLink) {
        guard let destination = link.appDestination else { return }
        show(destination)
        switch destination {
        case .monitor:
            if let range = link.range { showTime(range, pageEnd: link.pageEnd) }
            if let key = link.app { Task { await choose(app: key, host: link.host) } }
        case .rules:
            if let key = link.app { Task { await focusRules(onApp: key) } }
        case .blocklists:
            if let entry = link.entry { actions.showInBlocklist(entry) }
        default:
            break
        }
    }

    /// The Monitor's chart on five minutes, live while they end about now (as the panel's did), with the time chosen
    /// across it: the list, the map and the log show that time.
    private func showTime(_ range: DateInterval, pageEnd: Date?) {
        // From Now lists only what happened since it was chosen.
        monitor.showAll()
        monitor.selection = nil
        monitor.page = .fiveMinutes
        let now = Date()
        monitor.pageEnd = pageEnd.flatMap { $0 > now.addingTimeInterval(-60) ? nil : $0 }
        monitor.chosenRange = range
    }

    /// The Monitor with an app's row chosen, or one of its hosts under it, once the list has it (GuardDog may only just
    /// have opened). A connection the panel lists was blocked in the last five minutes: the list shows now.
    private func choose(app key: String, host: String?) async {
        if monitor.chosenRange != nil || monitor.pageEnd != nil { monitor.jumpToNow() }
        let scope = host.map { TrafficScope.host(app: key, host: $0) } ?? .app(key)
        let deadline = Date().addingTimeInterval(8)
        while monitor.node(for: scope) == nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard monitor.node(for: scope) != nil else {
            // Not listed (hidden by the filter bar, say): the app at least, if it is.
            if host != nil, monitor.node(for: .app(key)) != nil { monitor.selection = .app(key) }
            return
        }
        if host == nil { mainWindow?.content.list.expand(appID: key) }
        monitor.selection = scope
    }

    /// The Rules list narrowed to an app's rules: the app as the Monitor knows it, or as a rule names it.
    private func focusRules(onApp key: String) async {
        monitor.ruleFocus = nil
        let deadline = Date().addingTimeInterval(5)
        var identity = knownIdentity(key)
        while identity == nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            identity = knownIdentity(key)
        }
        if let identity { actions.focus(on: identity) }
    }

    private func knownIdentity(_ key: String) -> ProcessIdentity? {
        monitor.identity(key) ?? state.rules.lazy.compactMap { $0.process.program?.identity }.first { $0.key == key }
    }
}

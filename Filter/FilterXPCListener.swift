import Foundation
import GuardDogKit
import os
import Security

/// The filter's XPC service, which GuardDog's app connects to. Its name is in the filter's Info.plist
/// (`NetworkExtension` ▸ `NEMachServiceName`), where the app reads it too. Only GuardDog's own app, helper, widgets and
/// command-line tool, signed by the team that signed the filter, may connect: macOS checks each one's signature before
/// the connection is accepted.
final class FilterXPCListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    static let shared = FilterXPCListener()

    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "XPC")
    private var listener: NSXPCListener?
    private var team: String?

    func start() {
        guard let info = Bundle.main.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any],
              let name = info[GuardDogBundles.machServiceKey] as? String else {
            log.fault("The filter's Info.plist names no XPC service")
            return
        }
        guard let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) else {
            // Without a team there's no telling GuardDog's app from any other program: no client is let in.
            log.fault("The filter isn't signed by a team, so it accepts no clients")
            return
        }
        self.team = team
        let listener = NSXPCListener(machServiceName: name)
        listener.setConnectionCodeSigningRequirement(GuardDogBundles.clientRequirement(team: team))
        listener.delegate = self
        listener.resume()
        self.listener = listener
        log.info("Listening as \(name, privacy: .public)")
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard team != nil else { return false }
        let client = FilterClientSession(connection: connection)
        connection.exportedInterface = FilterXPC.serviceInterface
        connection.exportedObject = client
        connection.remoteObjectInterface = FilterXPC.clientInterface
        connection.invalidationHandler = { [log] in
            FilterService.shared.remove(client)
            CaptureService.shared.clientGone(client)
            log.info("A client went away")
        }
        connection.resume()
        log.info("A client connected: process \(connection.processIdentifier), user \(connection.effectiveUserIdentifier)")
        return true
    }
}

/// One client's connection to the filter.
final class FilterClientSession: NSObject, FilterServiceXPC, @unchecked Sendable {
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "XPC")
    private weak var connection: NSXPCConnection?
    private let lock = NSLock()
    private var storedGreeting: ClientHello?
    private var subscribed = false
    private var liveTraffic = false
    /// Until when an administrator's say-so lets this client make locked changes (Settings ▸ Security).
    private var unlockedUntil: Date?
    /// The user the client runs as, as macOS says (not as the client says).
    let userID: uid_t
    /// What the client is signed as, which tells GuardDog's widgets and its command-line tool from the rest.
    private let signingID: String?

    init(connection: NSXPCConnection) {
        self.connection = connection
        userID = connection.effectiveUserIdentifier
        signingID = Self.signingIdentifier(ofProcess: connection.processIdentifier)
    }

    /// The identifier a running process is signed with. macOS has already checked that the client is one of GuardDog's
    /// parts (`clientRequirement`); this tells which.
    private static func signingIdentifier(ofProcess pid: pid_t) -> String? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
    }

    /// Whether this client may make locked changes now: run as root (`sudo guarddog`), or unlocked by an administrator
    /// lately.
    var isAdministrator: Bool {
        userID == 0 || lock.withLock { unlockedUntil.map { $0 > Date() } ?? false }
    }

    var isSubscribed: Bool { lock.withLock { subscribed } }
    /// Who the client said it is, once it has.
    var greeting: ClientHello? { lock.withLock { storedGreeting } }
    var wantsLiveTraffic: Bool { lock.withLock { subscribed && liveTraffic } }

    func hello(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard var hello = try? XPCCodec.decode(ClientHello.self, from: request) else {
            reply(XPCCodec.encode(FilterResponse.failure("The filter didn’t understand the hello.")))
            return
        }
        // GuardDog's widgets get a widget's say, and its command-line tool the command line's, whatever they call
        // themselves.
        if signingID == GuardDogBundles.widgetsIdentifier { hello.role = .widget }
        if signingID == GuardDogBundles.commandLineIdentifier { hello.role = .commandLine }
        lock.withLock { storedGreeting = hello }
        FilterService.shared.add(self)
        log.info("Hello from the \(hello.role.rawValue, privacy: .public), version \(hello.version, privacy: .public)")
        reply(XPCCodec.encode(FilterResponse.status(FilterService.shared.status())))
    }

    func call(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard let hello = greeting else {
            reply(XPCCodec.encode(FilterResponse.failure("Say hello first.")))
            return
        }
        // DNS servers' passwords never leave the filter: a server sent back without one keeps the one it has.
        guard let request = (try? XPCCodec.decode(FilterRequest.self, from: request))?.keepingDNSPasswords(from: core.currentSettings) else {
            reply(XPCCodec.encode(FilterResponse.failure("The filter didn’t understand the request.")))
            return
        }
        guard admit(request, from: hello, reply: reply) else { return }
        switch request {
        case .status:
            reply(XPCCodec.encode(FilterResponse.status(FilterService.shared.status())))
        case .snapshot:
            reply(XPCCodec.encode(FilterResponse.snapshot(FilterService.shared.snapshot(for: viewer))))
        case let .setReportRate(rate):
            lock.withLock { liveTraffic = rate == .medium }
            FilterService.shared.clientChangedRate()
            reply(XPCCodec.encode(FilterResponse.ok))
        case let .subscribe(on):
            lock.withLock { subscribed = on }
            FilterService.shared.clientChangedRate()
            reply(XPCCodec.encode(FilterResponse.ok))
        case .rules:
            reply(XPCCodec.encode(FilterResponse.rules(core.currentRules)))
        case .settings:
            reply(XPCCodec.encode(FilterResponse.settings(core.currentSettings.withholdingDNSPasswords)))
        case .alerts:
            reply(XPCCodec.encode(FilterResponse.alerts(OtherUsers.visible(core.currentAlerts, to: viewer))))
        case let .addRules(rules):
            change(reply, "Added \(rules.count) rules") { try core.addRules(rules) }
        case let .updateRules(rules):
            change(reply, "Changed \(rules.count) rules") { try core.updateRules(rules) }
        case let .deleteRules(ids):
            change(reply, "Deleted \(ids.count) rules") { try core.deleteRules(ids) }
        case let .setSettings(settings):
            change(reply, "Settings changed: mode \(settings.mode.rawValue)") { core.setSettings(settings) }
        case let .history(query):
            reply(XPCCodec.encode(FilterService.shared.history(query, for: viewer)))
        case let .chart(query):
            reply(XPCCodec.encode(FilterService.shared.chart(query)))
        case let .log(query):
            reply(XPCCodec.encode(FilterService.shared.log(query, for: viewer)))
        case .summary:
            reply(XPCCodec.encode(FilterService.shared.summary(for: viewer)))
        case let .forgetHistory(scope):
            log.info("History deleted for \(scope.isEverything ? "everything" : "\(scope.apps.count) apps and \(scope.hosts.count) hosts", privacy: .public)")
            reply(XPCCodec.encode(FilterService.shared.forgetHistory(scope)))
        case let .answer(answer):
            // An alert for someone else's connection, hidden from this client, is answered as one that isn't there. A
            // rule until logout lasts for the login session of the user macOS says the client runs as.
            change(reply, "An alert was answered: \(answer.action.rawValue), \(answer.lifetime.rawValue)") {
                try core.answer(answer, userID: userID, hidingOthersFrom: viewer)
            }
        case let .passAlert(id):
            change(reply, "An alert was passed to the fallback") { core.passAlert(id, hidingOthersFrom: viewer) }
        case .library:
            reply(XPCCodec.encode(FilterResponse.library(core.currentLibrary)))
        case let .saveProfile(profile):
            change(reply, "Profile saved") { try core.saveProfile(profile) }
        case let .deleteProfile(id):
            change(reply, "Profile deleted") { core.deleteProfile(id) }
        case let .activateProfile(id):
            change(reply, id == nil ? "Every profile turned off" : "A profile was turned on") { try core.activateProfile(id) }
        case let .saveGroup(group):
            change(reply, "Group saved (\(group.kind.rawValue))") { try core.saveGroup(group) }
        case let .deleteGroup(id):
            change(reply, "Group deleted") { try core.deleteGroup(id) }
        case let .saveBlocklist(list):
            change(reply, "Blocklist saved") { try core.saveBlocklist(list) }
        case let .saveBlocklistFile(list, file):
            change(reply, "Blocklist saved from a file (\(file.count) bytes)") { try core.saveBlocklistFile(list, file: file) }
        case let .deleteBlocklist(id):
            change(reply, "Blocklist deleted") { core.deleteBlocklist(id) }
        case let .blocklistFile(id):
            reply(XPCCodec.encode(FilterResponse.blocklistFile(core.blocklistFile(id))))
        case let .updateSubscriptions(ids):
            FilterService.shared.updateNow(ids)
            reply(XPCCodec.encode(FilterResponse.ok))
        case let .blocklistEntries(query):
            reply(XPCCodec.encode(FilterResponse.blocklistEntries(core.blocklistEntries(query))))
        case .blocklistTotals:
            reply(XPCCodec.encode(FilterResponse.blocklistTotals(core.blocklistTotals())))
        case let .blocklistMatch(host, address):
            reply(XPCCodec.encode(FilterResponse.blocklistMatch(core.blocklistMatch(host: host, address: address))))
        case let .listsNaming(names):
            reply(XPCCodec.encode(FilterResponse.listsNaming(core.lists(naming: names))))
        case let .setEntriesEnabled(entries, enabled):
            change(reply, "\(entries.count) blocklist entries turned \(enabled ? "on" : "off")") { core.setEntries(entries, enabled: enabled) }
        case let .saveNetwork(network):
            change(reply, "Network saved") { try core.saveNetwork(network) }
        case let .forgetNetworks(ids):
            change(reply, "\(ids.count) networks forgotten") { core.forgetNetworks(ids) }
        case let .noteWiFiName(name):
            change(reply, "Wi-Fi name noted") { core.noteWiFiName(name) }
        case let .changeRules(changes):
            change(reply, "Rules changed: \(changes.add.count) added, \(changes.update.count) changed, \(changes.delete.count) deleted") {
                try core.change(changes)
            }
        case .endedRules:
            reply(XPCCodec.encode(FilterResponse.endedRules(core.currentEnded)))
        case let .restoreEnded(ids):
            change(reply, "\(ids.count) ended rules brought back") { try core.restoreEnded(ids) }
        case let .forgetEnded(ids):
            change(reply, "\(ids.count) ended rules forgotten") { core.forgetEnded(ids) }
        case .backup:
            reply(XPCCodec.encode(FilterResponse.backup(FilterService.shared.backup().withholdingDNSPasswords)))
        case .backups:
            reply(XPCCodec.encode(FilterResponse.backups(FilterService.shared.automaticBackups())))
        case let .restore(backup, authorization):
            reply(XPCCodec.encode(FilterService.shared.restore(backup, authorization: authorization)))
        case let .restoreBackup(name, authorization):
            reply(XPCCodec.encode(FilterService.shared.restoreAutomatic(name, authorization: authorization)))
        case .dnsStatus:
            reply(XPCCodec.encode(FilterResponse.dnsStatus(DNSProxy.shared.activity.report())))
        case let .dnsLog(query):
            reply(XPCCodec.encode(FilterResponse.dnsLog(DNSProxy.shared.activity.entries(query, hidingOthersFrom: viewer))))
        case let .testDNS(server):
            DNSProxy.shared.test(server) { result in reply(XPCCodec.encode(FilterResponse.dnsTest(result))) }
        case let .testDNSName(server, name):
            DNSProxy.shared.test(server, name: name) { result in reply(XPCCodec.encode(FilterResponse.dnsTest(result))) }
        case let .unlock(authorization):
            guard AdminCheck.verify(authorization, right: AdminLock.right) else {
                log.info("An unlock without an administrator's authorization was turned down")
                reply(XPCCodec.encode(FilterResponse.failure("macOS didn’t confirm an administrator’s authorization.")))
                return
            }
            let until = Date().addingTimeInterval(AdminLock.unlockedFor)
            lock.withLock { unlockedUntil = until }
            log.info("Unlocked by an administrator (the \(hello.role.rawValue, privacy: .public))")
            reply(XPCCodec.encode(FilterResponse.access(unlockedUntil: until)))
        case .lock:
            lock.withLock { unlockedUntil = nil }
            reply(XPCCodec.encode(FilterResponse.access(unlockedUntil: nil)))
        case .access:
            reply(XPCCodec.encode(FilterResponse.access(unlockedUntil: userID == 0 ? .distantFuture : lock.withLock { unlockedUntil })))
        case .erase:
            log.info("Erasing everything for uninstalling (the \(hello.role.rawValue, privacy: .public))")
            reply(XPCCodec.encode(FilterService.shared.erase()))
        case let .startCapture(request):
            // Other people's programs and macOS's own take an administrator, whatever Settings ▸ Security locks.
            guard !CapturePolicy.needsAdministrator(request, requester: userID) || isAdministrator else {
                log.info("A capture beyond the asker's own programs waits for an administrator")
                reply(XPCCodec.encode(FilterResponse.locked(CapturePolicy.prompt)))
                return
            }
            reply(XPCCodec.encode(CaptureService.shared.start(request, for: self)))
        case let .stopCapture(id):
            reply(XPCCodec.encode(CaptureService.shared.stop(id, for: self)))
        }
    }

    /// Whether the request may go ahead: a change that needs an administrator (one Settings ▸ Security locks, or from
    /// the `guarddog` command any change, unless Settings ▸ Security lets it make changes without asking) only from a
    /// client an administrator unlocked, or root; each such change keeps it unlocked a while longer. Anyone may read.
    /// Answers for the filter when it may not.
    private func admit(_ request: FilterRequest, from hello: ClientHello, reply: @Sendable (Data) -> Void) -> Bool {
        let settings = core.currentSettings
        // GuardDog's widgets only read, and switch the filter and its mode (`WidgetAccess`).
        if hello.role == .widget, !WidgetAccess.allows(request, current: settings) {
            log.info("A widget's request was turned down")
            reply(XPCCodec.encode(FilterResponse.failure(WidgetAccess.refusal)))
            return false
        }
        // Whose rules a change is about (rules, alerts answered, ended rules brought back) matters only while rules for
        // everyone are locked; what a network's change does, only while switching is.
        let global = settings.security.locksGlobalRules
        let rules = global ? Dictionary(core.currentRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let alerts = global ? Dictionary(core.currentAlerts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let ended = global ? Dictionary(core.currentEnded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let networks = settings.security.locksSwitching
            ? Dictionary(core.currentLibrary.networks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let kinds = AdminLock.kinds(of: request, current: settings, by: userID, rule: { rules[$0] }, network: { networks[$0] },
                                    alert: { alerts[$0] }, ended: { ended[$0] })
        guard AdminLock.needsAdministrator(request, kinds: kinds, role: hello.role, userID: userID, settings: settings) else { return true }
        guard isAdministrator else {
            let what = kinds.isEmpty ? "a change" : kinds.map(\.rawValue).sorted().joined(separator: ", ")
            log.info("A change from the \(hello.role.rawValue, privacy: .public) (\(what, privacy: .public)) waits for an administrator")
            reply(XPCCodec.encode(FilterResponse.locked(AdminLock.prompt(for: request, kinds: kinds, security: settings.security))))
            return false
        }
        lock.withLock {
            if let until = unlockedUntil { unlockedUntil = max(until, Date().addingTimeInterval(AdminLock.unlockedFor)) }
        }
        return true
    }

    private var core: FilterCore { FilterService.shared.core }

    /// Who the connections, the alerts waiting and the DNS lookups are shown to, when Settings ▸ Security hides other
    /// people's from them; nil otherwise.
    private var viewer: uid_t? { core.currentSettings.security.hidesOtherUsers ? userID : nil }

    /// Makes a change the client asked for, says how it went, and acts on it at once.
    private func change(_ reply: @escaping @Sendable (Data) -> Void, _ summary: String, _ body: () throws -> Void) {
        do {
            try body()
            log.info("\(summary, privacy: .public) (by the \(self.greeting?.role.rawValue ?? "client", privacy: .public))")
            reply(XPCCodec.encode(FilterResponse.ok))
        } catch {
            reply(XPCCodec.encode(FilterResponse.failure(error.localizedDescription)))
        }
        FilterService.shared.decisionsChanged()
    }

    /// Sends a batch of events; a client that has gone just misses it.
    func deliver(_ events: Data) {
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ _ in }) as? FilterClientXPC else { return }
        proxy.deliver(events)
    }
}

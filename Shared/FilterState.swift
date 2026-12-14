import Foundation
import GuardDogKit
import Observation
import os

/// What the filter decides by, as GuardDog's app and its helper show it: the rules, the settings, and the connections
/// waiting for an answer. Kept up to date from the filter's events; every change is asked of the filter, which tells
/// every client what changed.
@Observable
@MainActor
final class FilterState {
    private(set) var rules: [Rule] = [] {
        didSet { recompile() }
    }
    private(set) var settings = FilterSettings() {
        didSet {
            if settings.activeProfileID != oldValue.activeProfileID { recompile() }
            // Addresses this app judges count the same networks as local as the filter does.
            if settings.advanced.extraLocalNetworks != oldValue.advanced.extraLocalNetworks {
                LocalNetworks.set(settings.advanced.extraLocalNetworks)
            }
            // GuardDog's widgets show the switch, the mode and the profile (never the sample's).
            if link is FilterConnection, settings.filterSwitch != oldValue.filterSwitch || settings.mode != oldValue.mode
                || settings.activeProfileID != oldValue.activeProfileID {
                WidgetReloads.request()
            }
        }
    }
    private(set) var alerts: [PendingAlert] = []
    /// Profiles, networks, groups and blocklists.
    private(set) var library = RuleLibrary() {
        didSet { if library.groups != oldValue.groups { recompile() } }
    }
    /// Temporary rules that ended lately (read when they're shown).
    private(set) var ended: [EndedRule] = []
    /// Something the filter tells about (a profile switched, a new network, a subscription failing).
    @ObservationIgnored var onNotice: ((FilterNotice) -> Void)?
    /// What one of this client's captures recorded (Capture Traffic…).
    @ObservationIgnored var onCapture: ((CaptureBatch) -> Void)?
    /// Whether the rules and settings have come from the filter.
    private(set) var isLoaded = false
    /// Until when the filter lets this client make the changes Settings ▸ Security locks without asking an
    /// administrator again; nil when it doesn't. `.distantFuture` when this client runs as root.
    private(set) var unlockedUntil: Date?
    /// Asks an administrator for the say-so a locked change needs (macOS's dialog, saying `prompt`), and runs the body
    /// with it in the form the filter checks. The self-test stands in for the dialog.
    @ObservationIgnored var askAdministrator: (_ prompt: String, _ body: (Data) async throws -> Void) async throws -> Void = { prompt, body in
        try await AdminAuthorization.run(right: AdminLock.right, prompt: prompt, body)
    }

    @ObservationIgnored private(set) var link: FilterLink?
    @ObservationIgnored private(set) var compiled = CompiledRules([])
    @ObservationIgnored private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pugglesoft.GuardDog", category: "Rules")

    /// The rules that apply now, compiled: those in the profile that's on (or every profile), in groups that are on.
    private func recompile() {
        let library = library, active = settings.activeProfileID
        compiled = CompiledRules(rules.filter { library.applies($0, activeProfile: active) })
    }

    /// Connected: the rules, settings and alerts as the filter has them now.
    func attach(_ link: FilterLink) async {
        self.link = link
        do {
            if case let .rules(rules) = try await link.send(.rules) { self.rules = rules }
            if case let .settings(settings) = try await link.send(.settings) { self.settings = settings }
            if case let .alerts(alerts) = try await link.send(.alerts) { self.alerts = alerts }
            if case let .library(library) = try await link.send(.library) { self.library = library }
            if case let .access(until) = try await link.send(.access) { unlockedUntil = until }
            isLoaded = true
        } catch {
            log.error("Reading the rules failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func detach() {
        link = nil
        alerts = []
        isLoaded = false
        unlockedUntil = nil
    }

    /// Takes in what the filter says changed.
    func apply(_ events: [FilterEvent]) {
        for event in events {
            switch event {
            case let .rules(rules): self.rules = rules
            case let .settings(settings): self.settings = settings
            case let .alerts(alerts): self.alerts = alerts
            case let .library(library): self.library = library
            case let .notice(notice): onNotice?(notice)
            case let .capture(batch): onCapture?(batch)
            default: break
            }
        }
    }

    /// The rules again, with how often each was used (which the filter doesn't send with every connection).
    func refreshRules() async {
        // Set only when they differ: the lists, the sidebar and the map would all be worked out again for nothing.
        guard let link, case let .rules(rules)? = try? await link.send(.rules), rules != self.rules else { return }
        self.rules = rules
    }

    // MARK: Looking up

    func rule(_ id: UUID) -> Rule? { rules.first { $0.id == id } }

    /// The profile that's on.
    var activeProfile: Profile? { library.profile(settings.activeProfileID) }

    /// The mode in effect: the profile's, when the profile that's on has one.
    var mode: FilterMode { activeProfile?.mode ?? settings.mode }

    /// Whether a rule comes from a subscribed group: it can be turned off, not changed.
    func isSubscribed(_ rule: Rule) -> Bool { library.group(rule.groupID)?.isRemote == true }

    var reviewCount: Int { rules.count { $0.needsReview } }
    var temporaryCount: Int { rules.count { $0.lifetime.isTemporary } }

    /// The rules that apply to a connection, the one that decides first. Rules that last a time are left out once it's
    /// up; the filter knows about the rest (an app quitting, a logout).
    func matchingRules(_ facts: FlowFacts, now: Date = Date()) -> [RuleMatch] {
        compiled.matching(facts) { rule in rule.lifetime.endDate.map { now < $0 } ?? true }
    }

    /// The rules about one app: made for it (or another of its programs, `ProcessIdentity.covers`), with or without a
    /// process connecting for it.
    func rules(about identity: ProcessIdentity) -> [Rule] {
        rules.filter { rule in
            guard case let .program(program) = rule.process else { return false }
            return program.checksIdentity ? program.identity.covers(identity) : program.identity.location == identity.location
        }
    }

    /// The alerts this client shows.
    func alerts(for role: ClientRole) -> [PendingAlert] {
        alerts.filter { $0.presenter == role }
    }

    // MARK: Changing

    func add(_ rules: [Rule]) async throws { try await perform(.addRules(rules)) }
    func update(_ rules: [Rule]) async throws { try await perform(.updateRules(rules)) }
    func delete(_ ids: [UUID]) async throws { try await perform(.deleteRules(ids)) }
    func answer(_ answer: AlertAnswer) async throws { try await perform(.answer(answer)) }
    /// The person can't be interrupted now: the fallback decides the alert, and lists it for review.
    func passAlert(_ id: UUID) async throws { try await perform(.passAlert(id)) }
    func change(_ changes: RuleChanges) async throws {
        guard !changes.isEmpty else { return }
        try await perform(.changeRules(changes))
    }

    func activateProfile(_ id: UUID?) async throws { try await perform(.activateProfile(id)) }
    func save(_ profile: Profile) async throws { try await perform(.saveProfile(profile)) }
    func deleteProfile(_ id: UUID) async throws { try await perform(.deleteProfile(id)) }
    func save(_ group: RuleGroup) async throws { try await perform(.saveGroup(group)) }
    func deleteGroup(_ id: UUID) async throws { try await perform(.deleteGroup(id)) }
    func save(_ list: Blocklist) async throws { try await perform(.saveBlocklist(list)) }
    /// Adds a blocklist kept on this Mac from a file's content, or puts a file's entries in place of such a list's.
    func saveFile(_ list: Blocklist, _ file: Data) async throws { try await perform(.saveBlocklistFile(list, file)) }

    /// What a blocklist lists, and for one kept on this Mac its file: nil while a list isn't downloaded yet.
    func blocklistFile(_ id: UUID) async throws -> BlocklistFile? {
        guard case let .blocklistFile(file) = try await ask(.blocklistFile(id)) else { throw FilterLinkError.unexpected }
        return file
    }
    func deleteBlocklist(_ id: UUID) async throws { try await perform(.deleteBlocklist(id)) }
    func updateSubscriptions(_ ids: [UUID]) async throws { try await perform(.updateSubscriptions(ids)) }
    func setEntries(_ entries: [String], enabled: Bool) async throws { try await perform(.setEntriesEnabled(entries, enabled)) }
    func save(_ network: KnownNetwork) async throws { try await perform(.saveNetwork(network)) }
    func forgetNetworks(_ ids: [String]) async throws { try await perform(.forgetNetworks(ids)) }
    func noteWiFiName(_ name: String?) async throws { try await perform(.noteWiFiName(name)) }
    func restoreEnded(_ ids: [UUID]) async throws {
        try await perform(.restoreEnded(ids))
        await refreshEnded()
    }
    func forgetEnded(_ ids: [UUID]) async throws {
        try await perform(.forgetEnded(ids))
        await refreshEnded()
    }

    /// The temporary rules that ended lately, again.
    func refreshEnded() async {
        guard let link, case let .endedRules(ended)? = try? await link.send(.endedRules) else { return }
        self.ended = ended
    }

    /// A page of blocklist entries.
    func entries(_ query: BlocklistEntryQuery) async throws -> BlocklistEntryPage {
        guard let link else { throw FilterLinkError.notConnected }
        switch try await link.send(.blocklistEntries(query)) {
        case let .blocklistEntries(page): return page
        case let .failure(message): throw FilterLinkError(message)
        default: throw FilterLinkError.unexpected
        }
    }

    /// How many connections each blocklist denied, and all of them together; nil when the filter can't say (it isn't
    /// running, or it's from before it counted them).
    func blocklistTotals() async -> BlocklistTotals? {
        guard let link, case let .blocklistTotals(totals)? = try? await link.send(.blocklistTotals) else { return nil }
        return totals
    }

    /// Asks the filter something that answers with a value.
    func ask(_ request: FilterRequest) async throws -> FilterResponse {
        let response = try await send(request)
        if case let .failure(message) = response { throw FilterLinkError(message) }
        return response
    }

    /// Changes the settings: `edit` is applied to them as they are now.
    func change(_ edit: (inout FilterSettings) -> Void) async throws {
        var new = settings
        edit(&new)
        guard new != settings else { return }
        let old = settings
        settings = new
        do {
            try await perform(.setSettings(new))
        } catch {
            settings = old
            throw error
        }
    }

    /// Approves rules made without asking: they leave To Review.
    func approve(_ ids: [UUID]) async throws {
        let approved = rules.filter { ids.contains($0.id) && $0.needsReview }.map { rule -> Rule in
            var rule = rule
            rule.needsReview = false
            return rule
        }
        try await update(approved)
    }

    func setEnabled(_ ids: [UUID], _ enabled: Bool) async throws {
        try await update(rules.filter { ids.contains($0.id) && $0.isEnabled != enabled }.map { rule -> Rule in
            var rule = rule
            rule.isEnabled = enabled
            return rule
        })
    }

    func perform(_ request: FilterRequest) async throws {
        switch try await send(request) {
        case .ok: break
        case let .failure(message): throw FilterLinkError(message)
        default: throw FilterLinkError.unexpected
        }
    }

    // MARK: The administrator lock

    /// Whether locked changes go through now without asking.
    var isUnlocked: Bool { unlockedUntil.map { $0 > Date() } ?? false }

    /// Sends a request. When Settings ▸ Security locks what it changes, asks an administrator, then sends it again.
    private func send(_ request: FilterRequest) async throws -> FilterResponse {
        guard let link else { throw FilterLinkError.notConnected }
        // As the filter tells what it changes (`FilterClientSession.admit`).
        let global = settings.security.locksGlobalRules
        let rulesByID = global ? Self.byID(rules) : [:], alertsByID = global ? Self.byID(alerts) : [:]
        let endedByID = global ? Self.byID(ended) : [:]
        let networksByID = settings.security.locksSwitching ? Self.byID(library.networks) : [:]
        let kinds = AdminLock.kinds(of: request, current: settings, by: getuid(), rule: { rulesByID[$0] }, network: { networksByID[$0] },
                                    alert: { alertsByID[$0] }, ended: { endedByID[$0] })
        var response = try await link.send(request)
        if case let .locked(prompt) = response {
            try await unlock(prompt: prompt)
            response = try await link.send(request)
        }
        if case .locked = response { throw FilterLinkError("The change needs an administrator.") }
        // The filter keeps the lock open a while after each locked change, as here.
        if let until = unlockedUntil, until > Date(), until != .distantFuture, AdminLock.needsAdministrator(kinds, security: settings.security) {
            unlockedUntil = max(until, Date().addingTimeInterval(AdminLock.unlockedFor))
        }
        return response
    }

    private static func byID<Value: Identifiable>(_ values: [Value]) -> [Value.ID: Value] {
        Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Asks an administrator and tells the filter: for a few minutes, locked changes from here go through without
    /// asking. Throws `AdminAuthorization.Canceled` when the dialog is closed.
    func unlock(prompt: String = "GuardDog wants to make changes an administrator has locked.") async throws {
        guard let link else { throw FilterLinkError.notConnected }
        try await askAdministrator(prompt) { form in
            switch try await link.send(.unlock(form)) {
            case let .access(until): self.unlockedUntil = until
            case let .failure(message): throw FilterLinkError(message)
            default: throw FilterLinkError.unexpected
            }
        }
    }

    /// Locks again at once: the next locked change asks.
    func lockNow() async {
        guard let link, case let .access(until)? = try? await link.send(.lock) else { return }
        unlockedUntil = until
    }

    /// How long locked changes go through, as the filter has it.
    func refreshAccess() async {
        guard let link, case let .access(until)? = try? await link.send(.access) else { return }
        unlockedUntil = until
    }
}

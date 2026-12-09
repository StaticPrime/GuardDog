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
        didSet { compiled = CompiledRules(rules) }
    }
    private(set) var settings = FilterSettings()
    private(set) var alerts: [PendingAlert] = []
    /// Whether the rules and settings have come from the filter.
    private(set) var isLoaded = false

    @ObservationIgnored private(set) var link: FilterLink?
    @ObservationIgnored private(set) var compiled = CompiledRules([])
    @ObservationIgnored private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pugglesoft.GuardDog", category: "Rules")

    /// Connected: the rules, settings and alerts as the filter has them now.
    func attach(_ link: FilterLink) async {
        self.link = link
        do {
            if case let .rules(rules) = try await link.send(.rules) { self.rules = rules }
            if case let .settings(settings) = try await link.send(.settings) { self.settings = settings }
            if case let .alerts(alerts) = try await link.send(.alerts) { self.alerts = alerts }
            isLoaded = true
        } catch {
            log.error("Reading the rules failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func detach() {
        link = nil
        alerts = []
        isLoaded = false
    }

    /// Takes in what the filter says changed.
    func apply(_ events: [FilterEvent]) {
        for event in events {
            switch event {
            case let .rules(rules): self.rules = rules
            case let .settings(settings): self.settings = settings
            case let .alerts(alerts): self.alerts = alerts
            default: break
            }
        }
    }

    /// The rules again, with how often each was used (which the filter doesn't send with every connection).
    func refreshRules() async {
        guard let link, case let .rules(rules)? = try? await link.send(.rules) else { return }
        self.rules = rules
    }

    // MARK: Looking up

    func rule(_ id: UUID) -> Rule? { rules.first { $0.id == id } }

    var reviewCount: Int { rules.count { $0.needsReview } }
    var temporaryCount: Int { rules.count { $0.lifetime.isTemporary } }

    /// The rules that apply to a connection, the one that decides first. Rules that last a time are left out once it's
    /// up; the filter knows about the rest (an app quitting, a logout).
    func matchingRules(_ facts: FlowFacts, now: Date = Date()) -> [RuleMatch] {
        compiled.matching(facts) { rule in rule.lifetime.endDate.map { now < $0 } ?? true }
    }

    /// The rules about one app: made for it, with or without a process connecting for it.
    func rules(about identity: ProcessIdentity) -> [Rule] {
        rules.filter { rule in
            guard case let .program(program) = rule.process else { return false }
            return program.checksIdentity ? program.identity.key == identity.key : program.identity.path == identity.path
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

    private func perform(_ request: FilterRequest) async throws {
        guard let link else { throw FilterLinkError("GuardDog isn’t connected to its network filter.") }
        switch try await link.send(request) {
        case .ok: break
        case let .failure(message): throw FilterLinkError(message)
        default: throw FilterLinkError("GuardDog’s network filter answered something unexpected.")
        }
    }
}

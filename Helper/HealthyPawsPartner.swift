import AppKit
import GuardDogKit
import os

/// GuardDog Helper's side of working with HealthyPaws, PuggleSoft's malware scanner. It answers HealthyPaws Helper, and
/// no one else, at `PuggleLink.guardDog`; asks, if no one has yet, whether the two should work together; and while they
/// do, sends HealthyPaws a program that was stopped from reaching a place on a malware, phishing, scam or threat-address
/// list.
@MainActor
final class HealthyPawsPartner: NSObject, NSXPCListenerDelegate {
    private unowned let helper: HelperDelegate
    private var listener: NSXPCListener?
    private var isStarted = false
    private var pacing = CheckPacing()
    private var memory = HealthyPawsMemory.stored
    /// Whether a blocklist entry is on a list of places that attack people, as the filter last said.
    private var judged: [String: (isThreat: Bool, at: Date)] = [:]
    private lazy var catalog: [CatalogEntry] = {
        let app = Bundle(url: FilterConnection.appBundleURL)
        guard let url = app?.url(forResource: "blocklist-catalog", withExtension: "json") else { return [] }
        return (try? BlocklistCatalog.load(from: url)) ?? []
    }()
    private let log = Logger(subsystem: GuardDogBundles.helperIdentifier, category: "HealthyPaws")

    private static let off = "Working with HealthyPaws is turned off in GuardDog."

    init(helper: HelperDelegate) {
        self.helper = helper
        super.init()
    }

    func start() {
        isStarted = true
        // Only the launch agent's copy has the name HealthyPaws looks for.
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == GuardDogBundles.helperAgentLabel { listen() }
        DistributedNotificationCenter.default().addObserver(forName: HealthyPaws.consentChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if HealthyPaws.consent.isOn != nil { HealthyPawsPrompt.close() } }
        }
        DistributedNotificationCenter.default().addObserver(forName: HealthyPaws.appOpened, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        look()
    }

    private func look() {
        Task { await lookForHealthyPaws() }
    }

    private func listen() {
        let listener = NSXPCListener(machServiceName: PuggleLink.guardDog)
        listener.setConnectionCodeSigningRequirement(
            PuggleLink.requirement([PuggleLink.healthyPawsHelper], team: HealthyPaws.team))
        listener.delegate = self
        listener.resume()
        self.listener = listener
    }

    nonisolated func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: GuardDogLink.self)
        connection.exportedObject = Session(self)
        connection.resume()
        return true
    }

    /// As the helper starts, which it does after every update, and each time GuardDog is opened: takes the answer given
    /// in HealthyPaws, or asks, if no one has answered in either.
    private func lookForHealthyPaws() async {
        guard await HealthyPaws.sync() != nil, HealthyPaws.consent.isOn == nil else { return }
        // HealthyPaws asks first when both could, so this waits to see whether it does.
        try? await Task.sleep(for: .seconds(8))
        guard let theirs = await HealthyPaws.sync(), !theirs.isAsking, HealthyPaws.consent.isOn == nil else { return }
        HealthyPawsPrompt.show()
    }

    // MARK: Sending HealthyPaws what was stopped

    /// The filter's events: a connection a blocklist stopped may be worth having its program checked.
    func notice(_ events: [FilterEvent], waiting: [UUID: FlowFacts]) {
        guard isStarted, HealthyPaws.isOn else { return }
        for event in events {
            switch event {
            case let .opened(facts, verdict):
                consider(facts, verdict)
            case let .verdict(id, verdict):
                if let facts = waiting[id] { consider(facts, verdict) }
            default:
                break
            }
        }
    }

    private func consider(_ facts: FlowFacts, _ verdict: FlowVerdict) {
        guard verdict.action == .denied, verdict.reason == .blocklist, let entry = verdict.entry, facts.direction == .outgoing,
              let program = SuspectProgram.of(app: facts.app, via: facts.via, ownTeam: PuggleLink.team),
              !threatLists.isEmpty, let link = helper.currentLink else { return }
        Task {
            guard await isThreat(entry, link) else { return }
            send(program, after: facts)
        }
    }

    private var threatLists: Set<UUID> { ThreatLists.ids(of: helper.state.library.blocklists, catalog: catalog) }

    private func isThreat(_ entry: String, _ link: FilterLink) async -> Bool {
        if let known = judged[entry], Date().timeIntervalSince(known.at) < 600 { return known.isThreat }
        let isThreat = await !threats(among: [entry], link).isEmpty
        if judged.count > 2_000 { judged.removeAll() }
        judged[entry] = (isThreat, Date())
        return isThreat
    }

    /// Which of these names or entries a list of places that attack people has.
    private func threats(among names: [String], _ link: FilterLink) async -> Set<String> {
        let threats = threatLists
        guard !threats.isEmpty, !names.isEmpty, case let .listsNaming(found)? = try? await link.send(.listsNaming(names)) else {
            return []
        }
        return Set(found.filter { !threats.isDisjoint(with: $0.value) }.keys)
    }

    private func send(_ program: ProcessIdentity, after facts: FlowFacts) {
        let now = Date()
        guard pacing.take(program: program.checkPath, host: facts.remoteName,
                          isWatched: memory.isWatching(program, now: now), now: now) else { return }
        if program == facts.via {
            memory.remember(program, for: facts.app)
            memory.store()
        }
        let report = ReportRequest(path: program.checkPath,
                                   evidence: [LinkEvidence(kind: .blocklisted, detail: facts.remoteName, date: now)],
                                   caller: .guardDog)
        let team = HealthyPaws.team
        Task {
            do {
                // HealthyPaws tells the person itself, when it finds something.
                _ = try await HealthyPawsClient(team: team).report(report)
            } catch {
                log.info("HealthyPaws couldn’t be asked to check a program: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Answering HealthyPaws

    fileprivate var status: GuardDogStatus {
        GuardDogStatus(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
    }

    /// HealthyPaws says where it stands, and hears where GuardDog does.
    fileprivate func hear(_ theirs: LinkConsent) -> LinkConsent {
        HealthyPaws.keep(HealthyPaws.consent.merged(with: theirs))
        // An answer given there, or the question on screen there, settles it here.
        if theirs.isOn != nil || theirs.isAsking { HealthyPawsPrompt.close() }
        var mine = HealthyPaws.consent
        mine.isAsking = HealthyPawsPrompt.isShown
        return mine
    }

    private func history(_ link: FilterLink) async -> [HistoryHost] {
        let now = Date()
        let everything = HistoryQuery(interval: DateInterval(start: now.addingTimeInterval(-366 * CheckPacing.day), end: now))
        guard case let .history(hosts)? = try? await link.send(.history(everything)) else { return [] }
        return hosts
    }

    fileprivate func activity(_ request: ProgramRequest) async -> NetworkSummary {
        guard HealthyPaws.isOn, let link = helper.currentLink else { return NetworkSummary() }
        let activity = ProgramActivity(path: request.path, hosts: await history(link))
        let listed = await threats(among: activity.destinations.map(\.host), link)
        return NetworkSummary(firstSeen: activity.firstSeen, destinations: activity.destinations.map {
            NetworkSummary.Destination(host: $0.host, lastSeen: $0.lastSeen, connections: $0.connections,
                                       isBlocklisted: listed.contains($0.host))
        })
    }

    fileprivate func watch(_ request: WatchRequest) -> LinkAnswer {
        guard HealthyPaws.isOn else { return LinkAnswer(error: Self.off) }
        memory.watch(request.path, until: request.until, now: Date())
        memory.store()
        return LinkAnswer()
    }

    /// Cuts a program off from the network, which the person asked for in HealthyPaws. The rules are asked of the filter
    /// directly: where Settings ▸ Security locks them, HealthyPaws is told so, rather than left waiting on a password.
    fileprivate func block(_ request: BlockRequest) async -> LinkAnswer {
        guard HealthyPaws.isOn else { return LinkAnswer(error: Self.off) }
        guard request.path.hasPrefix("/") else { return LinkAnswer(error: "There’s no program there to cut off.") }
        guard let link = helper.currentLink else {
            return LinkAnswer(error: "GuardDog’s network filter isn’t reachable, so nothing was cut off.")
        }
        let identities = await history(link).map(\.app)
        let executable = Bundle(url: URL(fileURLWithPath: request.path))?.executableURL?.path ?? request.path
        let reason = String(request.reason.filter { !$0.isNewline }.prefix(200))
        let rules = CutOffRules.rules(for: request.path, executable: executable, identities: identities, routes: memory.routes,
                                      notes: "\(reason) HealthyPaws asked GuardDog to cut it off.")
        do {
            switch try await link.send(.addRules(rules)) {
            case .ok:
                break
            case .locked:
                return LinkAnswer(error: "GuardDog’s rules are locked to an administrator. Deny it in GuardDog instead.")
            case let .failure(message):
                return LinkAnswer(error: message)
            default:
                return LinkAnswer(error: FilterLinkError.unexpected.message)
            }
        } catch {
            return LinkAnswer(error: error.localizedDescription)
        }
        let name = ((request.path as NSString).lastPathComponent as NSString).deletingPathExtension
        helper.notifier.say(key: "healthypaws|" + request.path, title: "GuardDog cut off \(name)",
                            body: "You asked for it in HealthyPaws. The rule is in GuardDog’s Rules.", destination: .rules)
        return LinkAnswer()
    }

    /// One connection's end of the line.
    private nonisolated final class Session: NSObject, GuardDogLink, Sendable {
        private let partner: HealthyPawsPartner

        init(_ partner: HealthyPawsPartner) { self.partner = partner }

        private static let notUnderstood = "GuardDog didn’t understand that. Update GuardDog."

        func status(reply: @escaping @Sendable (Data) -> Void) {
            Task { @MainActor [partner] in reply(PuggleLink.encode(partner.status)) }
        }

        func consent(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
            guard let theirs = PuggleLink.decode(LinkConsent.self, from: request) else {
                return reply(PuggleLink.encode(LinkConsent()))
            }
            Task { @MainActor [partner] in reply(PuggleLink.encode(partner.hear(theirs))) }
        }

        func networkSummary(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
            guard let request = PuggleLink.decode(ProgramRequest.self, from: request) else {
                return reply(PuggleLink.encode(NetworkSummary()))
            }
            Task { @MainActor [partner] in reply(PuggleLink.encode(await partner.activity(request))) }
        }

        func watch(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
            guard let request = PuggleLink.decode(WatchRequest.self, from: request) else {
                return reply(PuggleLink.encode(LinkAnswer(error: Self.notUnderstood)))
            }
            Task { @MainActor [partner] in reply(PuggleLink.encode(partner.watch(request))) }
        }

        func block(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
            guard let request = PuggleLink.decode(BlockRequest.self, from: request) else {
                return reply(PuggleLink.encode(LinkAnswer(error: Self.notUnderstood)))
            }
            Task { @MainActor [partner] in reply(PuggleLink.encode(await partner.block(request))) }
        }
    }
}

private extension HealthyPawsMemory {
    static let key = "HealthyPawsMemory"

    static var stored: HealthyPawsMemory {
        HelperPreferences.sharedDefaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(HealthyPawsMemory.self, from: $0) } ?? HealthyPawsMemory()
    }

    func store() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        HelperPreferences.sharedDefaults.set(data, forKey: Self.key)
    }
}

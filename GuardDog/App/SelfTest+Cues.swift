#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of sound and notification rules, rule owners, Settings ▸ Notifications and ▸ Advanced, and
/// the alert's keys, against the sample filter. Sounds are counted, not heard: self-tests run quietly.
extension SelfTest {
    static func checkCues(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        check("self-tests make no sound", Chimes.shared.isSilent)

        // A sound rule covering everything: the sample's traffic plays it, while GuardDog Helper isn't running.
        let sound = Rule(process: .any, direction: .both, action: .playSound, sound: "blip")
        try? await state.add([sound])
        let before = Chimes.shared.startedCount
        check("a Play Sound rule plays while GuardDog Helper isn’t running", await waitFor(10) { Chimes.shared.startedCount > before },
              "\(Chimes.shared.startedCount) of \(before)")
        app.settings.helper.playsSoundRules = false
        // Sounds already on their way may still start (a busy Mac takes longer): from when a whole second passes
        // without one, none may. Were the setting ignored, the sample's traffic would keep them coming.
        var quiet = Chimes.shared.startedCount
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            if Chimes.shared.startedCount == quiet { break }
            quiet = Chimes.shared.startedCount
        }
        try? await Task.sleep(for: .seconds(3))
        check("turning sounds off in Settings ▸ Notifications stops them", Chimes.shared.startedCount == quiet,
              "\(Chimes.shared.startedCount - quiet) played")
        app.settings.helper.playsSoundRules = true
        try? await state.delete([sound.id])

        let notify = Rule(process: .any, direction: .both, action: .notify)
        let shown = app.notifier.recorded.count
        try? await state.add([notify])
        check("a Show Notification rule notifies", await waitFor(10) { app.notifier.recorded.count > shown })
        try? await state.delete([notify.id])

        // The editor.
        let draft = RuleDraft(rule: nil, programs: [SampleTraffic.safari], vias: [:])
        draft.action = .playSound
        draft.sound = "chirp"
        draft.noticeScope = .denied
        draft.owner = .system
        let made = try? draft.makeRule()
        check("the editor makes a Play Sound rule with its sound, scope and owner",
              made?.action == .playSound && made?.sound == "chirp" && made?.noticeScope == .denied && made?.owner == .system)
        draft.action = .allow
        check("a rule that plays nothing keeps no sound", (try? draft.makeRule())?.sound == nil)
        check("the editor offers everyone, macOS and the person using GuardDog as owners",
              Array(draft.owners.prefix(3)) == [.anyone, .system, .user(UInt32(getuid()))])
        draft.lifetime = .oneMinute
        let now = Date()
        check("a rule can last a minute", (try? draft.makeRule(now: now))?.lifetime == .until(now.addingTimeInterval(60)))
        check("sound and notification rules read as what they do", made?.sentence.hasPrefix("Play “Chirp” when") == true, made?.sentence ?? "")

        // Settings.
        SettingsWindowController.show(app, pane: .notifications)
        let settingsWindow = NSApp.windows.first { $0.identifier?.rawValue == "GuardDogSettings" }
        let tabs = (settingsWindow?.contentViewController as? NSTabViewController)?.tabViewItems.map(\.label) ?? []
        check("Settings has Notifications and Advanced panes", tabs.contains("Notifications") && tabs.contains("Advanced"), tabs.joined(separator: ", "))
        settingsWindow?.close()

        // Settings ▸ Advanced: more networks count as the local network, in the app as in the filter.
        try? await state.change { $0.advanced.extraLocalNetworks = ["198.18.0.0/15"] }
        check("networks added in Settings ▸ Advanced count as the local network", await waitFor { IPAddress("198.18.3.3")?.scope == .localNetwork })
        try? await state.change { $0.advanced.extraLocalNetworks = [] }
        check("and stop counting once removed", await waitFor { IPAddress("198.18.3.3")?.scope == .internet })

        await checkAlertKeys(app)
        await checkPassingAlerts()
    }

    /// The alert's keys and modifiers, on an alert made here (not shown).
    private static func checkAlertKeys(_ app: AppModel) async {
        let model = AlertModel(state: app.state, show: { _ in })
        let facts = FlowFacts(id: UUID(), started: Date(), direction: .outgoing, transport: .tcp,
                              remote: NetworkEndpoint(address: "203.0.113.9", port: 443), local: nil, remoteHostname: "sync.example.net",
                              app: SampleTraffic.syncTool, via: nil, pid: 4242, appInstance: nil, userID: getuid())
        model.begin(PendingAlert(facts: facts, firstSeen: Date()), settings: app.state.settings)
        check("an alert takes no keys in its first moment", !model.handleKey("0"))
        model.isArmed = true
        let lifetimes: [(String, AlertLifetime)] = [("0", .oneMinute), ("5", .fiveMinutes), ("h", .oneHour), ("t", .oneDay), ("1", .forever)]
        check("0, 5, H, T and 1 choose a minute, five minutes, an hour, a day and forever",
              lifetimes.allSatisfy { key, lifetime in model.handleKey(key) && model.lifetime == lifetime })
        model.lifetime = .once
        model.moveLifetime(by: 1)
        check("→ moves to the next lifetime", model.lifetime == .oneMinute)
        check("D and C open Details and Notes", model.handleKey("d") && model.section == .details && model.handleKey("c") && model.section == .notes)
        check("W and I mean nothing without warnings or a developer’s policy", !model.handleKey("w") && !model.handleKey("i"))
        model.lifetime = .oneHour
        model.modifiers = .shift
        check("Shift answers once", model.effectiveLifetime == .once)
        model.modifiers = .option
        check("⌥ answers for ever", model.effectiveLifetime == .forever)
        model.modifiers = []
        check("otherwise the lifetime chosen", model.effectiveLifetime == .oneHour)

        // Preselected choices, from Settings ▸ Alerts.
        try? await app.state.change { $0.alertPreselectsPort = true }
        model.begin(PendingAlert(facts: facts, firstSeen: Date()), settings: app.state.settings)
        check("an alert can start with only the port chosen", model.onlyPort)
        try? await app.state.change { $0.alertPreselectsPort = false }

        // Clicks and keys other programs make up.
        if let source = CGEventSource(stateID: .privateState), let posted = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
            posted.setIntegerValueField(.eventSourceUnixProcessID, value: 4242)
            check("a key another program posted is told from the person’s own", NSEvent(cgEvent: posted).map(KeyablePanel.isSimulated) == true)
            posted.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            check("a key from the keyboard isn’t", NSEvent(cgEvent: posted).map(KeyablePanel.isSimulated) == false)
        }
        model.ignoreSimulatedInput()
        check("the alert says when it ignored made-up input", model.ignoredInput)
    }

    /// An alert passed while a full-screen app is in front: the fallback decides it, and lists it for review.
    private static func checkPassingAlerts() async {
        let link = SampleFilterLink(presenter: .app)
        _ = try? await link.connect(role: .app)
        defer { link.disconnect() }
        var alerts: [PendingAlert] = []
        let found = await waitFor(8) {
            Task { if case let .alerts(list)? = try? await link.send(.alerts) { alerts = list } }
            return !alerts.isEmpty
        }
        guard found, let alert = alerts.first else {
            check("the sample filter asks about the sync tool", false)
            return
        }
        _ = try? await link.send(.passAlert(alert.id))
        var rules: [Rule] = []
        if case let .rules(list)? = try? await link.send(.rules) { rules = list }
        var remaining: [PendingAlert] = alerts
        if case let .alerts(list)? = try? await link.send(.alerts) { remaining = list }
        check("a passed alert is decided by the fallback and listed for review",
              !remaining.contains { $0.id == alert.id }
                  && rules.contains { $0.origin == .fallback && $0.needsReview && $0.process.program?.identity == alert.facts.app })
    }
}
#endif

import Foundation
import Testing
@testable import GuardDogKit

/// The table of settings `guarddog settings` reaches: every setting the filter, GuardDog Helper and GuardDog keep, each
/// described once.
struct ToolSettingsTableTests {
    /// Every setting kept in each place, its optional ones set so the settings inside them are found too.
    static var kept: [SettingsStorage: Set<String>] {
        var filter = FilterSettings()
        filter.autoAnswer = AutoAnswer(after: 30, action: .allow)
        filter.activeProfileID = UUID()
        var helper = HelperPreferences()
        helper.alertSound = "bell"
        helper.panelHotKey = HotKey(keyCode: 0x05, modifiers: [.control, .option], key: "G")
        helper.monitorHotKey = HotKey(keyCode: 0x60, modifiers: [], key: "F5")
        var app = AppPreferences()
        app.myLocation = [8.54, 47.37]
        let filterKeys = SettingsKeys.entries(of: FilterSettings()) + SettingsKeys.entries(of: filter)
        let helperKeys = SettingsKeys.entries(of: HelperPreferences(), whole: SettingsTable.whole(.helper))
            + SettingsKeys.entries(of: helper, whole: SettingsTable.whole(.helper))
        let appKeys = SettingsKeys.entries(of: AppPreferences()) + SettingsKeys.entries(of: app)
        return [.filter: Set(filterKeys.map(\.key)), .helper: Set(helperKeys.map(\.key)), .app: Set(appKeys.map(\.key)),
                .updates: [AppPreferences.automaticUpdatesKey]]
    }

    @Test("every setting kept has a key, a pane and a description, and every key is a setting: catches a setting added and left out")
    func everySettingDescribed() {
        let kept = Self.kept
        for (storage, paths) in kept {
            for path in paths.sorted() {
                #expect(SettingsTable.item(storage, path: path) != nil, "\(storage.rawValue)’s \(path) has no key in the settings table")
            }
        }
        for item in SettingsTable.items {
            #expect(kept[item.storage]?.contains(item.path) == true, "\(item.key) isn’t a setting that’s kept")
            #expect(!item.summary.isEmpty, "\(item.key) says nothing")
            #expect(item.summary.first?.isUppercase == true, "\(item.key)’s description starts in lower case")
            #expect(item.summary.last != ".", "\(item.key)’s description ends with a full stop")
        }
    }

    @Test("keys are unique apart from capitals, never a pane's word, and every pane has settings: catches keys that name two things")
    func uniqueKeys() {
        let keys = SettingsTable.items.map { $0.key.lowercased() }
        #expect(Set(keys).count == keys.count)
        for pane in SettingsPane.allCases {
            #expect(!keys.contains(pane.word.lowercased()) && !keys.contains(pane.rawValue.lowercased()), "\(pane.word)")
            #expect(SettingsTable.items.contains { $0.pane == pane }, "\(pane.title) has no settings")
            #expect(SettingsPane(word: pane.word) == pane && SettingsPane(word: pane.title) == pane)
        }
        // GuardDog Helper's and GuardDog's own start with their pane; the filter's keep the keys they always had.
        for item in SettingsTable.items where item.storage == .helper || item.storage == .app {
            #expect(item.key == "\(item.pane.rawValue).\(item.path)", "\(item.key)")
        }
        for item in SettingsTable.items where item.storage == .filter { #expect(item.key == item.path, "\(item.key)") }
    }

    @Test("an enumeration lists its words, as they're kept, each with its title: catches choices that drift from the settings")
    func enumerationChoices() {
        var filter = FilterSettings()
        filter.autoAnswer = AutoAnswer(after: 30, action: .allow)
        let kept: [SettingsStorage: Any] = [.filter: filter, .helper: HelperPreferences(), .app: AppPreferences()]
        for item in SettingsTable.items {
            guard let settings = kept[item.storage] else { continue }
            let words = SettingsKeys.choices(for: item.path, in: settings)
            if words.isEmpty {
                #expect(item.choices.isEmpty || item.kind == .sound, "\(item.key) lists words it isn’t kept as")
            } else {
                #expect(!item.choices.isEmpty, "\(item.key) takes only some words, and doesn’t say which")
                #expect(Set(item.choices.map(\.name)).isSubset(of: words), "\(item.key)")
                #expect(item.choices.allSatisfy { !$0.summary.isEmpty }, "\(item.key)")
            }
        }
        #expect(SettingsTable.item("autoAnswer.action")?.choices.map(\.name) == ["allow", "deny"])
        #expect(SettingsTable.item("menuBar.iconStyle")?.choices.map(\.name) == ["glyph", "glyphAndChart", "glyphAndBars", "glyphAndMeter"])
        let sounds = SettingsTable.item("notifications.alertSound")?.choices.map(\.name) ?? []
        #expect(sounds.contains("bell") && sounds.contains("system:Glass") && !sounds.contains("drip"))
    }

    @Test("keys are found apart from capitals; panes and the first part of keys name several; a near miss is suggested")
    func lookup() throws {
        guard case let .item(mode) = try SettingsLookup.target("MODE") else { Issue.record("mode"); return }
        #expect(mode.key == "mode")
        guard case let .group(_, alerts) = try SettingsLookup.target("alerts") else { Issue.record("alerts"); return }
        #expect(alerts.map(\.key).contains("defaultLifetime") && alerts.map(\.key).contains("alerts.confirmsWithReturnAndEscape"))
        guard case let .group(_, dns) = try SettingsLookup.target("dns") else { Issue.record("dns"); return }
        #expect(dns.allSatisfy { $0.key.hasPrefix("dns.") })
        guard case let .group(_, menuBar) = try SettingsLookup.target("menuBar") else { Issue.record("menuBar"); return }
        #expect(menuBar.count == SettingsTable.items.filter { $0.pane == .menuBar }.count)
        #expect(throws: CommandLineError(.misuse, "“iconStyle” isn’t a setting. Did you mean “menuBar.iconStyle”? Run “guarddog settings” to see them.")) {
            try SettingsLookup.target("iconStyle")
        }
        #expect(throws: CommandLineError(.misuse, "“dns.isOff” isn’t a setting. Did you mean “dns.isOn”? Run “guarddog settings” to see them.")) {
            try SettingsLookup.target("dns.isOff")
        }
        #expect(SettingsLookup.filterStructure("DNS") == "dns" && SettingsLookup.filterStructure("menuBar") == nil)
    }
}

/// `guarddog settings`, run as typed against the sample filter and preferences in memory.
struct ToolSettingsCommandTests {
    static func helper(_ preferences: MemoryPreferences) -> HelperPreferences {
        preferences.data(forKey: HelperPreferences.key).flatMap { try? JSONDecoder().decode(HelperPreferences.self, from: $0) } ?? HelperPreferences()
    }

    /// GuardDog's own preferences as they're kept: only what guarddog wrote.
    static func storedApp(_ preferences: MemoryPreferences) -> [String: Any] {
        preferences.data(forKey: AppPreferences.key).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Text with its lines joined again, as it reads before it's wrapped to the terminal.
    static func unwrapped(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Runs guarddog as root, as sudo does.
    static func runAsRoot(_ line: String, sample: SampleChannel, preferences: MemoryPreferences?) async -> ToolRun {
        let console = MemoryConsole()
        let environment = ToolEnvironment(console: console, connect: { sample }, preferences: preferences, now: { sample.now },
                                          timeZone: ToolHarness.utc, userID: 0, version: "1.0.0 (3)", installedApps: { [] })
        let status = await GuardDogTool.run(ToolHarness.words(line), environment: environment)
        return ToolRun(status: status, output: console.output, error: console.error, data: console.data)
    }

    @Test("settings lists every setting pane by pane, with its value as it's typed: catches panes or settings left out")
    func list() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let run = await ToolHarness.run("settings", sample: sample, preferences: preferences)
        #expect(run.status == 0)
        #expect(run.error.isEmpty)
        let lines = run.output.components(separatedBy: "\n")
        #expect(lines.first == "General")
        #expect(lines.contains { $0.hasPrefix("  mode ") && $0.contains(" ask ") && $0.contains("What happens to a connection no rule covers") })
        #expect(lines.contains { $0.hasPrefix("  dns.isOn ") && $0.contains(" on ") })
        #expect(lines.contains { $0.hasPrefix("  dns.servers ") && $0.contains("Quad9, Cloudflare") })
        #expect(lines.contains { $0.hasPrefix("  autoAnswer ") && $0.contains(" off ") })
        #expect(!lines.contains { $0.hasPrefix("  autoAnswer.after") })
        #expect(lines.contains { $0.hasPrefix("  menuBar.iconStyle ") && $0.contains(" glyph ") })
        #expect(lines.contains { $0.hasPrefix("  general.automaticUpdates ") && $0.contains(" on ") })
        #expect(lines.contains { $0.hasPrefix("  monitor.myLocation ") && $0.contains(" automatic ") })
        let headings = lines.filter { !$0.isEmpty && !$0.hasPrefix(" ") }
        #expect(headings == SettingsPane.allCases.map(\.title))

        let listed = await ToolHarness.run("settings --json", sample: sample, preferences: preferences)
        let json = try #require(try listed.json() as? [[String: Any]])
        let keys = json.compactMap { $0["key"] as? String }
        #expect(Set(keys).count == keys.count)
        // How an alert answers by itself is listed whole while it's off.
        #expect(keys.count == SettingsTable.items.count - 2)
        let mode = try #require(json.first { $0["key"] as? String == "mode" })
        #expect(mode["value"] as? String == "ask" && mode["default"] as? String == "allowSilently" && mode["pane"] as? String == "general")
        #expect(mode["choices"] as? [String] == ["ask", "allowSilently", "denySilently"])
        #expect((mode["summary"] as? String)?.isEmpty == false && mode["readOnly"] == nil)
        // GuardDog Helper always runs: whether it opens at login is no longer a setting.
        #expect(!keys.contains("general.helperAtLogin") && json.allSatisfy { $0["readOnly"] == nil })
        let profile = try #require(json.first { $0["key"] as? String == "activeProfileID" })
        #expect(profile["value"] is NSNull && profile["default"] is NSNull)
        #expect(json.first { $0["key"] as? String == "menuBar.iconStyle" }?["pane"] as? String == "menu-bar")
    }

    @Test("--pane lists one pane, and --changed only what isn't as it starts: catches filters that leave others in")
    func listFilters() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let menuBar = await ToolHarness.run("settings --pane menu-bar", sample: sample, preferences: preferences)
        #expect(menuBar.status == 0)
        #expect(menuBar.output.hasPrefix("Menu Bar\n  menuBar.showsIcon "))
        #expect(!menuBar.output.contains("mode"))
        #expect(await ToolHarness.run("settings --pane sideways", sample: sample, preferences: preferences).status == 2)
        #expect(await ToolHarness.run("settings --pane menu-bar --changed", sample: sample, preferences: preferences).output
            == "Every setting in Menu Bar is as it starts.\n")

        _ = await ToolHarness.run("settings set menuBar.iconStyle glyphAndChart", sample: sample, preferences: preferences)
        let run = await ToolHarness.run("settings list --changed --json", sample: sample, preferences: preferences)
        let changed = try #require(try run.json() as? [[String: Any]])
        let keys = changed.compactMap { $0["key"] as? String }
        #expect(keys.contains("menuBar.iconStyle") && keys.contains("mode") && keys.contains("dns.isOn"))
        #expect(!keys.contains("menuBar.showsIcon") && !keys.contains("fallback"))
    }

    @Test("settings get shows one setting in full, several in a table, and JSON: catches keys that aren't found")
    func get() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let mode = await ToolHarness.run("settings get MODE", sample: sample, preferences: preferences)
        #expect(mode.status == 0)
        let lines = mode.output.components(separatedBy: "\n")
        #expect(lines.first == "mode = ask")
        #expect(Self.unwrapped(mode.output).contains("In Settings ▸ General; it starts as allowSilently."))
        #expect(lines.contains { $0.hasPrefix("  ask ") && $0.hasSuffix(" Ask") })
        #expect(lines.contains { $0.hasPrefix("  denySilently ") && $0.hasSuffix(" Deny Silently") })

        let dns = await ToolHarness.run("settings get dns", sample: sample, preferences: preferences)
        #expect(dns.output.hasPrefix("DNS\n  dns.isOn "))
        #expect(dns.output.components(separatedBy: "\n").filter { $0.hasPrefix("  dns.") }.count == 6)

        let both = await ToolHarness.run("settings get dns.servers menuBar.iconStyle --json", sample: sample, preferences: preferences)
        let json = try #require(try both.json() as? [[String: Any]])
        #expect(json.map { $0["key"] as? String } == ["dns.servers", "menuBar.iconStyle"])
        #expect((json[0]["value"] as? [[String: Any]])?.first?["name"] as? String == "Quad9")
        #expect(json[1]["value"] as? String == "glyph")

        let full = await ToolHarness.run("settings get dns.servers", sample: sample, preferences: preferences)
        #expect(full.output.hasPrefix("dns.servers = [{"))
        let missing = await ToolHarness.run("settings get dns.isOff", sample: sample, preferences: preferences)
        #expect(missing.status == 2)
        #expect(missing.error.contains("Did you mean “dns.isOn”?"))
        let off = await ToolHarness.run("settings get autoAnswer.after", sample: sample, preferences: preferences)
        #expect(off.output.hasPrefix("autoAnswer.after = none\n") && Self.unwrapped(off.output).contains("once autoAnswer is on"))
    }

    @Test("settings set changes the filter's settings through the filter, the mode marked chosen: catches changes that don't arrive")
    func setFilter() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        sample.change { $0.hasChosenMode = false }
        let run = await ToolHarness.run("settings set mode deny", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "mode is now denySilently.\n")
        #expect(sample.settings.mode == .denySilently && sample.settings.hasChosenMode)
        #expect(await ToolHarness.run("settings set mode denySilently", sample: sample).output == "mode is already denySilently.\n")

        let several = await ToolHarness.run("settings set dns.isOn off historyRetention Year defaultLifetime oneHour", sample: sample)
        #expect(several.status == 0)
        #expect(several.output.hasPrefix("Changed 3 settings:\n"))
        #expect(several.output.contains("dns.isOn") && several.output.contains("on → off"))
        #expect(!sample.settings.dns.isOn && sample.settings.historyRetention == .year && sample.settings.defaultLifetime == .oneHour)

        // Choosing the mode while saying it wasn't chosen keeps it so.
        _ = await ToolHarness.run("settings set mode ask hasChosenMode off", sample: sample)
        #expect(sample.settings.mode == .ask && !sample.settings.hasChosenMode)
    }

    @Test("a value a setting can't take is refused, saying what it takes, and nothing changes: catches values passed on")
    func refusals() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let before = sample.settings
        for (line, message) in [
            ("settings set mode sometimes", "mode is ask, allow or deny, not “sometimes”."),
            ("settings set historyRetention forever", "historyRetention is week, month, threeMonths or year, not “forever”."),
            ("settings set dns.isOn maybe", "dns.isOn is on or off, not “maybe”."),
            ("settings set menuBar.iconStyle sparkly", "menuBar.iconStyle is glyph, glyphAndChart, glyphAndBars or glyphAndMeter, not “sparkly”."),
            ("settings set autoAnswer.action ask", "autoAnswer.action is allow or deny, not “ask”."),
            ("settings set notifications.soundVolume 150%", "notifications.soundVolume is from 0 to 1, or a percentage (70%), not “150%”."),
            ("settings set advanced.extraLocalNetworks nowhere", "“nowhere” isn’t an address, a range (192.0.2.10-192.0.2.20) or a network (192.0.2.0/24)."),
            ("settings set mode ask dns.isOn", "Give dns.isOn a value: guarddog settings set <key> <value> [<key> <value>…]."),
            ("settings set dns.isOn on menuBar sparkly", "“menuBar” names several settings: set them one at a time, such as menuBar.showsIcon."),
        ] {
            let run = await ToolHarness.run(line, sample: sample, preferences: preferences)
            #expect(run.status == 2, "\(line)")
            #expect(run.error == message + "\n", "\(line)")
        }
        // One refused, none changes.
        #expect(await ToolHarness.run("settings set dns.isOn off menuBar.iconStyle sparkly", sample: sample, preferences: preferences).status == 2)
        #expect(sample.settings == before)
        #expect(preferences.data(forKey: HelperPreferences.key) == nil && preferences.announcements.isEmpty)
    }

    @Test("GuardDog Helper's and GuardDog's own preferences are written where they share them, and announced: catches changes no one sees")
    func setPersonal() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let run = await ToolHarness.run("settings set menuBar.iconStyle glyphAndChart menuBar.iconInColor on", sample: sample, preferences: preferences)
        #expect(run.status == 0)
        #expect(run.output.hasPrefix("Changed 2 settings:\n  menuBar.iconStyle    glyph → glyphAndChart\n  menuBar.iconInColor  off → on"))
        #expect(Self.helper(preferences).iconStyle == .glyphAndChart && Self.helper(preferences).iconInColor)
        #expect(preferences.announcements == [HelperPreferences.changedNotification.rawValue])

        // GuardDog's own: only what changed is written, so what GuardDog hasn't read over yet isn't covered up.
        let map = await ToolHarness.run("settings set monitor.mapStyle satellite", sample: sample, preferences: preferences)
        #expect(map.output == "monitor.mapStyle is now satellite.\n")
        #expect(Self.storedApp(preferences).keys.sorted() == ["mapStyle"])
        #expect(Self.storedApp(preferences)["mapStyle"] as? String == "satellite")
        #expect(preferences.announcements.last == AppPreferences.changedNotification.rawValue)
        // Given, a choice is written even when it's as it starts, for the same reason.
        _ = await ToolHarness.run("settings set monitor.meterStyle rate", sample: sample, preferences: preferences)
        #expect(Self.storedApp(preferences).keys.sorted() == ["mapStyle", "meterStyle"])

        let updates = await ToolHarness.run("settings set general.automaticUpdates off", sample: sample, preferences: preferences)
        #expect(updates.output == "general.automaticUpdates is now off.\n")
        #expect(preferences.bool(forKey: AppPreferences.automaticUpdatesKey) == false)

        let gone = await ToolHarness.run("settings set general.helperAtLogin off", sample: sample, preferences: preferences)
        #expect(gone.status != 0 && Self.storedApp(preferences)["helperAtLogin"] == nil)

        // While guarddog asks before every change, the person's own settings ask an administrator too, before anything is
        // written; one dialog does for the filter's and the person's together. Reading never asks.
        sample.allowsCommandLine = false
        let asked = sample.administratorAsked
        #expect(await ToolHarness.run("settings get menuBar.showsIcon", sample: sample, preferences: preferences).status == 0)
        #expect(sample.administratorAsked == asked)
        let mine = await ToolHarness.run("settings set menuBar.showsIcon off", sample: sample, preferences: preferences)
        #expect(mine.status == 0, "\(mine.error)")
        #expect(sample.administratorAsked == asked + 1 && !Self.helper(preferences).showsIcon)
        sample.relock()
        let both = await ToolHarness.run("settings set menuBar.showsIcon on mode deny", sample: sample, preferences: preferences)
        #expect(both.status == 0, "\(both.error)")
        #expect(sample.administratorAsked == asked + 2 && Self.helper(preferences).showsIcon && sample.settings.mode == .denySilently)
    }

    @Test("while guarddog asks before every change, the person's own settings aren't written unless an administrator says yes: catches a quiet change through guarddog")
    func personalAsks() async throws {
        let sample = SampleChannel(now: ToolHarness.now, administratorSaysYes: false, allowsCommandLine: false)
        let preferences = MemoryPreferences()
        let refused = await ToolHarness.run("settings set menuBar.showsIcon off", sample: sample, preferences: preferences)
        #expect(refused.status == 2 && refused.error.contains("No administrator"))
        #expect(sample.administratorAsked == 1)
        #expect(Self.helper(preferences).showsIcon && preferences.announcements.isEmpty)
        let dry = await ToolHarness.run("settings set menuBar.showsIcon off --dry-run", sample: sample, preferences: preferences)
        #expect(dry.status == 0 && sample.administratorAsked == 1, "a dry run changes nothing, so it asks nothing")
        let read = await ToolHarness.run("settings --pane menu-bar", sample: sample, preferences: preferences)
        #expect(read.status == 0 && sample.administratorAsked == 1)
    }

    @Test("a dry run says what would change and changes nothing, the person's own included: catches dry runs that write")
    func dryRun() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let run = await ToolHarness.run("settings set mode deny menuBar.showsIcon off --dry-run", sample: sample, preferences: preferences)
        #expect(run.output == "Would set mode to denySilently and menuBar.showsIcon to off. Nothing changed: this was a dry run.\n")
        #expect(sample.settings.mode == .ask)
        #expect(preferences.data(forKey: HelperPreferences.key) == nil && preferences.announcements.isEmpty)
        let dry = await ToolHarness.run("settings set mode deny --dry-run --json", sample: sample, preferences: preferences)
        let json = try #require(try dry.json() as? [String: Any])
        #expect(json["dryRun"] as? Bool == true)
        let change = try #require((json["wouldChange"] as? [[String: Any]])?.first)
        #expect(change["key"] as? String == "mode" && change["value"] as? String == "denySilently" && change["previous"] as? String == "ask")
        #expect(change["changed"] as? Bool == true)
    }

    @Test("profiles by name, as GuardDog switches them; networks, times and lists in words: catches values only JSON could give")
    func friendlyValues() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let presenting = try #require(sample.library.profiles.first { $0.name == "Presenting" })
        let on = await ToolHarness.run("settings set activeProfileID presenting", sample: sample, preferences: preferences)
        #expect(on.status == 0)
        #expect(on.output == "activeProfileID is now Presenting.\n")
        #expect(sample.settings.activeProfileID == presenting.id)
        #expect(sample.requests.contains(.activateProfile(presenting.id)))
        #expect(await ToolHarness.run("settings set activeProfileID none", sample: sample, preferences: preferences).status == 0)
        #expect(sample.settings.activeProfileID == nil)

        _ = await ToolHarness.run("settings set unknownNetwork \"Public Wi-Fi\"", sample: sample, preferences: preferences)
        let publicWiFi = try #require(sample.library.profiles.first { $0.name == "Public Wi-Fi" })
        #expect(sample.settings.unknownNetwork == .activate(publicWiFi.id))
        _ = await ToolHarness.run("settings set unknownNetwork off", sample: sample, preferences: preferences)
        #expect(sample.settings.unknownNetwork == .activate(nil))
        #expect(await ToolHarness.run("settings get unknownNetwork", sample: sample, preferences: preferences).output.hasPrefix("unknownNetwork = off\n"))

        _ = await ToolHarness.run("settings set filterSwitch 15m", sample: sample, preferences: preferences)
        #expect(sample.settings.filterSwitch == .offUntil(ToolHarness.now.addingTimeInterval(900)))
        #expect(await ToolHarness.run("settings get filterSwitch", sample: sample, preferences: preferences).output
            .hasPrefix("filterSwitch = off until 2025-12-06 06:01\n"))
        _ = await ToolHarness.run("settings set filterSwitch on", sample: sample, preferences: preferences)
        #expect(sample.settings.filterSwitch == .on)

        _ = await ToolHarness.run("settings set autoAnswer \"allow after 30s\"", sample: sample, preferences: preferences)
        #expect(sample.settings.autoAnswer == AutoAnswer(after: 30, action: .allow))
        _ = await ToolHarness.run("settings set autoAnswer.after 2m", sample: sample, preferences: preferences)
        #expect(sample.settings.autoAnswer == AutoAnswer(after: 120, action: .allow))
        _ = await ToolHarness.run("settings set autoAnswer off", sample: sample, preferences: preferences)
        #expect(sample.settings.autoAnswer == nil)
        // Turned on as GuardDog's Settings window turns it on, when a part is set while it's off.
        _ = await ToolHarness.run("settings set autoAnswer.action allow", sample: sample, preferences: preferences)
        #expect(sample.settings.autoAnswer == AutoAnswer(after: 60, action: .allow))

        // A dry run: made, the networks would count as the local network for every test running alongside this one.
        let networks = try await ToolHarness.run("settings set advanced.extraLocalNetworks \"10.9.0.0/16, 192.0.2.1-192.0.2.9\" --dry-run --json",
                                                 sample: sample, preferences: preferences).decoded(SettingsWouldChange.self)
        #expect(networks.wouldChange.map(\.key) == ["advanced.extraLocalNetworks"])
        #expect(networks.wouldChange.first?.value == ["10.9.0.0/16", "192.0.2.1-192.0.2.9"])
        #expect(sample.settings.advanced.extraLocalNetworks.isEmpty)
        _ = await ToolHarness.run("settings set dns.unencryptedProfiles presenting", sample: sample, preferences: preferences)
        #expect(sample.settings.dns.unencryptedProfiles == [presenting.id])
        _ = await ToolHarness.run("settings set dns.exceptions none", sample: sample, preferences: preferences)
        #expect(sample.settings.dns.exceptions.isEmpty)

        _ = await ToolHarness.run("settings set notifications.soundVolume 50% notifications.alertSound glass", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).soundVolume == 0.5 && Self.helper(preferences).alertSound == "system:Glass")
        #expect(await ToolHarness.run("settings set notifications.alertSound drip", sample: sample, preferences: preferences).status == 2)
        _ = await ToolHarness.run("settings set notifications.alertSound none", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).alertSound == nil)

        _ = await ToolHarness.run("settings set menuBar.panelWidgets \"denied, Rate Meters wide\"", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).panelWidgets == PanelWidgetLayout([PanelWidget(.denied), PanelWidget(.rateMeters, .wide)]))
        #expect(await ToolHarness.run("settings get menuBar.panelWidgets", sample: sample, preferences: preferences).output
            .hasPrefix("menuBar.panelWidgets = denied, rateMeters wide\n"))
        _ = await ToolHarness.run("settings set menuBar.panelWidgets standard", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).panelWidgets == .standard)
    }

    @Test("keyboard shortcuts as typed or as menus write them, refused when they'd get in the way: catches shortcuts that can't work")
    func shortcuts() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let set = await ToolHarness.run("settings set menuBar.panelHotKey control-option-g", sample: sample, preferences: preferences)
        #expect(set.output == "menuBar.panelHotKey is now ⌃⌥G.\n")
        #expect(Self.helper(preferences).panelHotKey == HotKey(keyCode: 0x05, modifiers: [.control, .option], key: "G"))
        _ = await ToolHarness.run("settings set menuBar.monitorHotKey ⌘⇧M", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).monitorHotKey == HotKey(keyCode: 0x2E, modifiers: [.command, .shift], key: "M"))
        _ = await ToolHarness.run("settings set menuBar.monitorHotKey F6", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).monitorHotKey == HotKey(keyCode: 0x61, modifiers: [], key: "F6"))
        let one = await ToolHarness.run("settings set menuBar.panelHotKey cmd+c", sample: sample, preferences: preferences)
        #expect(one.status == 2 && one.error.contains("at least two of ⌘, ⌥, ⌃ and ⇧"))
        let macOS = await ToolHarness.run("settings set menuBar.panelHotKey ⇧⌘3", sample: sample, preferences: preferences)
        #expect(macOS.status == 2 && macOS.error.contains("one of macOS’s own shortcuts"))
        _ = await ToolHarness.run("settings set menuBar.panelHotKey none", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).panelHotKey == nil)
        let shown = await ToolHarness.run("settings get menuBar.monitorHotKey --json", sample: sample, preferences: preferences)
        let json = try #require(try shown.json() as? [[String: Any]])
        #expect((json.first?["value"] as? [String: Any])?["keyCode"] as? Int == 0x61)
    }

    @Test("where the map's lines start: a country or a place, which turns Location Services off as the Settings window does")
    func myLocation() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        _ = await ToolHarness.run("settings set monitor.usesLocationServices on", sample: sample, preferences: preferences)
        preferences.set(try JSONEncoder().encode([8.5, 47.4]), forKey: LocationServicesPlace.key)
        let run = await ToolHarness.run("settings set monitor.myLocation Switzerland", sample: sample, preferences: preferences)
        #expect(run.status == 0)
        #expect(run.output.contains("monitor.myLocation") && run.output.contains("automatic → Switzerland"))
        #expect(run.output.contains("monitor.usesLocationServices") && run.output.contains("on → off"))
        #expect(run.error.contains("Location Services no longer places this Mac on the map"))
        #expect(Self.storedApp(preferences)["myLocation"] as? [Double] == [7.46, 46.72])
        #expect(!Self.helper(preferences).usesLocationServices)
        #expect(preferences.data(forKey: LocationServicesPlace.key) == nil)
        #expect(preferences.announcements.contains(LocationServicesPlace.changedNotification.rawValue))

        _ = await ToolHarness.run("settings set monitor.myLocation \"47.37°N, 122.5°W\"", sample: sample, preferences: preferences)
        #expect(Self.storedApp(preferences)["myLocation"] as? [Double] == [-122.5, 47.37])
        #expect(await ToolHarness.run("settings get monitor.myLocation", sample: sample, preferences: preferences).output
            .hasPrefix("monitor.myLocation = 47.37°N, 122.50°W\n"))
        _ = await ToolHarness.run("settings set monitor.myLocation automatic", sample: sample, preferences: preferences)
        #expect(Self.storedApp(preferences)["myLocation"] is NSNull)
        #expect(await ToolHarness.run("settings set monitor.myLocation Atlantis", sample: sample, preferences: preferences).status == 2)
    }

    @Test("reset puts settings back, a pane's or every one (asking first), leaving the few that would lock people out")
    func reset() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        _ = await ToolHarness.run("settings set menuBar.iconStyle glyphAndBars menuBar.flashesOnDeny off notifications.notifiesDenied on",
                                  sample: sample, preferences: preferences)
        let one = await ToolHarness.run("settings reset menuBar.iconStyle", sample: sample, preferences: preferences)
        #expect(one.output == "menuBar.iconStyle is back to glyph, as it starts.\n")
        #expect(Self.helper(preferences).iconStyle == .glyph && !Self.helper(preferences).flashesOnDeny)
        _ = await ToolHarness.run("settings reset menu-bar", sample: sample, preferences: preferences)
        #expect(Self.helper(preferences).flashesOnDeny && Self.helper(preferences).notifiesDenied)
        #expect(await ToolHarness.run("settings reset menuBar.iconStyle", sample: sample, preferences: preferences).output
            == "menuBar.iconStyle is already as it starts: glyph.\n")

        let asking = await ToolHarness.run("settings reset --all", sample: sample, preferences: preferences)
        #expect(asking.status == 2 && asking.error.contains("--yes"))
        #expect(sample.settings.mode == .ask)
        let dry = await ToolHarness.run("settings reset --all --dry-run", sample: sample, preferences: preferences)
        #expect(dry.output.hasPrefix("Would put ") && dry.output.contains("settings back as they start"))
        let all = await ToolHarness.run("settings reset --all --yes", sample: sample, preferences: preferences)
        #expect(all.status == 0)
        #expect(all.output.hasPrefix("Put ") && all.output.contains("mode") && all.output.contains("ask → allowSilently"))
        // Only what changed is said, not every setting that was already as it starts.
        #expect(!all.output.contains("already"))
        #expect(sample.settings.mode == .allowSilently && sample.settings.dns == DNSSettings() && sample.settings.unknownNetwork == .nothing)
        #expect(sample.settings.hasChosenMode)
        #expect(Self.helper(preferences) == HelperPreferences())
        // Written as they start, so what an earlier GuardDog kept elsewhere doesn't come back.
        #expect(Self.storedApp(preferences).keys.sorted() == ["mapStyle", "meterStyle", "myLocation", "rateUnit", "showsLocalNetwork"])
        #expect(preferences.bool(forKey: AppPreferences.automaticUpdatesKey) == true)
        let changed = await ToolHarness.run("settings --changed --json", sample: sample, preferences: preferences)
        let json = try #require(try changed.json() as? [[String: Any]])
        #expect(json.compactMap { $0["key"] as? String } == ["hasChosenMode"])
        #expect(await ToolHarness.run("settings reset --all --yes", sample: sample, preferences: preferences).output
            == "Every setting is already as it starts.\n")
        #expect(await ToolHarness.run("settings reset menu-bar dns", sample: sample, preferences: preferences).output
            == "Every setting in Menu Bar and DNS is already as it starts.\n")
        #expect(await ToolHarness.run("settings reset --all mode", sample: sample, preferences: preferences).status == 2)
        #expect(await ToolHarness.run("settings reset", sample: sample, preferences: preferences).status == 2)
    }

    @Test("with sudo, the filter's settings change and the person's own are refused, as they'd be root's: catches writes to the wrong place")
    func sudo() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let preferences = MemoryPreferences()
        let personal = await Self.runAsRoot("settings set menuBar.iconStyle glyphAndChart", sample: sample, preferences: preferences)
        #expect(personal.status == 2)
        #expect(personal.error == "GuardDog’s own preferences are each person’s: run this without sudo.\n")
        #expect(await Self.runAsRoot("settings get menuBar.iconStyle", sample: sample, preferences: preferences).status == 2)
        #expect(await Self.runAsRoot("settings --pane menu-bar", sample: sample, preferences: preferences).status == 2)
        let mixed = await Self.runAsRoot("settings set mode deny menuBar.showsIcon off", sample: sample, preferences: preferences)
        #expect(mixed.status == 2 && sample.settings.mode == .ask)

        let filter = await Self.runAsRoot("settings set mode deny", sample: sample, preferences: preferences)
        #expect(filter.status == 0 && sample.settings.mode == .denySilently)
        let list = await Self.runAsRoot("settings", sample: sample, preferences: preferences)
        #expect(list.status == 0 && list.output.contains("  mode ") && !list.output.contains("menuBar."))
        #expect(list.error == "Only the filter’s settings are listed. GuardDog’s own preferences are each person’s: run this without sudo.\n")
        let reset = await Self.runAsRoot("settings reset --all --yes", sample: sample, preferences: preferences)
        #expect(reset.status == 0 && sample.settings.mode == .allowSilently)
        #expect(reset.error.contains("Only the filter’s settings are put back."))
        #expect(preferences.announcements.isEmpty)
    }

    @Test("a guarddog that can't reach the person's preferences still shows and changes the filter's, and says why")
    func noPreferences() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let list = await ToolHarness.run("settings", sample: sample)
        #expect(list.status == 0 && list.error.hasPrefix("Only the filter’s settings are listed. GuardDog’s preferences can’t be reached"))
        let get = await ToolHarness.run("settings get menuBar.iconStyle", sample: sample)
        #expect(get.status == 1 && get.error.contains("run the one inside GuardDog.app"))
        let set = await ToolHarness.run("settings set mode deny", sample: sample)
        #expect(set.status == 0 && sample.settings.mode == .denySilently)
    }

    @Test("Settings ▸ Security changes ask an administrator, as every way of changing them does")
    func security() async throws {
        let sample = SampleChannel(now: ToolHarness.now)
        let run = await ToolHarness.run("settings set security.hidesOtherUsers on", sample: sample)
        #expect(run.status == 0 && sample.settings.security.hidesOtherUsers)
        #expect(sample.administratorAsked == 1)
        let refusing = SampleChannel(now: ToolHarness.now, administratorSaysYes: false)
        let refused = await ToolHarness.run("settings set security.hidesOtherUsers on", sample: refusing)
        #expect(refused.status == 2 && !refusing.settings.security.hidesOtherUsers)
    }
}

/// Where GuardDog keeps its own preferences now: in the defaults its app, its helper and guarddog share, read over once
/// from where an earlier version kept them.
struct ToolSettingsPreferencesTests {
    /// Defaults of the test's own, emptied when it's done.
    static func defaults(_ body: (UserDefaults, UserDefaults) throws -> Void) rethrows {
        let names = ["guarddog-tests-shared-\(UUID().uuidString)", "guarddog-tests-own-\(UUID().uuidString)"]
        defer { names.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) } }
        guard let shared = UserDefaults(suiteName: names[0]), let own = UserDefaults(suiteName: names[1]) else { return }
        try body(shared, own)
    }

    @Test("choices an earlier GuardDog kept in its own defaults are read over once, filling only what isn't kept yet")
    func migration() throws {
        try Self.defaults { shared, own in
            own.set("total", forKey: "MonitorMeterStyle")
            own.set(false, forKey: "MonitorShowsLocalNetwork")
            own.set([8.54, 47.37], forKey: "MonitorMyLocation")
            own.set("muted", forKey: "MonitorMapStyle")
            // guarddog set the map style before GuardDog opened again.
            shared.set(Data(#"{"mapStyle":"satellite"}"#.utf8), forKey: AppPreferences.key)
            let read = AppPreferences.load(from: shared, earlier: own)
            #expect(read.meterStyle == .total && !read.showsLocalNetwork && read.myLocation == [8.54, 47.37])
            #expect(read.mapStyle == .satellite && read.rateUnit == .bytes)
            // Kept whole: read once, never again.
            own.set("bits", forKey: "MonitorRateUnit")
            own.removeObject(forKey: "MonitorMeterStyle")
            let again = AppPreferences.load(from: shared, earlier: own)
            #expect(again == read)
            let kept = try #require(shared.data(forKey: AppPreferences.key).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
            #expect(kept.keys.sorted() == AppPreferences.CodingKeys.allCases.map(\.rawValue).sorted())
        }
    }

    @Test("Automatic is kept as null, so it's never taken for a choice not made yet; a place that isn't one is left out")
    func coding() throws {
        let data = try JSONEncoder().encode(AppPreferences())
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["myLocation"] is NSNull)
        let odd = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"myLocation":[400,10],"meterStyle":"sideways","rateUnit":"bits"}"#.utf8))
        #expect(odd.myLocation == nil && odd.meterStyle == .rate && odd.rateUnit == .bits)
        // Whether GuardDog Helper opened at login, kept by an earlier version, is left unread, and isn't written again.
        let earlier = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"helperAtLogin":false,"rateUnit":"bits"}"#.utf8))
        let rewritten = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(earlier)) as? [String: Any])
        #expect(earlier.rateUnit == .bits && rewritten["helperAtLogin"] == nil)
        // GuardDog Helper's: what can't be read takes its default; the icon's rates keep their first name.
        let helper = try JSONDecoder().decode(HelperPreferences.self, from: Data(#"{"iconStyle":"glyphAndMeter","soundVolume":"loud"}"#.utf8))
        #expect(helper.iconStyle == .glyphAndRates && helper.soundVolume == 0.7)
    }

    @Test("Automatic Updates is read over once from where GuardDog kept it, and is on unless turned off")
    func automaticUpdates() {
        Self.defaults { shared, own in
            #expect(AppPreferences.automaticUpdates(in: shared))
            own.set(false, forKey: AppPreferences.automaticUpdatesKey)
            AppPreferences.moveAutomaticUpdates(to: shared, from: own)
            #expect(!AppPreferences.automaticUpdates(in: shared))
            own.set(true, forKey: AppPreferences.automaticUpdatesKey)
            AppPreferences.moveAutomaticUpdates(to: shared, from: own)
            #expect(!AppPreferences.automaticUpdates(in: shared))
        }
    }

    @Test("the defaults guarddog writes the person's preferences to: data, true or false, and taking them away")
    func store() {
        Self.defaults { shared, _ in
            let store = DefaultsPreferences(shared)
            store.set(Data("x".utf8), forKey: "a")
            store.set(true, forKey: "b")
            #expect(store.data(forKey: "a") == Data("x".utf8) && store.bool(forKey: "b") == true && store.bool(forKey: "c") == nil)
            store.set(nil as Data?, forKey: "a")
            store.set(nil as Bool?, forKey: "b")
            #expect(store.data(forKey: "a") == nil && store.bool(forKey: "b") == nil)
        }
    }
}

/// What `settings set --dry-run --json` says a list setting would become.
private struct SettingsWouldChange: Decodable {
    struct Change: Decodable {
        var key: String
        var value: [String]
    }

    var wouldChange: [Change]
}

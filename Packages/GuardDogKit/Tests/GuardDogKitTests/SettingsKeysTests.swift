import Foundation
import Testing
@testable import GuardDogKit

/// `guarddog settings`: every setting under a dotted key, read and changed as the value it holds.
struct SettingsKeysTests {
    static let defaults = FilterSettings()

    /// The message a change is refused with.
    static func refusal(_ body: () throws -> Any) -> String? {
        do {
            _ = try body()
            return nil
        } catch {
            return (error as? CommandLineError)?.message
        }
    }

    static func value(_ key: String, in settings: FilterSettings) -> String? {
        SettingsKeys.entries(settings).first { $0.key == key }?.value.text
    }

    @Test("every setting, as key = value, in the order the settings declare them: catches settings left out of the list")
    func listing() {
        let entries = SettingsKeys.entries(Self.defaults)
        let keys = entries.map(\.key)
        #expect(entries.first?.line == "mode = allowSilently")
        for key in ["filterSwitch", "fallback", "defaultLifetime", "defaultRemote", "autoAnswer", "hasChosenMode", "historyRetention",
                    "activeProfileID", "unknownNetwork", "dns.isOn", "dns.servers", "security.locksRules", "security.allowsCommandLine",
                    "advanced.extraLocalNetworks", "alertPreselectsPort", "alertPreselectsActiveProfile"] {
            #expect(keys.contains(key), "\(key)")
        }
        #expect(Set(keys).count == keys.count)
        #expect(keys.firstIndex(of: "mode")! < keys.firstIndex(of: "dns.isOn")! && keys.firstIndex(of: "dns.isOn")! < keys.firstIndex(of: "security.locksRules")!)
        // Empty optional settings are listed too; lists and structures as JSON.
        #expect(entries.contains { $0.line == "autoAnswer = null" } && entries.contains { $0.line == "activeProfileID = null" })
        #expect(entries.contains { $0.line == "advanced.extraLocalNetworks = []" })
        #expect(entries.contains { $0.line == "filterSwitch = {\"on\":{}}" })
        #expect(entries.contains { $0.line == "dns.isOn = false" } && entries.contains { $0.line == "fallback = allow" })
        #expect(CommandLineTool.settingsText(Array(entries.prefix(2))) == "mode = allowSilently\nfilterSwitch = {\"on\":{}}")
    }

    @Test("a key names one setting or every one under it, apart from capitals: catches keys that must be typed exactly")
    func keys() throws {
        let dns = try SettingsKeys.entries("dns", in: Self.defaults)
        #expect(dns.count > 2 && dns.allSatisfy { $0.key.hasPrefix("dns.") })
        #expect(try SettingsKeys.entries("DNS.ISON", in: Self.defaults).map(\.key) == ["dns.isOn"])
        #expect(try SettingsKeys.entries("mode", in: Self.defaults).map(\.line) == ["mode = allowSilently"])
        #expect(Self.refusal { try SettingsKeys.entries("nope", in: Self.defaults) } == "“nope” isn’t a setting. Run “guarddog settings” to see them.")
        #expect(Self.refusal { try SettingsKeys.entries("dn", in: Self.defaults) } != nil)
        #expect(Self.refusal { try SettingsKeys.setting("autoAnswer.after", to: "30", in: Self.defaults) }
            == "autoAnswer is null now, so “autoAnswer.after” can’t be set on its own. Set autoAnswer whole, as JSON.")
    }

    @Test("true or false, numbers and words, read as the setting is: catches a value of the wrong kind passed on")
    func typedValues() throws {
        #expect(try SettingsKeys.setting("dns.isOn", to: "yes", in: Self.defaults).dns.isOn)
        #expect(try !SettingsKeys.setting("dns.isOn", to: "OFF", in: FilterSettings(dns: DNSSettings(isOn: true))).dns.isOn)
        #expect(Self.refusal { try SettingsKeys.setting("dns.isOn", to: "maybe", in: Self.defaults) } == "dns.isOn is true or false, not “maybe”.")
        #expect(try SettingsKeys.setting("mode", to: "DENYSILENTLY", in: Self.defaults).mode == .denySilently)
        #expect(try SettingsKeys.setting("historyRetention", to: "year", in: Self.defaults).historyRetention == .year)
        #expect(Self.refusal { try SettingsKeys.setting("mode", to: "silent", in: Self.defaults) }
            == "mode is ask, allowSilently or denySilently, not “silent”.")
        #expect(Self.refusal { try SettingsKeys.setting("defaultLifetime", to: "sometimes", in: Self.defaults) }?
            .hasPrefix("defaultLifetime is once, oneMinute, fiveMinutes") == true)
        #expect(Self.refusal { try SettingsKeys.setting("alertPreselectsPort", to: "2", in: Self.defaults) } != nil)
    }

    @Test("structures and lists in JSON, and a setting inside one once it's set: catches JSON of the wrong shape")
    func jsonValues() throws {
        let answering = try SettingsKeys.setting("autoAnswer", to: #"{"after": 30, "action": "deny"}"#, in: Self.defaults)
        #expect(answering.autoAnswer == AutoAnswer(after: 30, action: .deny))
        #expect(try SettingsKeys.setting("autoanswer.after", to: "45", in: answering).autoAnswer?.after == 45)
        #expect(Self.refusal { try SettingsKeys.setting("autoAnswer.after", to: "soon", in: answering) } == "autoAnswer.after is a number, not “soon”.")
        #expect(try SettingsKeys.setting("autoAnswer", to: "null", in: answering).autoAnswer == nil)

        let networks = try SettingsKeys.setting("advanced.extraLocalNetworks", to: #"["10.9.0.0/16"]"#, in: Self.defaults)
        #expect(networks.advanced.extraLocalNetworks == ["10.9.0.0/16"])
        #expect(Self.refusal { try SettingsKeys.setting("advanced.extraLocalNetworks", to: "10.9.0.0/16", in: Self.defaults) }
            == "advanced.extraLocalNetworks is set with JSON, such as []. “10.9.0.0/16” isn’t JSON.")
        #expect(Self.refusal { try SettingsKeys.setting("advanced.extraLocalNetworks", to: #"{"a": 1}"#, in: Self.defaults) }
            == "advanced.extraLocalNetworks is a list: give it in JSON, such as [].")

        #expect(try SettingsKeys.setting("filterSwitch", to: #"{"off":{}}"#, in: Self.defaults).filterSwitch == .off)
        let until = try SettingsKeys.setting("filterSwitch", to: #"{"offUntil":{"_0":"2026-12-09T10:00:00Z"}}"#, in: Self.defaults)
        #expect(until.filterSwitch == .offUntil(try #require(CommandLineTool.parseDate("2026-12-09T10:00:00Z"))))
        #expect(Self.value("filterSwitch", in: until) == #"{"offUntil":{"_0":"2026-12-09T10:00:00Z"}}"#)
        #expect(Self.refusal { try SettingsKeys.setting("filterSwitch", to: #"{"sideways":{}}"#, in: Self.defaults) } != nil)

        // An identifier, typed in lower case.
        let profile = UUID()
        #expect(try SettingsKeys.setting("activeProfileID", to: profile.uuidString.lowercased(), in: Self.defaults).activeProfileID == profile)
    }

    @Test("a change touches nothing else, dates included: catches a round trip that rounds or resets other settings")
    func nothingElse() throws {
        var settings = Self.defaults
        settings.filterSwitch = .offUntil(Date(timeIntervalSinceReferenceDate: 812_345_678.123_456))
        settings.autoAnswer = AutoAnswer(after: 12.5, action: .allow)
        settings.security.locksRules = true
        let changed = try SettingsKeys.setting("dns.blocksListedNames", to: "true", in: settings)
        var expected = settings
        expected.dns.blocksListedNames = true
        #expect(changed == expected)
        #expect(Self.value("filterSwitch", in: settings)?.contains(".123") == true)
    }

    @Test("reset puts a setting, or every one under a key, back as it starts: catches resets that leave some behind")
    func reset() throws {
        var settings = Self.defaults
        settings.mode = .ask
        settings.dns.isOn = true
        settings.dns.blocksListedNames = true
        settings.alertPreselectsPort = true
        let mode = try SettingsKeys.resetting("Mode", in: settings)
        #expect(mode.mode == Self.defaults.mode && mode.dns.isOn)
        let dns = try SettingsKeys.resetting("dns", in: settings)
        #expect(dns.dns == Self.defaults.dns && dns.mode == .ask && dns.alertPreselectsPort)
        let both = try CommandLineTool.settings(settings, resetting: ["dns", "alertPreselectsPort"])
        #expect(both.dns == Self.defaults.dns && !both.alertPreselectsPort && both.mode == .ask)
        #expect(Self.refusal { try CommandLineTool.settings(settings, resetting: ["mode", "nope"]) } != nil)
    }

    @Test("settings set mode marks the mode chosen, as guarddog mode does; nothing else does: catches the setup asking again")
    func choosingTheMode() throws {
        #expect(try CommandLineTool.settings(Self.defaults, setting: "mode", to: "ask").hasChosenMode)
        #expect(try !CommandLineTool.settings(Self.defaults, setting: "dns.isOn", to: "true").hasChosenMode)
        #expect(try !CommandLineTool.settings(Self.defaults, setting: "mode", to: "allowSilently").hasChosenMode)
    }

    @Test("JSON values: read, written with sorted keys, strings plainly: catches values shown with quotes")
    func jsonValue() throws {
        #expect(try JSONValue.parse(#""ask""#) == .string("ask"))
        #expect(try JSONValue.parse("[1, true, null]") == .array([.number(1), .bool(true), .null]))
        #expect(JSONValue.object(["b": .number(2), "a": .string("x/y")]).json == #"{"a":"x/y","b":2}"#)
        #expect(JSONValue.string("ask").text == "ask" && JSONValue.number(30).text == "30" && JSONValue.null.text == "null")
        #expect(JSONValue.object(["a": .number(1), "b": .number(2)]).contains(.object(["a": .number(1)])))
        #expect(!JSONValue.object(["a": .number(1)]).contains(.object(["a": .number(2)])))
        #expect(JSONValue.string("2026-12-09T10:00:00.000Z").contains(.string("2026-12-09T10:00:00Z")))
        #expect(throws: (any Error).self) { try JSONValue.parse("{") }
    }
}

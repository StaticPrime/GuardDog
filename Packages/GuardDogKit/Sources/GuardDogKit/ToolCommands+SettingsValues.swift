import Foundation

// What `guarddog settings` reads and writes: every setting's value from where it's kept (the filter's through the
// filter; GuardDog Helper's and GuardDog's own from the defaults they share with guarddog), each shown as people type
// it, and what people type read into it.

/// Every setting's value: as it is, or as a command will make it.
struct SettingsValues: Sendable {
    var filter: FilterSettings
    var library: RuleLibrary
    var helper = HelperPreferences()
    var app = AppPreferences()
    var automaticUpdates = true
    /// GuardDog's own preferences as they're kept, field by field: a change writes only the fields it changes, so a
    /// choice an earlier GuardDog kept elsewhere, and hasn't read over yet, isn't covered up.
    var storedApp: [String: JSONValue] = [:]
    /// Whether Automatic Updates is kept where guarddog reads it yet.
    var storesAutomaticUpdates = false
    /// Why the person's own preferences (GuardDog Helper's and GuardDog's) can't be read or changed here.
    var personalProblem: CommandLineError?
    var now: Date
    var timeZone: TimeZone

    /// Why the person's own preferences aren't reached under sudo.
    static let sudoSentence = "GuardDog’s own preferences are each person’s: run this without sudo."

    /// How an alert answers by itself once it's turned on, as GuardDog's Settings window turns it on.
    static let autoAnswerStart = AutoAnswer(after: 60, action: .deny)

    /// Every setting as it is. The filter is asked first, so whether Settings ▸ Security has guarddog ask before every
    /// change is known for the person's own preferences too, and a filter that can't be reached stops the command.
    static func read(_ context: CommandContext, filter: FilterConnection) async throws -> SettingsValues {
        let settings = try await filter.settings()
        let library = try await filter.library()
        var values = SettingsValues(filter: settings, library: library, now: context.now, timeZone: context.timeZone)
        if context.environment.userID == 0 {
            // Run with sudo, guarddog would read and write root's preferences, not the person's.
            values.personalProblem = CommandLineError(.notAllowed, sudoSentence)
        } else {
            do {
                values.load(from: try context.preferences())
            } catch let error as CommandLineError {
                values.personalProblem = error
            }
        }
        return values
    }

    /// Reads the person's own preferences.
    mutating func load(from store: any PreferencesStore) {
        if let data = store.data(forKey: HelperPreferences.key), let stored = try? JSONDecoder().decode(HelperPreferences.self, from: data) {
            helper = stored
        }
        if let data = store.data(forKey: AppPreferences.key) {
            if let stored = try? JSONDecoder().decode(AppPreferences.self, from: data) { app = stored }
            storedApp = (try? JSONDecoder().decode([String: JSONValue].self, from: data)) ?? [:]
        }
        let updates = store.bool(forKey: AppPreferences.automaticUpdatesKey)
        automaticUpdates = updates ?? true
        storesAutomaticUpdates = updates != nil
    }

    /// Every setting as it starts, with the same profiles, time and time zone.
    var defaults: SettingsValues {
        SettingsValues(filter: FilterSettings(), library: library, personalProblem: personalProblem, now: now, timeZone: timeZone)
    }

    // MARK: Changing

    /// Changes a setting to what was typed for it, read as the setting takes it: refused, saying what it takes, when it
    /// can't take it.
    mutating func set(_ item: SettingsItem, to text: String) throws {
        try checkChangeable(item)
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = typed.lowercased()
        let none = ["none", "off", "null", "no", "nothing"].contains(word)
        // A setting inside one that's off now turns that one on first, as GuardDog's Settings window does.
        if item.key.hasPrefix("autoAnswer."), filter.autoAnswer == nil { filter.autoAnswer = Self.autoAnswerStart }
        let current = SettingsSnapshot(self).value(item) ?? .null
        let json = typed.hasPrefix("{") || typed.hasPrefix("[")
        switch item.kind {
        case .plain:
            if case .bool = current {
                guard let on = CommandValues.bool(typed) else {
                    throw CommandLineError(.misuse, "\(item.key) is on or off, not “\(text)”.")
                }
                return try put(item, .bool(on), typed: text)
            }
            try putTyped(item, typed)
        case .mode:
            let mode = CommandLineTool.mode(named: typed) ?? FilterMode.allCases.first { $0.rawValue.caseInsensitiveCompare(typed) == .orderedSame }
            guard let mode else { throw CommandLineError(.misuse, "mode is ask, allow or deny, not “\(text)”.") }
            try put(item, .string(mode.rawValue), typed: text)
        case let .readOnly(reason):
            throw Self.readOnly(item, reason)
        case .filterSwitch:
            if json { return try putTyped(item, typed) }
            try put(item, SettingsKeys.displayTree(try filterSwitch(typed, item: item)), typed: text)
        case .autoAnswer:
            if json { return try putTyped(item, typed) }
            if none { return try put(item, .null, typed: text) }
            try put(item, SettingsKeys.displayTree(try autoAnswer(typed, item: item)), typed: text)
        case .seconds:
            let seconds = try CommandInput.duration(typed, named: item.key, plainUnit: 1)
            try put(item, .number(seconds), typed: text)
        case .profile:
            if none { return try put(item, .null, typed: text) }
            try put(item, .string(try profile(typed).id.uuidString), typed: text)
        case .profiles:
            if json { return try putTyped(item, typed) }
            if none { return try put(item, .array([]), typed: text) }
            let profiles = try Self.parts(typed).map { try profile($0).id.uuidString }
            try put(item, .array(Self.unique(profiles).map(JSONValue.string)), typed: text)
        case .unknownNetwork:
            if json { return try putTyped(item, typed) }
            try put(item, SettingsKeys.displayTree(try unknownNetwork(typed)), typed: text)
        case .localNetworks:
            if none { return try put(item, .array([]), typed: text) }
            let entries: [String]
            if json {
                guard case let .array(values)? = try? JSONValue.parse(typed) else {
                    throw CommandLineError(.misuse, "\(item.key) is a list of addresses, ranges or networks, not “\(text)”.")
                }
                entries = values.map(\.text)
            } else {
                entries = typed.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            }
            if let wrong = entries.first(where: { AddressPattern($0) == nil }) {
                throw CommandLineError(.misuse, "“\(wrong)” isn’t an address, a range (192.0.2.10-192.0.2.20) or a network (192.0.2.0/24).")
            }
            try put(item, .array(Self.unique(entries).map(JSONValue.string)), typed: text)
        case .volume:
            try put(item, .number(try volume(typed, item: item)), typed: text)
        case .sound:
            if none { return try put(item, .null, typed: text) }
            guard let sound = item.choices.first(where: { [$0.name, $0.summary].contains { $0.caseInsensitiveCompare(typed) == .orderedSame } }) else {
                throw CommandLineError(.misuse, "\(item.key) is none or one of the sounds “guarddog settings get \(item.key)” lists, not “\(text)”.")
            }
            try put(item, .string(sound.name), typed: text)
        case .location:
            try put(item, try location(typed, item: item), typed: text)
        case .hotKey:
            if none { return try put(item, .null, typed: text) }
            try put(item, SettingsKeys.displayTree(try Self.hotKey(typed, item: item)), typed: text)
        case .widgets:
            if json { return try putTyped(item, typed) }
            try put(item, SettingsKeys.displayTree(try Self.widgets(typed, item: item)), typed: text)
        case .apps, .servers, .exceptions:
            if none { return try put(item, .array([]), typed: text) }
            try putTyped(item, typed)
        }
    }

    /// Puts a setting back as it starts. A setting inside one that's off (how an alert answers by itself, while it
    /// doesn't) has nothing to put back.
    mutating func reset(_ item: SettingsItem) throws {
        try checkChangeable(item)
        guard SettingsSnapshot(self).value(item) != nil else { return }
        let original = Self.resetValue(item, defaults: defaults)
        try put(item, original, typed: original.text)
    }

    /// What a setting is put back to: as it starts, or for a part of one that's off as it starts, as the part is when
    /// that one is turned on.
    static func resetValue(_ item: SettingsItem, defaults: SettingsValues) -> JSONValue {
        switch item.key {
        case "autoAnswer.after": .number(autoAnswerStart.after)
        case "autoAnswer.action": .string(autoAnswerStart.action.rawValue)
        default: SettingsSnapshot(defaults).value(item) ?? .null
        }
    }

    /// Refuses a change guarddog can't make: a setting only GuardDog's Settings window changes, or the person's own
    /// preferences when they can't be reached (under sudo).
    func checkChangeable(_ item: SettingsItem) throws {
        if let reason = item.readOnlyReason { throw Self.readOnly(item, reason) }
        if item.storage.isPersonal, let personalProblem { throw personalProblem }
    }

    static func readOnly(_ item: SettingsItem, _ reason: String) -> CommandLineError {
        CommandLineError(.notAllowed, "\(item.key) can’t be changed with guarddog. \(reason)")
    }

    /// Sets a setting to a value, as `SettingsKeys.displayTree` writes it; it's read back to be sure it took.
    mutating func put(_ item: SettingsItem, _ wanted: JSONValue, typed: String) throws {
        let choices = item.choices.map(\.name)
        switch item.storage {
        case .filter: filter = try SettingsKeys.setting(item.path, to: wanted, of: filter, typed: typed, choices: choices, named: item.key)
        case .helper: helper = try SettingsKeys.setting(item.path, to: wanted, of: helper, typed: typed, choices: choices, named: item.key)
        case .app: app = try SettingsKeys.setting(item.path, to: wanted, of: app, typed: typed, choices: choices, named: item.key)
        case .updates:
            guard case let .bool(on) = wanted else { throw CommandLineError(.misuse, "\(item.key) is on or off, not “\(typed)”.") }
            automaticUpdates = on
        }
    }

    /// Sets a setting to text read as it is now: a number, a word, or JSON.
    private mutating func putTyped(_ item: SettingsItem, _ typed: String) throws {
        let choices = item.choices.isEmpty ? nil : item.choices.map(\.name)
        switch item.storage {
        case .filter: filter = try SettingsKeys.setting(path: item.path, to: typed, of: filter, named: item.key, choices: choices)
        case .helper: helper = try SettingsKeys.setting(path: item.path, to: typed, of: helper, named: item.key, choices: choices)
        case .app: app = try SettingsKeys.setting(path: item.path, to: typed, of: app, named: item.key, choices: choices)
        case .updates:
            guard let on = CommandValues.bool(typed) else { throw CommandLineError(.misuse, "\(item.key) is on or off, not “\(typed)”.") }
            automaticUpdates = on
        }
    }

    // MARK: Reading what's typed

    /// "on", "off", a time to be off for ("15m", "off for 2h"), or a time to be off until ("off until 2026-12-09 18:00").
    private func filterSwitch(_ typed: String, item: SettingsItem) throws -> FilterSwitch {
        var rest = typed.lowercased()
        switch rest {
        case "on": return .on
        case "off": return .off
        default: break
        }
        let refusal = CommandLineError(.misuse, "\(item.key) is on, off, a time to be off for (15m) or a time to be off until "
                                       + "(2026-12-09 18:00), not “\(typed)”.")
        for lead in ["off for ", "off-for ", "for "] where rest.hasPrefix(lead) { rest = String(rest.dropFirst(lead.count)) }
        var until = false
        for lead in ["off until ", "until "] where rest.hasPrefix(lead) {
            rest = String(rest.dropFirst(lead.count))
            until = true
        }
        if !until, let seconds = CommandValues.duration(rest) {
            let longest = TimeInterval(CommandLineTool.longestPause * 60)
            guard seconds > 0, seconds <= longest else { throw CommandLineError(.misuse, "\(item.key) is off for a week at most, not “\(typed)”.") }
            return .offUntil(now.addingTimeInterval(seconds))
        }
        guard let end = CommandLineTool.parseDate(rest, timeZone: timeZone) else { throw refusal }
        guard end > now else { throw CommandLineError(.misuse, "\(item.key) is off until a time to come, not “\(typed)”.") }
        return .offUntil(end)
    }

    /// "on" (as it was, or as GuardDog turns it on), "deny", "allow after 30s", "after 2m".
    private func autoAnswer(_ typed: String, item: SettingsItem) throws -> AutoAnswer {
        var answer = filter.autoAnswer ?? Self.autoAnswerStart
        let words = typed.lowercased().split(separator: " ").map(String.init)
        let refusal = CommandLineError(.misuse, "\(item.key) is off, on, or how and when, such as “deny after 2m”, not “\(typed)”.")
        var index = 0
        if words.first == "on" { index = 1 }
        if index < words.count, let action = [RuleAction.allow, .deny].first(where: { $0.rawValue == words[index] }) {
            answer.action = action
            index += 1
        }
        if index < words.count, words[index] == "after" {
            guard index + 1 < words.count else { throw refusal }
            answer.after = try CommandInput.duration(words[(index + 1)...].joined(separator: " "), named: "The time an alert waits", plainUnit: 1)
            index = words.count
        }
        guard index == words.count, index > 0 else { throw refusal }
        return answer
    }

    /// A profile by its name, its ID or the start of its ID.
    private func profile(_ typed: String) throws -> Profile {
        guard !library.profiles.isEmpty else {
            throw CommandLineError(.failure, "There are no profiles. Make one in GuardDog, or with “guarddog profiles”.")
        }
        return try ToolLookup.find(typed, in: library.profiles, kind: "profile", id: \.id, name: \.name)
    }

    /// "nothing", "ask", "off" (every profile off), or a profile to turn on ("Home", "turn on Home").
    private func unknownNetwork(_ typed: String) throws -> UnknownNetworkAction {
        switch typed.lowercased() {
        case "nothing", "none", "do nothing": return .nothing
        case "ask": return .ask
        case "off", "profiles off", "turn profiles off": return .activate(nil)
        default:
            let name = typed.lowercased().hasPrefix("turn on ") ? String(typed.dropFirst("turn on ".count)) : typed
            return .activate(try profile(name).id)
        }
    }

    /// From 0 to 1, or a percentage: "0.5", "50%", "50".
    private func volume(_ typed: String, item: SettingsItem) throws -> Double {
        let percent = typed.hasSuffix("%")
        let digits = percent ? String(typed.dropLast()).trimmingCharacters(in: .whitespaces) : typed
        guard var volume = Double(digits), volume.isFinite else {
            throw CommandLineError(.misuse, "\(item.key) is from 0 to 1, or a percentage (70%), not “\(typed)”.")
        }
        if percent || volume > 1 { volume /= 100 }
        guard (0...1).contains(volume) else { throw CommandLineError(.misuse, "\(item.key) is from 0 to 1, or a percentage (70%), not “\(typed)”.") }
        return (volume * 1_000).rounded() / 1_000
    }

    /// "automatic", a country by its code or name, a place as [longitude, latitude], or "47.37°N, 8.54°E".
    private func location(_ typed: String, item: SettingsItem) throws -> JSONValue {
        let refusal = CommandLineError(.misuse, "\(item.key) is automatic, a country (CH or Switzerland), or a place such as 47.37°N, 8.54°E "
                                       + "or [8.54, 47.37] (longitude first), not “\(typed)”.")
        if ["automatic", "auto", "none", "null"].contains(typed.lowercased()) { return .null }
        if typed.hasPrefix("[") {
            guard case let .array(numbers)? = try? JSONValue.parse(typed) else { throw refusal }
            let pair = numbers.compactMap { number -> Double? in if case let .number(value) = number { value } else { nil } }
            guard pair.count == numbers.count, let place = AppPreferences.place(pair) else { throw refusal }
            return .array(place.map(JSONValue.number))
        }
        if let place = Self.coordinates(typed) { return .array(place.map(JSONValue.number)) }
        if let country = Self.country(named: typed), let middle = Self.middle(of: country) { return .array(middle.map(JSONValue.number)) }
        throw refusal
    }

    /// "47.37°N, 8.54°E", "47.37N 8.54E", "33.9S 151.2E": [longitude, latitude].
    static func coordinates(_ typed: String) -> [Double]? {
        var numbers: [(value: Double, hemisphere: Character)] = []
        var digits = ""
        for character in typed.uppercased() + " " {
            if character.isNumber || character == "." || (character == "-" && digits.isEmpty) {
                digits.append(character)
            } else if "NSEW".contains(character), let value = Double(digits) {
                numbers.append((value, character))
                digits = ""
            } else if character == "°" || character == " " || character == "," {
                continue
            } else {
                return nil
            }
        }
        guard digits.isEmpty, numbers.count == 2 else { return nil }
        var latitude: Double?
        var longitude: Double?
        for (value, hemisphere) in numbers {
            switch hemisphere {
            case "N": latitude = value
            case "S": latitude = -value
            case "E": longitude = value
            default: longitude = -value
            }
        }
        guard let longitude, let latitude else { return nil }
        return AppPreferences.place([longitude, latitude])
    }

    /// The country a code or a name (in English, or as this Mac names it) is: "CH", "Switzerland", "Schweiz".
    static func country(named typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        if trimmed.count == 2, CountryCenters.center(trimmed) != nil { return trimmed.uppercased() }
        return CountryCenters.all.keys.sorted().first { code in
            [english, Locale.current].contains { Countries.name(code, locale: $0).compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        }
    }

    /// Where a country's lines start, as [longitude, latitude], rounded as Settings ▸ Monitor rounds it, so the
    /// Settings window shows the country chosen.
    static func middle(of country: String) -> [Double]? {
        CountryCenters.center(country).map { [($0.longitude * 100).rounded() / 100, ($0.latitude * 100).rounded() / 100] }
    }

    /// The country whose middle a place is, when it is one.
    static func country(at place: [Double]) -> String? {
        CountryCenters.all.keys.sorted().first { middle(of: $0) == place }
    }

    static let english = Locale(identifier: "en")

    /// A keyboard shortcut: "⌃⌥G", "control-option-g", "cmd+shift+F5", "F5", or as JSON.
    static func hotKey(_ typed: String, item: SettingsItem) throws -> HotKey {
        let refusal = CommandLineError(.misuse, "\(item.key) is a keyboard shortcut such as ⌃⌥G, control-option-g or F5, or none, not “\(typed)”.")
        let key: HotKey
        if typed.hasPrefix("{") {
            guard let data = typed.data(using: .utf8), let decoded = try? JSONDecoder().decode(HotKey.self, from: data) else { throw refusal }
            key = decoded
        } else {
            var modifiers: HotKey.Modifiers = []
            var rest = Substring(typed)
            let symbols: [Character: HotKey.Modifiers] = ["⌃": .control, "⌥": .option, "⇧": .shift, "⌘": .command, "^": .control]
            while let first = rest.first, let modifier = symbols[first] {
                modifiers.insert(modifier)
                rest = rest.dropFirst()
            }
            var words = rest.split(whereSeparator: { $0 == "+" || $0 == "-" || $0 == " " }).map { String($0).lowercased() }
            guard let last = words.popLast() else { throw refusal }
            let names: [String: HotKey.Modifiers] = [
                "control": .control, "ctrl": .control, "ctl": .control, "option": .option, "opt": .option, "alt": .option,
                "shift": .shift, "command": .command, "cmd": .command,
            ]
            for word in words {
                guard let modifier = names[word] else { throw refusal }
                modifiers.insert(modifier)
            }
            guard let code = keyCode(last) else { throw refusal }
            key = HotKey(keyCode: code, modifiers: modifiers, key: last.uppercased())
        }
        if key.isReserved { throw CommandLineError(.misuse, "\(key.title) is one of macOS’s own shortcuts: choose another for \(item.key).") }
        guard key.isValid, !key.key.isEmpty else {
            throw CommandLineError(.misuse, "\(key.title) can’t be \(item.key): a shortcut is a function key, or a key with at least two of "
                                   + "⌘, ⌥, ⌃ and ⇧ (one of them ⌘, ⌥ or ⌃).")
        }
        return key
    }

    /// A key's place on the keyboard: a letter or a digit where a US keyboard has it, a function key, or a key by its
    /// name ("space", "return", "left").
    static func keyCode(_ name: String) -> UInt16? {
        let letters: [Character: UInt16] = [
            "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B,
            "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16,
            "5": 0x17, "=": 0x18, "9": 0x19, "7": 0x1A, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20, "[": 0x21,
            "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29, "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D,
            "m": 0x2E, ".": 0x2F, "`": 0x32,
        ]
        if name.count == 1, let character = name.first, let code = letters[character] { return code }
        let named: [String: UInt16] = [
            "space": 0x31, "return": 0x24, "enter": 0x4C, "tab": 0x30, "escape": 0x35, "esc": 0x35, "delete": 0x33, "backspace": 0x33,
            "forwarddelete": 0x75, "home": 0x73, "end": 0x77, "pageup": 0x74, "pagedown": 0x79, "left": 0x7B, "right": 0x7C,
            "down": 0x7D, "up": 0x7E,
        ]
        if let code = named[name] { return code }
        guard name.hasPrefix("f") else { return nil }
        return (UInt16(0)...UInt16(0x7F)).first { HotKey.name(ofKeyCode: $0)?.lowercased() == name }
    }

    /// The panel's widgets: "denied, blocked, trafficRing wide", "standard", or "none".
    static func widgets(_ typed: String, item: SettingsItem) throws -> PanelWidgetLayout {
        switch typed.lowercased() {
        case "standard", "default": return .standard
        case "none": return PanelWidgetLayout([])
        default: break
        }
        let kinds = PanelWidgetKind.allCases.map(\.rawValue)
        let widgets = try parts(typed).map { part -> PanelWidget in
            var words = part.split(separator: " ").map(String.init)
            var size = PanelWidgetSize.small
            if let last = words.last, let named = PanelWidgetSize.allCases.first(where: { $0.rawValue == last.lowercased() }), words.count > 1 {
                size = named
                words.removeLast()
            }
            let name = words.joined(separator: " ")
            guard let kind = PanelWidgetKind.allCases.first(where: { [$0.rawValue, $0.title].contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) else {
                throw CommandLineError(.misuse, "“\(name)” isn’t a widget. The widgets are \(CommandLineTool.list(kinds)).")
            }
            return PanelWidget(kind, size)
        }
        return PanelWidgetLayout(widgets)
    }

    /// What's between commas, trimmed.
    static func parts(_ typed: String) -> [String] {
        typed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Each once, in the order first given.
    static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.lowercased()).inserted }
    }

    // MARK: Showing

    /// A value as people read it, and can type it back: on and off, words, times, names. `brief` shortens what's long
    /// (lists of servers, of apps) for a list of every setting.
    func text(_ item: SettingsItem, _ value: JSONValue, brief: Bool = false) -> String {
        if value == .null {
            switch item.kind {
            case .autoAnswer: return "off"
            case .location: return "automatic"
            default: return "none"
            }
        }
        switch item.kind {
        case .plain, .mode, .readOnly:
            return Self.plainText(value)
        case .filterSwitch:
            switch Self.decoded(value, as: FilterSwitch.self) {
            case .on?: return "on"
            case .off?: return "off"
            case let .offUntil(end)?: return end > now ? "off until " + CommandLineTool.timestamp(end, seconds: false, timeZone: timeZone) : "on"
            case nil: return value.text
            }
        case .autoAnswer:
            guard let answer = Self.decoded(value, as: AutoAnswer.self) else { return "off" }
            return "\(answer.action.rawValue) after \(CommandLineTool.durationWord(answer.after))"
        case .seconds:
            guard case let .number(seconds) = value else { return value.text }
            return CommandLineTool.durationWord(seconds)
        case .profile:
            guard case let .string(id) = value else { return "none" }
            return profileName(id)
        case .profiles:
            guard case let .array(ids) = value, !ids.isEmpty else { return "none" }
            return ids.map { profileName($0.text) }.joined(separator: ", ")
        case .unknownNetwork:
            switch Self.decoded(value, as: UnknownNetworkAction.self) {
            case .nothing?: return "nothing"
            case .ask?: return "ask"
            case .activate(nil)?: return "off"
            case let .activate(id?)?: return profileName(id.uuidString)
            case nil: return value.text
            }
        case .localNetworks:
            guard case let .array(entries) = value, !entries.isEmpty else { return "none" }
            return entries.map(\.text).joined(separator: ", ")
        case .volume:
            guard case let .number(volume) = value else { return value.text }
            return "\(Int((volume * 100).rounded()))%"
        case .sound:
            guard case let .string(id) = value else { return "none" }
            return item.choices.first { $0.name == id }?.summary ?? id
        case .location:
            guard case let .array(numbers) = value, numbers.count == 2, case let .number(longitude) = numbers[0],
                  case let .number(latitude) = numbers[1] else { return "automatic" }
            if let country = Self.country(at: [longitude, latitude]) { return Countries.name(country, locale: Self.english) }
            return Self.coordinates(longitude: longitude, latitude: latitude)
        case .hotKey:
            return Self.decoded(value, as: HotKey.self)?.title ?? "none"
        case .widgets:
            guard let layout = Self.decoded(value, as: PanelWidgetLayout.self) else { return value.text }
            guard !layout.widgets.isEmpty else { return "none" }
            return layout.widgets.map { $0.size == .wide ? "\($0.kind.rawValue) wide" : $0.kind.rawValue }.joined(separator: ", ")
        case .apps:
            guard case let .array(apps) = value, !apps.isEmpty else { return "none" }
            return brief ? CommandLineTool.count(apps.count, "app") : value.json
        case .servers, .exceptions:
            guard case let .array(entries) = value, !entries.isEmpty else { return "none" }
            guard brief else { return value.json }
            let field = item.kind == .servers ? "name" : "domain"
            return entries.map { entry in
                if case let .object(fields) = entry, let name = fields[field] { name.text } else { entry.json }
            }.joined(separator: ", ")
        }
    }

    /// true and false as on and off; a string as it is; anything else as JSON.
    static func plainText(_ value: JSONValue) -> String {
        switch value {
        case let .bool(on): on ? "on" : "off"
        case .null: "none"
        default: value.text
        }
    }

    /// A profile's name, or the start of its ID when it's gone.
    func profileName(_ id: String) -> String {
        guard let uuid = UUID(uuidString: id) else { return id }
        return library.profile(uuid)?.name ?? ToolLookup.shortID(uuid)
    }

    /// "47.37°N, 8.54°E", as Settings ▸ Monitor writes a place.
    static func coordinates(longitude: Double, latitude: Double) -> String {
        String(format: "%.2f°%@, %.2f°%@", abs(latitude), latitude >= 0 ? "N" : "S", abs(longitude), longitude >= 0 ? "E" : "W")
    }

    /// A value read as the type it holds.
    static func decoded<Value: Decodable>(_ value: JSONValue, as type: Value.Type) -> Value? {
        guard value != .null, let data = try? JSONEncoder.sorted.encode(value) else { return nil }
        return try? SettingsKeys.exactDecoder().decode(type, from: data)
    }
}

/// Every setting's value as JSON, worked out once: what `guarddog settings` shows, compares and writes.
struct SettingsSnapshot {
    let values: SettingsValues
    private let trees: [SettingsStorage: JSONValue]

    init(_ values: SettingsValues) {
        self.values = values
        trees = [
            .filter: SettingsKeys.displayTree(values.filter),
            .helper: SettingsKeys.displayTree(values.helper),
            .app: SettingsKeys.displayTree(values.app),
            .updates: .object([AppPreferences.automaticUpdatesKey: .bool(values.automaticUpdates)]),
        ]
    }

    /// A setting's value; nil for a setting inside one that's off (how an alert answers by itself, while it doesn't).
    func value(_ item: SettingsItem) -> JSONValue? {
        trees[item.storage].flatMap { SettingsKeys.value(at: item.path, in: $0) }
    }

    /// Whether a list of settings shows it: it has a value, and isn't a structure whose parts are listed instead
    /// (an alert answering by itself, while it does: after how long, and how).
    func isListed(_ item: SettingsItem) -> Bool {
        guard let value = value(item) else { return false }
        if case .object = value, SettingsTable.items.contains(where: { $0.storage == item.storage && $0.path.hasPrefix(item.path + ".") }) {
            return false
        }
        return true
    }
}

import Foundation

/// Settings as `guarddog settings` shows and changes them: each one under a dotted key ("dns.isOn",
/// "security.locksRules"), with its value as JSON writes it, a string plainly ("mode = ask"). The keys come from the
/// settings themselves, so one added later is listed, read and changed with no change here. It works for any settings
/// kept as Codable values: the filter's (`FilterSettings`), GuardDog Helper's (`HelperPreferences`) and GuardDog's own
/// (`AppPreferences`).
///
/// A change goes through the settings' own decoding, which quietly takes a setting's default for a value it can't read;
/// so each change is read back, and one that didn't take is refused rather than passed on.
public enum SettingsKeys {
    /// A setting and its value.
    public struct Entry: Equatable, Sendable {
        public var key: String
        public var value: JSONValue

        public init(key: String, value: JSONValue) {
            self.key = key
            self.value = value
        }

        /// "mode = ask".
        public var line: String { "\(key) = \(value.text)" }
    }

    // MARK: The filter's settings

    /// Every setting, in the order the settings declare them.
    public static func entries(_ settings: FilterSettings) -> [Entry] {
        entries(of: settings)
    }

    /// The settings a key names: the one setting, or (for a key that groups some, like "dns") every one under it. Keys
    /// are matched apart from capitals when that leaves one.
    public static func entries(_ key: String, in settings: FilterSettings) throws -> [Entry] {
        try entries(key, of: settings)
    }

    /// The settings with one changed: `text` is read as the setting is now (true or false, a number, a word, or JSON for
    /// a list or a structure).
    public static func setting(_ key: String, to text: String, in settings: FilterSettings) throws -> FilterSettings {
        try setting(key, to: text, of: settings)
    }

    /// The settings with one (or every one under a key) back as it starts.
    public static func resetting(_ key: String, in settings: FilterSettings) throws -> FilterSettings {
        try resetting(key, of: settings, defaults: FilterSettings())
    }

    // MARK: Any settings

    /// Every setting in `value`, in the order it declares them. Structures are walked into, except those at the paths in
    /// `whole`, which are one setting each (a keyboard shortcut, say).
    public static func entries<Value: Encodable>(of value: Value, whole: Set<String> = []) -> [Entry] {
        var entries: [Entry] = []
        flatten(value, json: displayTree(value), prefix: "", whole: whole, into: &entries)
        return entries
    }

    /// The settings in `value` a key names: the one setting, or every one under a key that groups some.
    public static func entries<Value: Encodable>(_ key: String, of value: Value, whole: Set<String> = []) throws -> [Entry] {
        let all = entries(of: value, whole: whole)
        let path = try resolve(key, among: all)
        return all.filter { $0.key == path || $0.key.hasPrefix(path + ".") }
    }

    /// `value` with one setting changed: `text` is read as the setting is now.
    public static func setting<Value: Codable>(_ key: String, to text: String, of value: Value, whole: Set<String> = []) throws -> Value {
        let path = try resolve(key, among: entries(of: value, whole: whole))
        return try setting(path: path, to: text, of: value, named: path)
    }

    /// `value` with the setting at `path` changed: `text` is read as the setting is now. `name` is what a refusal calls
    /// it ("menuBar.iconStyle" for GuardDog Helper's "iconStyle"); `choices` are the words it takes, when they're fewer
    /// than its enumeration has.
    static func setting<Value: Codable>(path: String, to text: String, of value: Value, named name: String,
                                        choices given: [String]? = nil) throws -> Value {
        let current = Self.value(at: path, in: displayTree(value)) ?? .null
        // "null" empties an optional setting (the read-back refuses it for any other).
        if text.trimmingCharacters(in: .whitespaces) == "null", current != .null,
           let emptied = try? setting(path, to: .null, of: value, typed: text, choices: [], named: name) {
            return emptied
        }
        var wanted = try read(text, like: current, key: name)
        let choices = given ?? choices(for: path, in: value)
        // A word an enumeration takes, apart from capitals.
        if case let .string(word) = wanted, !choices.isEmpty {
            guard let choice = choices.first(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) else {
                throw refusal(name, typed: text, choices: choices)
            }
            wanted = .string(choice)
        }
        return try setting(path, to: wanted, of: value, typed: text, choices: choices, named: name)
    }

    /// `value` with one setting (or every one under a key) back as it is in `defaults`.
    public static func resetting<Value: Codable>(_ key: String, of value: Value, defaults: Value, whole: Set<String> = []) throws -> Value {
        let path = try resolve(key, among: entries(of: value, whole: whole))
        let original = Self.value(at: path, in: displayTree(defaults)) ?? .null
        return try setting(path, to: original, of: value, typed: original.text, choices: [])
    }

    /// The key a person typed, as the settings spell it: exactly, else apart from capitals when that leaves one. A key
    /// may name a setting or a group of them.
    static func resolve(_ key: String, among entries: [Entry]) throws -> String {
        let key = key.trimmingCharacters(in: .whitespaces)
        var paths: Set<String> = []
        for entry in entries {
            let parts = entry.key.split(separator: ".")
            for count in 1...parts.count { paths.insert(parts.prefix(count).joined(separator: ".")) }
        }
        if paths.contains(key) { return key }
        let close = paths.filter { $0.caseInsensitiveCompare(key) == .orderedSame }
        if close.count == 1, let path = close.first { return path }
        // A setting under one that's empty now (autoAnswer.after while autoAnswer is null).
        if let parent = entries.first(where: { key.lowercased().hasPrefix($0.key.lowercased() + ".") && $0.value == .null }) {
            throw CommandLineError(.misuse, "\(parent.key) is null now, so “\(key)” can’t be set on its own. Set \(parent.key) whole, as JSON.")
        }
        throw CommandLineError(.misuse, "“\(key)” isn’t a setting. Run “guarddog settings” to see them.")
    }

    // MARK: Reading what was typed

    /// A value typed for a setting, read as the setting is now.
    static func read(_ text: String, like current: JSONValue, key: String) throws -> JSONValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch current {
        case .bool:
            switch trimmed.lowercased() {
            case "true", "yes", "on", "1": return .bool(true)
            case "false", "no", "off", "0": return .bool(false)
            default: throw CommandLineError(.misuse, "\(key) is true or false, not “\(text)”.")
            }
        case .number:
            guard let number = Double(trimmed), number.isFinite else { throw CommandLineError(.misuse, "\(key) is a number, not “\(text)”.") }
            return .number(number)
        case .string:
            // Plain words need no quotes; a JSON string in quotes is read as one.
            if trimmed.hasPrefix("\""), case let .string(string)? = try? JSONValue.parse(trimmed) { return .string(string) }
            return .string(text)
        case .null:
            // An optional setting that's empty now: JSON when it reads as JSON, else a string (a profile's identifier).
            return (try? JSONValue.parse(trimmed)) ?? .string(trimmed)
        case .array, .object:
            guard let value = try? JSONValue.parse(trimmed) else {
                throw CommandLineError(.misuse, "\(key) is set with JSON, such as \(current.text). “\(text)” isn’t JSON.")
            }
            switch (current, value) {
            case (.array, .array), (.object, .object): return value
            case (.array, _): throw CommandLineError(.misuse, "\(key) is a list: give it in JSON, such as \(current.text).")
            default: throw CommandLineError(.misuse, "\(key) is a structure: give it in JSON, such as \(current.text).")
            }
        }
    }

    /// The words an enumeration setting takes ("ask", "allowSilently", "denySilently"), when the key names one.
    static func choices(for path: String, in settings: Any) -> [String] {
        var value: Any = settings
        for part in path.split(separator: ".") {
            guard let child = Mirror(reflecting: unwrapped(value)).children.first(where: { $0.label == String(part) }) else { return [] }
            value = child.value
        }
        guard let type = type(of: unwrapped(value)) as? any (CaseIterable & RawRepresentable).Type else { return [] }
        return rawValues(type)
    }

    private static func rawValues<Choice: CaseIterable & RawRepresentable>(_ type: Choice.Type) -> [String] {
        Choice.allCases.compactMap { $0.rawValue as? String }
    }

    // MARK: Changing

    /// `value` with the setting at `path` set to `wanted` (as `displayTree` shows it), read back to be sure it took:
    /// refused, saying what it takes, when it didn't. `name` is what the refusal calls it: its path, unless given.
    static func setting<Value: Codable>(_ path: String, to wanted: JSONValue, of value: Value, typed: String, choices: [String],
                                        named name: String? = nil) throws -> Value {
        var tree = exactTree(value)
        try put(wanted, at: path.split(separator: ".").map(String.init), in: &tree)
        let changed: Value
        do {
            changed = try exactDecoder().decode(Value.self, from: JSONEncoder.sorted.encode(tree))
        } catch {
            throw refusal(name ?? path, typed: typed, choices: choices)
        }
        // The settings' decoding takes the default for what it can't read: what was asked for must be there.
        guard let got = Self.value(at: path, in: displayTree(changed)), got.contains(wanted) else {
            throw refusal(name ?? path, typed: typed, choices: choices)
        }
        return changed
    }

    static func refusal(_ path: String, typed: String, choices: [String]) -> CommandLineError {
        guard !choices.isEmpty else { return CommandLineError(.misuse, "\(path) can’t be set to “\(typed)”.") }
        let list = choices.count > 1 ? choices.dropLast().joined(separator: ", ") + " or " + choices[choices.count - 1] : choices.joined()
        return CommandLineError(.misuse, "\(path) is \(list), not “\(typed)”.")
    }

    static func put(_ value: JSONValue, at path: [String], in tree: inout JSONValue) throws {
        guard let first = path.first else {
            tree = value
            return
        }
        guard case var .object(object) = tree else { throw CommandLineError(.misuse, "“\(path.joined(separator: "."))” isn’t a setting.") }
        var child = object[first] ?? .null
        if path.count > 1, child == .null { throw CommandLineError(.misuse, "\(first) is null now: set it whole, as JSON.") }
        try put(value, at: Array(path.dropFirst()), in: &child)
        object[first] = child
        tree = .object(object)
    }

    // MARK: Walking the settings

    /// The settings as JSON: dates as ISO 8601 text, for people.
    static func displayTree<Value: Encodable>(_ settings: Value) -> JSONValue {
        let encoder = JSONEncoder.sorted
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(dateText(date))
        }
        return (try? JSONDecoder().decode(JSONValue.self, from: encoder.encode(settings))) ?? .object([:])
    }

    /// The settings as JSON that reads back exactly (dates as numbers), so a change touches nothing else.
    static func exactTree<Value: Encodable>(_ settings: Value) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder.sorted.encode(settings))) ?? .object([:])
    }

    /// Reads the exact tree back, and dates typed as ISO 8601 too.
    static func exactDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: seconds) }
            let text = try container.decode(String.self)
            guard let date = CommandLineTool.parseDate(text, timeZone: TimeZone(identifier: "UTC") ?? .current) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "“\(text)” isn’t a date.")
            }
            return date
        }
        return decoder
    }

    /// "2026-12-09T10:05:00Z", with the fraction of a second when there is one.
    static func dateText(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = date.timeIntervalSinceReferenceDate.rounded() == date.timeIntervalSinceReferenceDate
            ? [.withInternetDateTime] : [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// The value at a dotted path in a tree; nil when the path goes through something that isn't a structure.
    static func value(at path: String, in tree: JSONValue) -> JSONValue? {
        var node = tree
        for part in path.split(separator: ".") {
            guard case let .object(object) = node else { return nil }
            node = object[String(part)] ?? .null
        }
        return node
    }

    /// Structures are walked into (except at the paths in `whole`); anything else (an enumeration, a list, a date, an
    /// identifier) is one setting. An optional setting that's empty is listed too, as null: JSON leaves it out.
    private static func flatten(_ value: Any, json: JSONValue, prefix: String, whole: Set<String>, into entries: inout [Entry]) {
        let value = unwrapped(value)
        let mirror = Mirror(reflecting: value)
        guard case let .object(object) = json, mirror.displayStyle == .struct, !whole.contains(prefix) else {
            if !prefix.isEmpty { entries.append(Entry(key: prefix, value: json)) }
            return
        }
        var children: [String: Any] = [:]
        var order: [String] = []
        for child in mirror.children {
            guard let label = child.label else { continue }
            children[label] = child.value
            if object[label] != nil || isNil(child.value) { order.append(label) }
        }
        order += object.keys.filter { children[$0] == nil }.sorted()
        for key in order {
            let path = prefix.isEmpty ? key : prefix + "." + key
            let json = object[key] ?? .null
            if let child = children[key] {
                flatten(child, json: json, prefix: path, whole: whole, into: &entries)
            } else {
                entries.append(Entry(key: path, value: json))
            }
        }
    }

    private static func isNil(_ value: Any) -> Bool {
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .optional && mirror.children.isEmpty
    }

    private static func unwrapped(_ value: Any) -> Any {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional, let child = mirror.children.first else { return value }
        return unwrapped(child.value)
    }
}

/// A JSON value: what a setting holds, as `guarddog settings` shows it.
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(bool): try container.encode(bool)
        case let .number(number): try container.encode(number)
        case let .string(string): try container.encode(string)
        case let .array(array): try container.encode(array)
        case let .object(object): try container.encode(object)
        }
    }

    /// Reads JSON text: any value, not only a list or a structure.
    public static func parse(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    /// As JSON, with the keys sorted.
    public var json: String {
        (try? JSONEncoder.sorted.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// As `guarddog settings` writes it: a string plainly, anything else as JSON.
    public var text: String {
        if case let .string(string) = self { return string }
        return json
    }

    /// Whether this holds everything `other` does: the same value, or for a structure, at least its keys with the same
    /// values (a structure read back can have more, taking defaults).
    func contains(_ other: JSONValue) -> Bool {
        switch (self, other) {
        case let (.object(mine), .object(theirs)):
            return theirs.allSatisfy { key, value in (mine[key] ?? .null).contains(value) }
        case let (.array(mine), .array(theirs)):
            return mine.count == theirs.count && zip(mine, theirs).allSatisfy { $0.contains($1) }
        case let (.string(mine), .string(theirs)):
            // An identifier typed in lower case; a date typed without its fraction, or in another way ISO 8601 allows.
            if mine.caseInsensitiveCompare(theirs) == .orderedSame { return true }
            guard let a = CommandLineTool.parseDate(mine, timeZone: TimeZone(identifier: "UTC") ?? .current),
                  let b = CommandLineTool.parseDate(theirs, timeZone: TimeZone(identifier: "UTC") ?? .current) else { return false }
            return abs(a.timeIntervalSince(b)) < 0.001
        default:
            return self == other
        }
    }
}

extension JSONEncoder {
    /// Keys sorted and slashes left as they are, so the same value always reads the same.
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

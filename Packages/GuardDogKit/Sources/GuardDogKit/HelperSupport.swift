import Foundation

// What GuardDog Helper's menu bar icon and panel work out, apart from drawing it: the links that open GuardDog's app at a
// time, an app, a host or a blocklist entry; the keyboard shortcuts that work in every app; the focus frame on the
// panel's chart; the icon's chart and meter; and the rough place Location Services gives for the map.

// MARK: Links into GuardDog's app

/// A `guarddog://` link: where GuardDog Helper opens GuardDog's app, and what to show there. `guarddog://monitor` opens
/// the Monitor; with `from` and `to` (seconds since 1970) it shows that time, on the chart's page ending at `end`; with
/// `app` and `host` it chooses that app's host. `guarddog://rules?app=…` shows an app's rules, and
/// `guarddog://blocklists?entry=…` the list that has an entry.
public struct AppLink: Hashable, Sendable {
    public static let scheme = "guarddog"

    /// Where in the app: `monitor`, `rules`, `review`, `settings`, `blocklists`… (the helper's `AppDestination`).
    public var destination: String
    /// The time the Monitor's list shows (the range chosen on its chart).
    public var range: DateInterval?
    /// Where the chart's page ends; nil for now.
    public var pageEnd: Date?
    /// An app (`ProcessIdentity.key`).
    public var app: String?
    /// One of the app's hosts (`HostKey.id`).
    public var host: String?
    /// A blocklist entry ("ads.example.net").
    public var entry: String?

    public init(destination: String, range: DateInterval? = nil, pageEnd: Date? = nil, app: String? = nil, host: String? = nil,
                entry: String? = nil) {
        self.destination = destination.lowercased()
        self.range = range
        self.pageEnd = pageEnd
        self.app = app
        self.host = host
        self.entry = entry
    }

    /// The longest time a link may ask for: the history goes back a year.
    static let longestRange: TimeInterval = 366 * 86_400
    /// The longest app, host or entry a link may name.
    static let longestValue = 2_048

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = destination
        var items: [URLQueryItem] = []
        if let range {
            items.append(URLQueryItem(name: "from", value: Self.seconds(range.start)))
            items.append(URLQueryItem(name: "to", value: Self.seconds(range.end)))
        }
        if let pageEnd { items.append(URLQueryItem(name: "end", value: Self.seconds(pageEnd))) }
        if let app { items.append(URLQueryItem(name: "app", value: app)) }
        if let host { items.append(URLQueryItem(name: "host", value: host)) }
        if let entry { items.append(URLQueryItem(name: "entry", value: entry)) }
        components.queryItems = items.isEmpty ? nil : items
        // A query item's value may hold "+", which some readers take for a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url ?? URL(string: "\(Self.scheme)://\(destination)")!
    }

    /// Reads a link; nil for one that isn't GuardDog's. What it asks for that doesn't make sense (a time that ends before
    /// it starts, or longer than the history) is left out rather than guessed.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            // Any page can hand macOS a link: one too long to be GuardDog's own is left out.
            items.first { $0.name == name }?.value.flatMap { $0.isEmpty || $0.count > Self.longestValue ? nil : $0 }
        }
        func date(_ name: String) -> Date? {
            value(name).flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        }
        self.init(destination: host)
        if let from = date("from"), let to = date("to"), to > from, to.timeIntervalSince(from) <= Self.longestRange {
            range = DateInterval(start: from, end: to)
        }
        pageEnd = date("end")
        app = value("app")
        self.host = value("host")
        entry = value("entry")
    }

    /// Whole seconds: the Monitor's finest step.
    private static func seconds(_ date: Date) -> String {
        String(Int64(date.timeIntervalSince1970.rounded()))
    }
}

// MARK: Keyboard shortcuts

/// A keyboard shortcut that works in every app (GuardDog Helper registers it with macOS): a key and the modifier keys
/// held with it.
public struct HotKey: Codable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    /// The key's virtual key code: its place on the keyboard, whatever the layout.
    public var keyCode: UInt16
    public var modifiers: Modifiers
    /// The key as it was labelled when the shortcut was recorded: "G", "5", "Space", "F5".
    public var key: String

    public init(keyCode: UInt16, modifiers: Modifiers, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = Self.name(ofKeyCode: keyCode) ?? key.uppercased()
    }

    /// The shortcut as macOS's menus write it: "⌃⌥⇧⌘G".
    public var title: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + key
    }

    /// The shortcut for VoiceOver: "Control-Option-G".
    public var spokenTitle: String {
        var words: [String] = []
        if modifiers.contains(.control) { words.append("Control") }
        if modifiers.contains(.option) { words.append("Option") }
        if modifiers.contains(.shift) { words.append("Shift") }
        if modifiers.contains(.command) { words.append("Command") }
        return (words + [Self.spokenNames[keyCode] ?? key]).joined(separator: "-")
    }

    /// Whether the shortcut can work in every app without getting in the way: a function key, or a key with two modifier
    /// keys or more, one of them ⌘, ⌥ or ⌃. One modifier isn't enough: ⌘C, ⌥E or ⌃A would be taken from every other app,
    /// and from typing. Nor are the shortcuts macOS keeps for itself (`isReserved`).
    public var isValid: Bool {
        guard !isReserved else { return false }
        if isFunctionKey { return true }
        guard !key.isEmpty, !modifiers.intersection([.command, .option, .control]).isEmpty else { return false }
        return modifiers.rawValue.nonzeroBitCount >= 2
    }

    /// Whether macOS uses the shortcut everywhere: screenshots, Force Quit, locking the screen, logging out, full screen,
    /// the Dock, emoji, the Finder's search and Help.
    public var isReserved: Bool {
        Self.reserved.contains { $0.keyCode == keyCode && $0.modifiers == modifiers }
    }

    private static let reserved: [(keyCode: UInt16, modifiers: Modifiers)] = [
        (0x14, [.shift, .command]), (0x15, [.shift, .command]), (0x17, [.shift, .command]), (0x16, [.shift, .command]),
        (0x35, [.option, .command]), (0x0C, [.control, .command]), (0x0C, [.shift, .command]), (0x0C, [.option, .shift, .command]),
        (0x03, [.control, .command]), (0x02, [.option, .command]), (0x31, [.control, .command]), (0x31, [.option, .command]),
        (0x2C, [.shift, .command]),
    ]

    /// Whether the key is a function key (F1 to F20), which can be a shortcut by itself.
    public var isFunctionKey: Bool { Self.functionKeys[keyCode] != nil }

    /// The modifiers as macOS's RegisterEventHotKey takes them (Carbon's cmdKey, shiftKey, optionKey and controlKey).
    public var carbonModifiers: UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= 1 << 8 }
        if modifiers.contains(.shift) { flags |= 1 << 9 }
        if modifiers.contains(.option) { flags |= 1 << 11 }
        if modifiers.contains(.control) { flags |= 1 << 12 }
        return flags
    }

    /// Key codes that end or clear a recording rather than become a shortcut: Esc, Delete and Forward Delete.
    public static let escapeKeyCode: UInt16 = 0x35
    public static let deleteKeyCodes: Set<UInt16> = [0x33, 0x75]

    /// The name of a key that types no character of its own ("Space", "↩", "F5", "←"), else nil.
    public static func name(ofKeyCode code: UInt16) -> String? {
        functionKeys[code] ?? specialKeys[code]
    }

    private static let functionKeys: [UInt16: String] = [
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10",
        0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16", 0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
    ]

    private static let specialKeys: [UInt16: String] = [
        0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x35: "⎋", 0x75: "⌦", 0x73: "↖", 0x77: "↘", 0x74: "⇞", 0x79: "⇟",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x4C: "⌤",
    ]

    private static let spokenNames: [UInt16: String] = [
        0x24: "Return", 0x30: "Tab", 0x31: "Space", 0x33: "Delete", 0x35: "Escape", 0x75: "Forward Delete", 0x73: "Home", 0x77: "End",
        0x74: "Page Up", 0x79: "Page Down", 0x7B: "Left Arrow", 0x7C: "Right Arrow", 0x7D: "Down Arrow", 0x7E: "Up Arrow", 0x4C: "Enter",
    ]
}

// MARK: The panel's chart

/// The frame the panel's chart draws around the pointer, which clicking opens in the Monitor: 10 seconds, 30 with ⌘
/// held, 50 with ⌥, and the whole chart with both.
public enum FocusFrame {
    public static func duration(command: Bool, option: Bool, whole: TimeInterval) -> TimeInterval {
        switch (command, option) {
        case (true, true): whole
        case (false, true): 50
        case (true, false): 30
        case (false, false): 10
        }
    }

    /// The frame around `date`: `duration` long, on whole bars (`step`), kept inside the chart.
    public static func interval(around date: Date, duration: TimeInterval, step: TimeInterval, within chart: DateInterval) -> DateInterval {
        let length = min(max(duration, step), chart.duration)
        guard step > 0, length > 0 else { return chart }
        let first = chart.start.timeIntervalSince1970
        var start = ((date.timeIntervalSince1970 - length / 2 - first) / step).rounded() * step + first
        start = min(max(start, first), chart.end.timeIntervalSince1970 - length)
        return DateInterval(start: Date(timeIntervalSince1970: start), duration: length)
    }
}

// MARK: The menu bar icon

/// The last five minutes for the menu bar icon's chart: how fast data went out and came in, five seconds a bar, from the
/// rate GuardDog Helper works out each second (and, as it starts, from the filter's history).
public struct RateHistory: Hashable, Sendable {
    public struct Rate: Hashable, Sendable {
        public var sent: Double
        public var received: Double

        public init(sent: Double, received: Double) {
            self.sent = sent
            self.received = received
        }
    }

    public static let step: TimeInterval = 5
    public static let count = 60

    /// The bar filling now: the rates read in its five seconds.
    private struct Bar: Hashable, Sendable {
        var start: TimeInterval
        var sent = 0.0
        var received = 0.0
        var samples = 0

        var rate: Rate {
            let count = Double(max(1, samples))
            return Rate(sent: sent / count, received: received / count)
        }
    }

    /// The finished bars, oldest first, then the one filling now: at most `count`.
    public var rates: [Rate] {
        Array((finished + [current?.rate ?? Rate(sent: 0, received: 0)]).suffix(Self.count))
    }

    private var finished: [Rate] = []
    private var current: Bar?

    public init() {}

    /// One reading of the rate (bytes a second), at `date`.
    public mutating func add(sent: Double, received: Double, at date: Date) {
        let start = (date.timeIntervalSince1970 / Self.step).rounded(.down) * Self.step
        if let bar = current, bar.start != start {
            finish(bar, before: start)
        }
        var bar = current?.start == start ? current ?? Bar(start: start) : Bar(start: start)
        bar.sent += max(0, sent)
        bar.received += max(0, received)
        bar.samples += 1
        current = bar
    }

    /// Bars from the filter's history (bytes in each step), for the minutes before GuardDog Helper started.
    public mutating func seed(_ buckets: [ChartBucket], step: TimeInterval, now: Date) {
        guard step > 0 else { return }
        let start = (now.timeIntervalSince1970 / Self.step).rounded(.down) * Self.step
        let past = buckets.filter { $0.start.timeIntervalSince1970 < start }.sorted { $0.start < $1.start }
        finished = past.map { Rate(sent: Double($0.counts.sent) / step, received: Double($0.counts.received) / step) }.suffix(Self.count)
        current = nil
    }

    /// The busiest moment shown, sent or received: what the chart's height stands for (at least 1 KB/s, so a trickle
    /// stays low).
    public var peak: Double {
        max(1_024, rates.map { max($0.sent, $0.received) }.max() ?? 0)
    }

    private mutating func finish(_ bar: Bar, before next: TimeInterval) {
        finished.append(bar.rate)
        // Steps nothing was read in (the Mac slept): no traffic.
        let missed = min(Self.count, max(0, Int(((next - bar.start) / Self.step).rounded()) - 1))
        finished += Array(repeating: Rate(sent: 0, received: 0), count: missed)
        if finished.count > Self.count { finished.removeFirst(finished.count - Self.count) }
    }
}

/// How full the icon's meter bars are: empty below 100 bytes a second, full at 100 MB a second, a sixth more for each
/// tenfold between, so a trickle and a download both show.
public enum RateMeter {
    public static func fraction(_ bytesPerSecond: Double) -> Double {
        guard bytesPerSecond.isFinite, bytesPerSecond > 100 else { return 0 }
        return min(1, log10(bytesPerSecond / 100) / 6)
    }
}

// MARK: My location

/// A place rounded to a tenth of a degree (about 11 km): enough to start the map's lines in the right town, too little to
/// say where in it. What GuardDog Helper hands GuardDog's app from Location Services, as `[longitude, latitude]`.
public struct CoarseLocation: Codable, Hashable, Sendable {
    public let longitude: Double
    public let latitude: Double

    /// Nil for a place that isn't one (not a number, or off the globe).
    public init?(longitude: Double, latitude: Double) {
        guard longitude.isFinite, latitude.isFinite, abs(longitude) <= 180, abs(latitude) <= 90 else { return nil }
        self.longitude = Self.rounded(longitude)
        self.latitude = Self.rounded(latitude)
    }

    /// `[longitude, latitude]`, as GuardDog keeps a place chosen on the map.
    public init?(_ pair: [Double]) {
        guard pair.count == 2 else { return nil }
        self.init(longitude: pair[0], latitude: pair[1])
    }

    public var pair: [Double] { [longitude, latitude] }

    private static func rounded(_ degrees: Double) -> Double {
        let value = (degrees * 10).rounded() / 10
        return value == 0 ? 0 : value
    }
}

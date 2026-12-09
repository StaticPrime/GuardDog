import Foundation

// What guarddog writes: text for people, or JSON for scripts (--json), on the output; messages beside it on standard
// error, so the output stays clean to pipe. Text is in color only on a terminal, and never with NO_COLOR set.

/// Where guarddog reads and writes: the terminal or the pipes it was given (or, in tests, memory).
public protocol ToolConsole: AnyObject, Sendable {
    /// Writes text on the output, or on standard error.
    func write(_ text: String, toError: Bool)
    /// Writes bytes on the output as they are (a capture's pcap).
    func write(_ data: Data)
    /// Whether the output is a terminal (rather than a pipe or a file): colors, and widths to fit.
    var outputIsTerminal: Bool { get }
    /// Whether the input is a terminal, so a question can be answered.
    var inputIsTerminal: Bool { get }
    /// Whether standard error is a terminal, so a line of progress can be rewritten in place.
    var errorIsTerminal: Bool { get }
    /// How wide the terminal is, in characters; 80 when the output isn't one.
    var columns: Int { get }
    /// A line typed at the terminal, without its line break; nil at the end of the input.
    func readLine() -> String?
    /// Everything on standard input, for a file given as "-".
    func readInput() -> Data
}

/// Text in color and weight on a terminal; plain otherwise.
public struct TextStyle: Sendable {
    public var isOn: Bool

    public init(isOn: Bool) { self.isOn = isOn }

    /// On for a terminal, unless NO_COLOR is set or the terminal can't show color.
    public init(console: any ToolConsole, variables: [String: String]) {
        isOn = console.outputIsTerminal && variables["NO_COLOR"] == nil && variables["TERM"] != "dumb"
    }

    public func bold(_ text: String) -> String { wrap(text, "1") }
    public func dim(_ text: String) -> String { wrap(text, "2") }
    /// Denied.
    public func red(_ text: String) -> String { wrap(text, "31") }
    /// Allowed.
    public func green(_ text: String) -> String { wrap(text, "32") }
    /// Waiting, or GuardDog's own orange.
    public func orange(_ text: String) -> String { wrap(text, "33") }
    /// To review.
    public func blue(_ text: String) -> String { wrap(text, "34") }

    /// A verdict's text in its color: allowed in green, denied in red, waiting in orange.
    public func verdict(_ action: FlowVerdict.Action, _ text: String) -> String {
        switch action {
        case .allowed: green(text)
        case .denied: red(text)
        case .waiting: orange(text)
        }
    }

    private func wrap(_ text: String, _ code: String) -> String {
        isOn && !text.isEmpty ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }
}

/// Rows of text in columns, each as wide as its widest cell.
public struct TextTable: Sendable {
    public enum Alignment: Sendable { case left, right }

    public struct Column: Sendable {
        public var header: String
        public var alignment: Alignment
        /// The most characters a cell shows; longer ones are cut short with "…".
        public var limit: Int?

        public init(_ header: String, _ alignment: Alignment = .left, limit: Int? = nil) {
            self.header = header
            self.alignment = alignment
            self.limit = limit
        }
    }

    public var columns: [Column]
    public var rows: [[String]]

    public init(_ columns: [Column], rows: [[String]] = []) {
        self.columns = columns
        self.rows = rows
    }

    /// The table, headers first (in bold when `style` is on). `color` colors a cell after it's been padded, so the
    /// columns stay lined up: it's given the row's index, the column's and the padded text.
    public func render(style: TextStyle = TextStyle(isOn: false), color: ((Int, Int, String) -> String)? = nil) -> String {
        let cells = rows.map { row in columns.indices.map { index in clipped(index < row.count ? row[index] : "", to: columns[index].limit) } }
        let widths = columns.indices.map { index in max(columns[index].header.count, cells.map { $0[index].count }.max() ?? 0) }
        func line(_ values: [String], row: Int?) -> String {
            var parts: [String] = []
            for (index, value) in values.enumerated() {
                let last = index == values.count - 1
                let padding = String(repeating: " ", count: widths[index] - value.count)
                var cell = columns[index].alignment == .right ? padding + value : (last ? value : value + padding)
                if let row, let color { cell = color(row, index, cell) }
                parts.append(cell)
            }
            return parts.joined(separator: "  ")
        }
        let header = line(columns.map(\.header), row: nil)
        return ([style.bold(header)] + cells.enumerated().map { line($1, row: $0) }).joined(separator: "\n")
    }

    private func clipped(_ text: String, to limit: Int?) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard let limit, flat.count > limit, limit > 1 else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }
}

/// JSON as guarddog writes it: keys sorted, dates in ISO 8601, slashes as they are.
public enum ToolJSON {
    public static func encoder(pretty: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(SettingsKeys.dateText(date))
        }
        return encoder
    }

    public static func decoder() -> JSONDecoder {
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

    /// The value as JSON text.
    public static func text<Value: Encodable>(_ value: Value, pretty: Bool = true) -> String {
        guard let data = try? encoder(pretty: pretty).encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// How a command writes: as text, or as JSON when --json was given. A command gives both and the mode picks.
public struct CommandOutput: Sendable {
    public let console: any ToolConsole
    /// --json was given.
    public let isJSON: Bool
    public let style: TextStyle

    public init(console: any ToolConsole, isJSON: Bool, style: TextStyle) {
        self.console = console
        self.isJSON = isJSON
        self.style = style
    }

    /// Text on a line of its own, when writing text; nothing with --json.
    public func text(_ text: String) {
        guard !isJSON else { return }
        console.write(text.hasSuffix("\n") ? text : text + "\n", toError: false)
    }

    /// The value as JSON, when --json was given; nothing otherwise.
    public func json<Value: Encodable>(_ value: Value) {
        guard isJSON else { return }
        console.write(ToolJSON.text(value) + "\n", toError: false)
    }

    /// The value as JSON with --json, else the text.
    public func show<Value: Encodable>(_ value: Value, _ text: @autoclosure () -> String) {
        if isJSON { json(value) } else { self.text(text()) }
    }

    /// One more of what a following command writes: the value as a JSON object on a line of its own with --json, else
    /// the line of text.
    public func line<Value: Encodable>(_ value: Value, _ text: @autoclosure () -> String) {
        if isJSON {
            console.write(ToolJSON.text(value, pretty: false) + "\n", toError: false)
        } else {
            self.text(text())
        }
    }

    /// A message beside the output, on standard error, so the output (text or JSON) stays as it is.
    public func note(_ text: String) {
        console.write(text.hasSuffix("\n") ? text : text + "\n", toError: true)
    }

    /// Bytes on the output, as they are.
    public func data(_ data: Data) {
        console.write(data)
    }

    /// What a dry run would change: "Would delete 3 rules." and that nothing changed; with --json, `{"dryRun": true,
    /// "wouldChange": …}`. `sentence` starts with a verb: "delete 3 rules".
    public func wouldChange<Value: Encodable>(_ sentence: String, _ value: Value) {
        if isJSON {
            json(DryRun(dryRun: true, wouldChange: value))
        } else {
            text("Would \(sentence.hasSuffix(".") || sentence.hasSuffix(":") ? String(sentence.dropLast()) : sentence). "
                 + "Nothing changed: this was a dry run.")
        }
    }

    private struct DryRun<Value: Encodable>: Encodable {
        var dryRun: Bool
        var wouldChange: Value
    }
}

/// What --json writes for a command that only says something happened: `{"ok": true, "message": "…"}`.
public struct ToolMessage: Codable, Sendable, Equatable {
    public var ok: Bool
    public var message: String

    public init(_ message: String, ok: Bool = true) {
        self.ok = ok
        self.message = message
    }
}

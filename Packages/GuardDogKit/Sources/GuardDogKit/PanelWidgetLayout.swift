import Foundation

/// A kind of widget GuardDog Helper's panel can show, each with a figure from the summary (`ActivitySummary`).
public enum PanelWidgetKind: String, Codable, Sendable, CaseIterable {
    /// Connections denied in the last day.
    case denied
    /// Of them, those a blocklist denied.
    case blocked
    /// Lookups GuardDog's DNS proxy answered in the last day.
    case dnsLookups
    /// Data sent and received in the last day.
    case traffic
    /// The same, as a ring split into sent and received.
    case trafficRing
    case sent
    case received
    /// How fast data goes now.
    case rate
    /// The same, as two meters: sending and receiving.
    case rateMeters

    /// The widget's name, for "Add Widget" and VoiceOver.
    public var title: String {
        switch self {
        case .denied: "Denied"
        case .blocked: "Blocked by Blocklists"
        case .dnsLookups: "DNS Lookups"
        case .traffic: "Traffic"
        case .trafficRing: "Traffic Ring"
        case .sent: "Sent"
        case .received: "Received"
        case .rate: "Traffic Rate"
        case .rateMeters: "Rate Meters"
        }
    }

    /// What it shows, in a few words.
    public var detail: String {
        switch self {
        case .denied: "Connections denied in the last 24 hours"
        case .blocked: "Connections a blocklist denied in the last 24 hours"
        case .dnsLookups: "Lookups GuardDog’s DNS answered in the last 24 hours"
        case .traffic: "Data sent and received in the last 24 hours"
        case .trafficRing: "The last 24 hours’ data, split into sent and received"
        case .sent: "Data sent in the last 24 hours"
        case .received: "Data received in the last 24 hours"
        case .rate: "How fast data is going now"
        case .rateMeters: "How fast data is going now, as two meters"
        }
    }
}

/// How much room a panel widget takes: half the panel's width, or all of it.
public enum PanelWidgetSize: String, Codable, Sendable, CaseIterable {
    case small, wide

    public var title: String { self == .small ? "Small" : "Wide" }
}

/// A widget in the panel. A kind shows at most once, so the kind is its identity.
public struct PanelWidget: Codable, Hashable, Sendable, Identifiable {
    public var kind: PanelWidgetKind
    public var size: PanelWidgetSize

    public var id: PanelWidgetKind { kind }

    public init(_ kind: PanelWidgetKind, _ size: PanelWidgetSize = .small) {
        self.kind = kind
        self.size = size
    }
}

/// The widgets in GuardDog Helper's panel, in order, as each person arranges them ("Edit Widgets…"). They're laid out
/// two to a row: a wide one fills its row, and small ones pair up in order.
public struct PanelWidgetLayout: Codable, Hashable, Sendable {
    public private(set) var widgets: [PanelWidget]

    /// What a new panel shows: what was denied and what blocklists stopped, and the day's traffic.
    public static let standard = PanelWidgetLayout([PanelWidget(.denied), PanelWidget(.blocked), PanelWidget(.trafficRing, .wide)])

    /// The widgets in order; a kind already there is left out.
    public init(_ widgets: [PanelWidget]) {
        var seen = Set<PanelWidgetKind>()
        self.widgets = widgets.filter { seen.insert($0.kind).inserted }
    }

    /// The kinds not in the panel, to add.
    public var missing: [PanelWidgetKind] {
        PanelWidgetKind.allCases.filter { kind in !widgets.contains { $0.kind == kind } }
    }

    public func contains(_ kind: PanelWidgetKind) -> Bool { widgets.contains { $0.kind == kind } }

    /// Adds a widget at the end; one already in the panel stays where it is.
    public mutating func add(_ kind: PanelWidgetKind, size: PanelWidgetSize = .small) {
        guard !contains(kind) else { return }
        widgets.append(PanelWidget(kind, size))
    }

    public mutating func remove(_ kind: PanelWidgetKind) {
        widgets.removeAll { $0.kind == kind }
    }

    public mutating func resize(_ kind: PanelWidgetKind, to size: PanelWidgetSize) {
        guard let index = widgets.firstIndex(where: { $0.kind == kind }) else { return }
        widgets[index].size = size
    }

    /// Moves a widget earlier (a negative offset) or later, as far as it can go.
    public mutating func move(_ kind: PanelWidgetKind, by offset: Int) {
        guard let index = widgets.firstIndex(where: { $0.kind == kind }) else { return }
        let target = max(0, min(widgets.count - 1, index + offset))
        guard target != index else { return }
        widgets.insert(widgets.remove(at: index), at: target)
    }

    /// Moves a widget to just before another (dropped on it), or to the end when `other` is nil.
    public mutating func move(_ kind: PanelWidgetKind, before other: PanelWidgetKind?) {
        guard kind != other, let index = widgets.firstIndex(where: { $0.kind == kind }) else { return }
        let widget = widgets.remove(at: index)
        let target = other.flatMap { other in widgets.firstIndex { $0.kind == other } } ?? widgets.count
        widgets.insert(widget, at: target)
    }

    /// Whether a widget can move earlier (`offset` -1) or later (+1).
    public func canMove(_ kind: PanelWidgetKind, by offset: Int) -> Bool {
        guard let index = widgets.firstIndex(where: { $0.kind == kind }) else { return false }
        return widgets.indices.contains(index + offset)
    }

    /// The panel's rows: a wide widget fills a row by itself; small ones pair up in order, and one left over before a
    /// wide one (or at the end) has a row to itself.
    public var rows: [[PanelWidget]] {
        var rows: [[PanelWidget]] = []
        var pending: PanelWidget?
        for widget in widgets {
            if widget.size == .wide {
                if let small = pending { rows.append([small]) }
                pending = nil
                rows.append([widget])
            } else if let small = pending {
                rows.append([small, widget])
                pending = nil
            } else {
                pending = widget
            }
        }
        if let small = pending { rows.append([small]) }
        return rows
    }

    private enum CodingKeys: String, CodingKey {
        case widgets
    }

    /// Reads a layout kept by any version: widgets of kinds this version doesn't know (a later one's) are left out.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let lenient = try values.decode([Lenient].self, forKey: .widgets)
        self.init(lenient.compactMap(\.widget))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(widgets, forKey: .widgets)
    }

    /// A widget, or nothing for one that can't be read.
    private struct Lenient: Decodable {
        var widget: PanelWidget?

        init(from decoder: Decoder) throws {
            widget = try? PanelWidget(from: decoder)
        }
    }
}

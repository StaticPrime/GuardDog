import Foundation
import Testing
@testable import GuardDogKit

/// GuardDog Helper's panel widgets: arranging them, laying them out in rows, and reading what was kept.
struct PanelWidgetLayoutTests {
    @Test("the standard panel shows denied, blocked and the traffic ring, in two rows: catches an empty panel on first run")
    func standard() {
        let layout = PanelWidgetLayout.standard
        #expect(layout.widgets.map(\.kind) == [.denied, .blocked, .trafficRing])
        #expect(layout.rows.map { $0.map(\.kind) } == [[.denied, .blocked], [.trafficRing]])
        #expect(layout.missing.count == PanelWidgetKind.allCases.count - 3)
    }

    @Test("adding, removing, resizing and moving keep each kind once and in order: catches a widget shown twice or lost")
    func editing() {
        var layout = PanelWidgetLayout([PanelWidget(.denied), PanelWidget(.denied, .wide), PanelWidget(.sent)])
        #expect(layout.widgets == [PanelWidget(.denied), PanelWidget(.sent)])
        layout.add(.rate, size: .wide)
        layout.add(.sent, size: .wide)
        #expect(layout.widgets == [PanelWidget(.denied), PanelWidget(.sent), PanelWidget(.rate, .wide)])
        layout.move(.rate, by: -1)
        #expect(layout.widgets.map(\.kind) == [.denied, .rate, .sent])
        layout.move(.denied, by: -1)
        layout.move(.sent, by: 5)
        #expect(layout.widgets.map(\.kind) == [.denied, .rate, .sent])
        #expect(!layout.canMove(.denied, by: -1) && layout.canMove(.denied, by: 1) && !layout.canMove(.sent, by: 1))
        layout.move(.sent, before: .denied)
        #expect(layout.widgets.map(\.kind) == [.sent, .denied, .rate])
        layout.move(.sent, before: nil)
        #expect(layout.widgets.map(\.kind) == [.denied, .rate, .sent])
        layout.resize(.rate, to: .small)
        #expect(layout.widgets[1].size == .small)
        layout.remove(.denied)
        layout.remove(.blocked)
        #expect(layout.widgets.map(\.kind) == [.rate, .sent])
        #expect(layout.missing.contains(.denied) && !layout.missing.contains(.rate))
    }

    @Test("rows pair small widgets in order, and a wide one takes a row of its own: catches a wide widget squeezed beside another")
    func rows() {
        let layout = PanelWidgetLayout([PanelWidget(.denied), PanelWidget(.traffic, .wide), PanelWidget(.sent), PanelWidget(.received),
                                        PanelWidget(.rate)])
        #expect(layout.rows.map { $0.map(\.kind) } == [[.denied], [.traffic], [.sent, .received], [.rate]])
        #expect(PanelWidgetLayout([]).rows.isEmpty)
    }

    @Test("a kept layout reads back, and one from a later version loses only what this one doesn't know: catches a panel reset by one unknown widget")
    func decoding() throws {
        let layout = PanelWidgetLayout([PanelWidget(.dnsLookups, .wide), PanelWidget(.rateMeters)])
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(PanelWidgetLayout.self, from: data) == layout)

        let later = Data("""
            {"widgets": [{"kind": "denied", "size": "small"}, {"kind": "weather", "size": "small"}, {"kind": "sent", "size": "huge"},
                         {"kind": "denied", "size": "wide"}, {"kind": "received", "size": "wide"}]}
            """.utf8)
        let read = try JSONDecoder().decode(PanelWidgetLayout.self, from: later)
        #expect(read.widgets == [PanelWidget(.denied), PanelWidget(.received, .wide)])
    }

    @Test("every kind has a name and a description: catches a blank Add menu item")
    func titles() {
        for kind in PanelWidgetKind.allCases {
            #expect(!kind.title.isEmpty && !kind.detail.isEmpty)
        }
        #expect(Set(PanelWidgetKind.allCases.map(\.title)).count == PanelWidgetKind.allCases.count)
    }
}

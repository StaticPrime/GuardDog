#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// The menu bar panel's pictures, with the sample traffic (`-GDSampleData YES`, which `-GDSnapshot` implies). The panel
/// is dark whatever the Mac's look, so each is drawn once.
///
/// `-GDPanelState` draws it in made-up states, given as a list: `healthy` (asking, nothing waiting, nothing to review,
/// no update), `waiting` (connections waiting for an answer), `off` (the filter off for a few minutes), `review` (rules
/// to review), `update` (a newer GuardDog), `all` (all four at once), `allowing` and `denying` (the silent modes, one set
/// by a profile), `dnsOff`, `quiet` (nothing blocked, no rules that last a while, no profiles, no traffic), `connecting`
/// and `unreachable`. It's read as GuardDog Helper starts, before anything else, and changes only what the panel shows.
/// `-GDPanelDetail filter|dns|profile|traffic|blocked|temporary` draws that tile's details beside the panel, as they're
/// seen, and `healthyPaws` the window "Scan with HealthyPaws" opens, with made-up checks. `-GDPanelWindow YES` draws
/// the panel as its window shows it at the top right of the screen, with its close button, and `-GDTall YES` all of
/// it, unscrolled.
@MainActor
enum PanelSnapshots {
    private static var defaults: UserDefaults { .standard }

    /// Gives the panel the made-up state asked for.
    static func prepare(_ model: PanelModel) {
        guard let names = defaults.string(forKey: "GDPanelState")?.split(separator: ",").map(String.init), !names.isEmpty else { return }
        let offUntil = Date().addingTimeInterval(4 * 60)
        model.adjust = { state in
            for name in names { apply(name, to: &state, offUntil: offUntil) }
        }
    }

    private static func apply(_ name: String, to state: inout PanelState, offUntil: Date) {
        switch name {
        case "healthy":
            state.filterSwitch = .on
            state.mode = .ask
            state.modeProfile = nil
            state.waiting = 0
            state.toReview = 0
            state.update = nil
        case "waiting":
            state.waiting = 2
        case "off":
            state.filterSwitch = .offUntil(offUntil)
        case "review":
            state.toReview = 3
        case "update":
            state.update = "1.2.0"
        case "all":
            state.waiting = 1
            state.filterSwitch = .offUntil(offUntil)
            state.toReview = 2
            state.update = "1.2.0"
        case "allowing", "denying":
            state.mode = name == "allowing" ? .allowSilently : .denySilently
            if state.profiles.isEmpty { state.profiles = [Profile(name: "Travel", mode: state.mode), Profile(name: "Home")] }
            state.activeProfileID = state.profiles.first?.id
            state.modeProfile = state.profiles.first?.name
        case "dnsOff":
            state.dnsIsOn = false
        case "quiet":
            state.blocked = []
            state.temporary = []
            state.profiles = []
            state.activeProfileID = nil
            state.rate = (0, 0)
            state.showsRates = false
            state.topApps = []
            state.chart = state.chart.map { ChartBucket(start: $0.start, counts: HistoryCounts()) }
        case "connecting":
            state.reach = .connecting
        case "unreachable":
            state.reach = .unavailable("The connection to GuardDog’s network filter was interrupted.")
        default:
            print("GDPanelState: no state called “\(name)”")
        }
    }

    /// Draws the panel, with a tile's details beside it when one is asked for, and quits.
    static func draw(_ name: String, helper: HelperDelegate) {
        let model = helper.panelModel
        model.inWindow = defaults.bool(forKey: "GDPanelWindow")
        model.scrollHeight = defaults.bool(forKey: "GDTall") ? 3_000 : 620
        if defaults.string(forKey: "GDPanelDetail") == "healthyPaws" {
            guard let window = picture(of: HealthyPawsPanel.samplePicture()) else { exit(1) }
            HelperDebug.write(window, to: name)
            return
        }
        if let detail = defaults.string(forKey: "GDPanelDetail") {
            guard let tile = PanelTile(rawValue: detail) else {
                print("GDPanelDetail: no tile called “\(detail)”")
                exit(1)
            }
            model.detail = tile
        }
        guard let panel = picture(of: HelperPanelView(model: model)) else {
            print("GDSnapshot: nothing to draw")
            exit(1)
        }
        if model.detail != nil, let details = picture(of: PanelDetailView(model: model)), let both = sideBySide(details, panel) {
            HelperDebug.write(both, to: name)
        } else {
            HelperDebug.write(panel, to: name)
        }
    }

    /// A view drawn in a window that's never shown, dark as the panel is.
    private static func picture(of view: some View) -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let window = PictureWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// A window that's never shown but draws its controls as the panel's, which has the keyboard, does: a switch that's
    /// on in GuardDog's orange, rather than grey.
    private final class PictureWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    /// The details and the panel side by side, tops level, as they're seen.
    private static func sideBySide(_ left: NSBitmapImageRep, _ right: NSBitmapImageRep) -> NSBitmapImageRep? {
        let scale = CGFloat(right.pixelsWide) / max(1, right.size.width)
        let gap = Int(PanelWindow.sideGap * scale)
        let width = left.pixelsWide + gap + right.pixelsWide
        let height = max(left.pixelsHigh, right.pixelsHigh)
        guard let both = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: both) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        left.draw(in: NSRect(x: 0, y: height - left.pixelsHigh, width: left.pixelsWide, height: left.pixelsHigh))
        right.draw(in: NSRect(x: left.pixelsWide + gap, y: height - right.pixelsHigh, width: right.pixelsWide, height: right.pixelsHigh))
        NSGraphicsContext.restoreGraphicsState()
        return both
    }
}
#endif

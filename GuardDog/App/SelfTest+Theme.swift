#if DEBUG
import AppKit
import SwiftUI

extension SelfTest {
    /// Colors as they show in one appearance, and the pairs found under 4.5:1 there (what small text needs).
    private struct ContrastProbe {
        let name: String
        let appearance: NSAppearance
        var low: [String] = []

        /// The appearances checked: light and dark.
        static var both: [ContrastProbe] {
            [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)].compactMap { name, appearance in
                NSAppearance(named: appearance).map { ContrastProbe(name: name, appearance: $0) }
            }
        }

        /// A color as it shows in this appearance, laid over `under` when it's see-through.
        func shown(_ color: Color, over under: [Double]? = nil) -> [Double] { shown(NSColor(color), over: under) }

        func shown(_ color: NSColor, over under: [Double]? = nil) -> [Double] {
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
            guard let resolved else { return [0, 0, 0] }
            let rgb = [resolved.redComponent, resolved.greenComponent, resolved.blueComponent].map(Double.init)
            guard let under else { return rgb }
            let alpha = Double(resolved.alphaComponent)
            return zip(rgb, under).map { $0 * alpha + $1 * (1 - alpha) }
        }

        /// The canvas, the bars and the panels.
        var grounds: [(String, [Double])] { [("canvas", shown(Theme.canvas)), ("bar", shown(Theme.bar)), ("panel", shown(Theme.surface))] }

        static func luminance(_ rgb: [Double]) -> Double {
            let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }

        mutating func expect(_ what: String, _ text: [Double], on background: [Double]) {
            let (a, b) = (Self.luminance(text), Self.luminance(background))
            let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
            if ratio < 4.5 { low.append("\(what) in \(name): \(ratio.formatted(.number.precision(.fractionLength(2))))") }
        }
    }

    /// Words in GuardDog's own colors read at 4.5:1 or more (what small text needs) on what they sit on, in light and
    /// dark: the quietest text, the orange and the blue for words, and the state colors on the canvas, the bars and the
    /// panels; the orange for words on the orange's own tints and the chosen row; text on the orange fill; and the state
    /// colors on their status capsules' tint.
    static func checkThemeContrast() {
        var low: [String] = []
        for var probe in ContrastProbe.both {
            for (ground, color) in probe.grounds {
                probe.expect("the quietest text on the \(ground)", probe.shown(Theme.textTertiary), on: color)
                probe.expect("the orange for words on the \(ground)", probe.shown(Theme.accentText), on: color)
                probe.expect("the blue for words on the \(ground)", probe.shown(Theme.shieldText), on: color)
                probe.expect("a badge's words on the \(ground)", probe.shown(Theme.accentText), on: probe.shown(Theme.accentText.opacity(Theme.badgeTint), over: color))
                for (state, stateColor) in [("danger", Theme.danger), ("success", Theme.success), ("warning", Theme.warning)] {
                    probe.expect("the \(state) color on the \(ground)", probe.shown(stateColor), on: color)
                }
                probe.expect("a status capsule's words on the \(ground)", probe.shown(Theme.textPrimary),
                             on: probe.shown(Theme.success.opacity(0.14), over: color))
            }
            probe.expect("the orange for words on the chosen row", probe.shown(Theme.accentText), on: probe.shown(Theme.selection))
            probe.expect("words on the chosen row", probe.shown(Theme.onSelection), on: probe.shown(Theme.selection))
            probe.expect("words on the orange fill", probe.shown(Theme.onAccent), on: probe.shown(Theme.accentFill))
            low += probe.low
        }
        check("GuardDog's colors for words read at 4.5:1 or more on what they sit on, in light and dark", low.isEmpty, low.joined(separator: "; "))
        checkGlassContrast()
    }

    /// Words still read at 4.5:1 or more on glass, with the desktop behind it at its worst (`GlassLook`): the washes of
    /// a window's pages over its frosted ground, the connection list's stripes on theirs, and the wash of a floating pane
    /// over Liquid Glass.
    private static func checkGlassContrast() {
        var low: [String] = []
        for var probe in ContrastProbe.both {
            let frosted = probe.shown(Theme.dynamic(light: GlassLook.frostedExtremes.light, dark: GlassLook.frostedExtremes.dark))
            let liquid = probe.shown(Theme.dynamic(light: GlassLook.liquidExtremes.light, dark: GlassLook.liquidExtremes.dark))
            let list = probe.shown(Theme.surfaceWash, over: frosted)
            let grounds = [("canvas", probe.shown(Theme.canvasWash, over: frosted)), ("bar", probe.shown(Theme.barWash, over: frosted)),
                           ("panel", list), ("striped row", probe.shown(Theme.stripeNS, over: list)),
                           ("floating pane", probe.shown(Theme.paneWash, over: liquid))]
            let words = [("words", Theme.textPrimary), ("the quieter text", Theme.textSecondary), ("the quietest text", Theme.textTertiary),
                         ("the orange for words", Theme.accentText), ("the blue for words", Theme.shieldText),
                         ("the danger color", Theme.danger), ("the success color", Theme.success), ("the warning color", Theme.warning)]
            for (ground, color) in grounds {
                for (what, text) in words { probe.expect("\(what) on the glass \(ground)", probe.shown(text), on: color) }
            }
            low += probe.low
        }
        check("GuardDog's words read at 4.5:1 or more on its glass, over the darkest and lightest desktops", low.isEmpty, low.joined(separator: "; "))
    }
}
#endif

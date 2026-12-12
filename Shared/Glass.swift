import AppKit
import SwiftUI

/// GuardDog's glass, the look of its windows and panels: Liquid Glass on macOS 26 and later, and on macOS 14 and 15 the
/// frosted glass they have (materials and visual effect views). macOS makes either one solid by itself while Reduce
/// Transparency is on.
///
/// It comes in two layers. A window of pages (Settings, About) is frosted all over (`GlassBackdrop`), with its pages
/// washed thinly over that (`Theme.canvasWash` and the others), so the desktop's colors come through without the words
/// losing their contrast. (GuardDog's main window is drawn on deep backdrops instead, with its pages on solid panels:
/// see `WindowChrome`.)
/// What floats on a page or over the desktop (a card, a control over the map, an alert) is glass of its own
/// (`glassCard`, `glassPane`, `floatingGlass`): Liquid Glass where there is any.
///
/// (Not named `Glass`, which is SwiftUI's own.)
enum GlassLook {
    /// Whether what floats is Liquid Glass: on macOS 26 and later. Debug builds: `-GDRegularGlass YES` shows what
    /// earlier macOS shows instead.
    nonisolated static var isLiquid: Bool {
        guard #available(macOS 26, *) else { return false }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "GDRegularGlass") { return false }
        #endif
        return true
    }

    /// What a window's frosted ground comes to at its darkest in Light Mode (over a black desktop) and its lightest in
    /// Dark Mode (over a white one), as macOS 27 draws it: the self-test checks that words still read on the washes
    /// laid over these.
    nonisolated static let frostedExtremes: (light: UInt32, dark: UInt32) = (0xD4D3D3, 0x686666)
    /// The same for Liquid Glass straight over the desktop, which lets far more of it through.
    nonisolated static let liquidExtremes: (light: UInt32, dark: UInt32) = (0x979796, 0x858585)
}

// MARK: - A window's ground

/// The frosted ground of a window, which the desktop shows through.
final class GlassBackdropView: NSVisualEffectView {
    /// `alwaysActive`: frosted even while its window isn't the one being used, for panels that float over other apps.
    init(alwaysActive: Bool = false) {
        super.init(frame: .zero)
        material = .underWindowBackground
        blendingMode = .behindWindow
        state = alwaysActive ? .active : .followsWindowActiveState
    }

    /// The ground with `content` on it, filling it.
    convenience init(holding content: NSView) {
        self.init()
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// `GlassBackdropView` behind a SwiftUI view.
struct GlassBackdrop: NSViewRepresentable {
    var alwaysActive = false

    func makeNSView(context: Context) -> GlassBackdropView { GlassBackdropView(alwaysActive: alwaysActive) }
    func updateNSView(_ view: GlassBackdropView, context: Context) {}
}

extension NSWindow {
    /// Lets glass fill a window, its title bar too: what's in it draws `windowGlass()` or `floatingGlass()` behind itself.
    func wearGlass() {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
    }
}

extension EnvironmentValues {
    /// Set inside a floating pane of glass: what's carded in it is a thin pane rather than more glass, which can't see
    /// through glass.
    @Entry var isOnGlass = false
    /// Set on what the main window holds on a solid panel (the inspector): what would be frosted all over is the
    /// panel's own surface instead.
    @Entry var isOnSurfacePanel = false
}

extension View {
    /// A window of pages (Settings, About): frosted all over, the page washed over it. On the main window's solid
    /// panels, the panel shows instead.
    func windowGlass() -> some View {
        modifier(WindowGlass())
    }

    /// A window floating over other apps (a question, a capture): Liquid Glass, or before it frosted glass.
    func floatingGlass() -> some View {
        environment(\.isOnGlass, true)
            .background { FloatingGround().ignoresSafeArea() }
    }

    /// A card on a page (the inspector's, a figure, a list in the statistics): Liquid Glass, or before it a frosted pane,
    /// with a fine edge.
    func glassCard(cornerRadius: CGFloat) -> some View {
        modifier(GlassCard(cornerRadius: cornerRadius))
    }

    /// What floats over other things (a control over the map, a chart's readout, an alert over the desktop): glass,
    /// washed so its words read whatever is behind it.
    func glassPane(in shape: some InsettableShape) -> some View {
        modifier(GlassPane(shape: shape))
    }
}

/// Cards near one another, drawn together, so their glass matches. Spaced so they never run into each other.
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *), GlassLook.isLiquid {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
    }
}

/// The ground of a floating window: Liquid Glass, or before it frosted glass, washed so its words read.
struct FloatingGround: View {
    var body: some View {
        if #available(macOS 26, *), GlassLook.isLiquid {
            Rectangle().fill(Theme.paneWash).glassEffect(.regular, in: Rectangle())
        } else {
            Theme.paneWash.background(GlassBackdrop(alwaysActive: true))
        }
    }
}

private struct WindowGlass: ViewModifier {
    @Environment(\.isOnSurfacePanel) private var isOnSurfacePanel

    func body(content: Content) -> some View {
        content.background {
            if !isOnSurfacePanel {
                Theme.canvasWash.background(GlassBackdrop()).ignoresSafeArea()
            }
        }
    }
}

private struct GlassCard: ViewModifier {
    @Environment(\.isOnGlass) private var isOnGlass
    let cornerRadius: CGFloat

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    func body(content: Content) -> some View {
        if isOnGlass {
            content
                .background(shape.fill(Theme.surfaceWash))
                .overlay(shape.strokeBorder(Theme.divider))
        } else if #available(macOS 26, *), GlassLook.isLiquid {
            content
                .background(shape.fill(Theme.surfaceWash))
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(Theme.surfaceWash))
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Theme.divider))
        }
    }
}

private struct GlassPane<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        let inside = content
            .environment(\.isOnGlass, true)
            .background(shape.fill(Theme.paneWash))
        if #available(macOS 26, *), GlassLook.isLiquid {
            inside
                .glassEffect(.regular, in: shape)
                .contentShape(shape)
        } else {
            inside
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Theme.divider))
                .contentShape(shape)
        }
    }
}

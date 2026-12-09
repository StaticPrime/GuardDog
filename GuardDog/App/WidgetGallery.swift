#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// The faces of GuardDog's widgets, drawn by the app for checking them without adding them to the desktop.
/// `-GDWidgetGallery YES` with `-GDSnapshot <file name>`: the snapshot is every widget in each size it comes in, light and
/// dark, drawn from the sample filter's figures; `-GDWidgetGallery light` or `dark` draws one appearance only. The cards
/// are about what macOS draws: it adds the margins and the corners itself, and the desktop's tint.
enum WidgetGallery {
    static var isRequested: Bool { DebugLaunchOptions.defaults.string(forKey: "GDWidgetGallery") != nil }

    /// One face in one size, as the widget extension draws it (without its links and buttons).
    struct Face {
        let name: String
        let size: WidgetFaceSize
        let view: AnyView
    }

    /// Every widget, in the sizes it comes in, with some states worth seeing: the filter off for a while under a profile
    /// that sets the mode, GuardDog's DNS off, and the filter out of reach.
    static func faces(_ summary: ActivitySummary, now: Date) -> [[Face]] {
        var paused = summary
        paused.filterSwitch = .offUntil(now.addingTimeInterval(3_600))
        paused.profileName = paused.profileName ?? "Travel"
        paused.profileSetsMode = true
        var noDNS = summary
        noDNS.dnsLookups = nil
        noDNS.dnsBlocked = nil
        let sizes: [WidgetFaceSize] = [.small, .medium]
        return [
            sizes.map { Face(name: "Status", size: $0, view: AnyView(WidgetStatusFace(summary: summary, size: $0, now: now))) },
            sizes.map { Face(name: "Status, off for an hour", size: $0, view: AnyView(WidgetStatusFace(summary: paused, size: $0, now: now))) },
            WidgetFaceSize.allCases.map { Face(name: "Traffic", size: $0, view: AnyView(WidgetTrafficFace(summary: summary, size: $0))) },
            sizes.map { Face(name: "Denied & Blocked", size: $0, view: AnyView(WidgetDeniedFace(summary: summary, size: $0))) },
            sizes.map { Face(name: "DNS", size: $0, view: AnyView(WidgetDNSFace(summary: summary, size: $0))) }
                + [Face(name: "DNS, off", size: .small, view: AnyView(WidgetDNSFace(summary: noDNS, size: .small)))],
            WidgetFaceSize.allCases.map { Face(name: "Recently Denied", size: $0, view: AnyView(WidgetRecentDeniedFace(summary: summary, size: $0))) },
            sizes.map { Face(name: "Filter not running", size: $0, view: AnyView(WidgetUnreachableFace(size: $0))) },
        ]
    }

    /// A face as a widget of its size: GuardDog's background, and the margins and corners macOS gives a widget.
    static func card(_ face: Face, scheme: ColorScheme) -> some View {
        face.view
            .padding(16)
            .frame(width: face.size.points.width, height: face.size.points.height)
            .background(WidgetPalette(scheme).surface)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, scheme)
    }

    /// Draws a view at twice its size, as on a Retina screen, in sRGB (left to itself, the renderer may make an HDR
    /// image, which looks dim where it isn't shown as one).
    static func render(_ view: some View) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        var image: CGImage?
        renderer.render(rasterizationScale: 2) { size, draw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: Int((size.width * 2).rounded(.up)), height: Int((size.height * 2).rounded(.up)),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.scaleBy(x: 2, y: 2)
            draw(context)
            image = context.makeImage()
        }
        return image
    }

    /// How many colors a sample of an image's pixels has: one or two for a blank one.
    static func colorCount(_ image: CGImage) -> Int {
        let rep = NSBitmapImageRep(cgImage: image)
        var colors = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 5) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                var pixel = [Int](repeating: 0, count: 4)
                rep.getPixel(&pixel, atX: x, y: y)
                colors.insert(pixel.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1 & 0xFF) })
            }
        }
        return colors.count
    }

    /// The gallery for one appearance: a row a widget, on a plain desktop.
    struct Sheet: View {
        let rows: [[Face]]
        let scheme: ColorScheme

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(rows.indices, id: \.self) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(rows[row].first?.name ?? "").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(scheme == .dark ? Color(white: 0.85) : Color(white: 0.25))
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(rows[row].indices, id: \.self) { index in
                                WidgetGallery.card(rows[row][index], scheme: scheme)
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(width: 1_000, alignment: .topLeading)
            .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.84))
            .environment(\.colorScheme, scheme)
        }
    }

    /// Writes the gallery as the snapshot `name` (as `DebugLaunchOptions` writes a window's), and quits.
    static func snapshot(_ name: String, app: AppModel?) {
        Task { @MainActor in
            let now = Date()
            var summary = ActivitySummary.example(at: now)
            if let app, case let .summary(figures)? = try? await app.state.ask(.summary) { summary = figures }
            let schemes: [ColorScheme] = switch DebugLaunchOptions.defaults.string(forKey: "GDWidgetGallery")?.lowercased() {
            case "light": [.light]
            case "dark": [.dark]
            default: [.light, .dark]
            }
            let rows = faces(summary, now: now)
            let gallery = HStack(alignment: .top, spacing: 0) {
                ForEach(schemes, id: \.self) { Sheet(rows: rows, scheme: $0) }
            }
            guard let image = render(gallery), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                print("GDSnapshot: the widgets didn’t draw")
                exit(1)
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try? png.write(to: url)
            print("GDSnapshot: \(url.path)")
            if DebugLaunchOptions.defaults.bool(forKey: "GDSnapshotPrint") { print("GDSnapshotData: " + png.base64EncodedString()) }
            fflush(stdout)
            exit(0)
        }
    }
}
#endif

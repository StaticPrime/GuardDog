import GuardDogKit
import Observation
import SwiftUI

/// The background colours to choose from in Settings ▸ General, the same in all of PuggleSoft's apps. White words, and
/// the words in colour, read on each of them and on a card on it at 4.5:1 or better.
enum BackdropColor: String, CaseIterable, Identifiable {
    case green, teal, aqua, blue, indigo, violet, plum, berry, red, orange, slate

    var id: Self { self }
    var name: String { rawValue.capitalized }

    /// Top to bottom.
    var pair: (top: UInt32, bottom: UInt32) {
        switch self {
        case .green: (0x2E5A2A, 0x0C1F0B)
        case .teal: (0x0F5C52, 0x052320)
        case .aqua: (0x0E5566, 0x06232B)
        case .blue: (0x1A4A9E, 0x06142E)
        case .indigo: (0x2F3F8F, 0x0C1233)
        case .violet: (0x41307E, 0x140D2B)
        case .plum: (0x5B2C6F, 0x1F0B27)
        case .berry: (0x7A1E45, 0x290818)
        case .red: (0x8A1F2B, 0x2A070B)
        case .orange: (0x7A3E12, 0x2B1205)
        case .slate: (0x34485C, 0x101820)
        }
    }

    /// GuardDog's own, until another is chosen: the gray, quieter than the orange.
    static let standard = BackdropColor.slate
    /// Where the choices are kept: the colour, and whether Rotating colors is on instead.
    static let key = "BackgroundColor"
    static let rotatingKey = "RotatingColors"
}

/// The background colour chosen in Settings ▸ General, kept with the choices GuardDog Helper reads too, so its
/// connection alert follows it. What's drawn with `Backdrop`'s colours is drawn again as soon as it changes.
@Observable
final class BackdropChoice {
    static let shared = BackdropChoice()

    private(set) var color = BackdropColor.standard
    private(set) var rotating = false

    private static let changed = Notification.Name("com.pugglesoft.GuardDog.BackgroundColorChanged")
    private var defaults: UserDefaults { HelperPreferences.sharedDefaults }

    private init() {
        read()
        DistributedNotificationCenter.default().addObserver(forName: Self.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    func choose(_ color: BackdropColor) {
        self.color = color
        defaults.set(color.rawValue, forKey: BackdropColor.key)
        tell()
    }

    func rotate(_ on: Bool) {
        rotating = on
        defaults.set(on, forKey: BackdropColor.rotatingKey)
        tell()
    }

    private func read() {
        color = defaults.string(forKey: BackdropColor.key).flatMap(BackdropColor.init) ?? .standard
        rotating = defaults.bool(forKey: BackdropColor.rotatingKey)
    }

    private func tell() {
        DistributedNotificationCenter.default().postNotificationName(Self.changed, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }
}

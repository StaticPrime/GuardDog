import AppKit
import GuardDogKit
import Observation

/// Which programs are network extensions (VPN, proxy and content filter providers), read from their extension bundles'
/// Info.plist once each.
final class ExtensionLookup {
    private var known: [String: Bool] = [:]

    func isNetworkExtension(_ identity: ProcessIdentity) -> Bool {
        guard let bundle = identity.extensionBundle else { return false }
        if let found = known[bundle.path] { return found }
        let info = NSDictionary(contentsOfFile: bundle.path + "/Contents/Info.plist") as? [String: Any]
        let found = NetworkExtensions.isNetworkExtension(identity, info: info)
        known[bundle.path] = found
        return found
    }

    /// What a row's extension badge says about a program, in words.
    func help(for identity: ProcessIdentity) -> String? {
        guard let bundle = identity.extensionBundle else { return nil }
        let name = (bundle.path as NSString).lastPathComponent
        let kind = bundle.kind == .appExtension ? "An app extension" : "A system extension"
        guard isNetworkExtension(identity) else { return "\(kind) (\(name)), which macOS runs apart from its app." }
        return "\(kind) (\(name)) that provides a network extension: a VPN, a proxy or a content filter. Its connections mostly carry "
            + "other apps’ traffic again; the filter bar’s Show menu can leave them out."
    }
}

/// What apps' developers say about their connections (their Internet Access Policies), for the inspector. Each app's is
/// read once, off the main thread, and kept by the app's path: the inspector asks on every refresh.
@MainActor @Observable
final class AccessPolicies {
    /// Each app's policy, by its path; nil for an app that has none.
    private var read: [String: InternetAccessPolicy?] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    /// An app's policy: nil while it's read for the first time (the inspector shows it when it's in) and for an app that
    /// has none.
    func policy(for identity: ProcessIdentity) -> InternetAccessPolicy? {
        guard !identity.isUnknown, let path = identity.appPath else { return nil }
        if let known = read[path] { return known }
        guard reading.insert(path).inserted else { return nil }
        Task.detached(priority: .utility) { [weak self] in
            let policy = InternetAccessPolicy.load(appAt: URL(fileURLWithPath: path))
            await self?.keep(policy, for: path)
        }
        return nil
    }

    private func keep(_ policy: InternetAccessPolicy?, for path: String) {
        read[path] = .some(policy)
        reading.remove(path)
    }
}

/// A small capsule beside a row's name: the program is an extension, or a blocklist denied the connections. A badge
/// with a menu opens it when clicked; any other lets the click through to its row.
final class RowBadge: NSButton {
    /// The menu a click opens; nil for a badge that only says something.
    var menuProvider: (() -> NSMenu?)?
    /// On a chosen row the list highlights, the badge takes the highlight's colors.
    var isEmphasized = false { didSet { if isEmphasized != oldValue { needsDisplay = true } } }
    private var text = ""
    private var symbol: String?
    private var tint: NSColor = .secondaryLabelColor

    private static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        target = self
        action = #selector(openMenu)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ text: String, symbol: String?, tint: NSColor, help: String, spoken: String) {
        if text != self.text || symbol != self.symbol { invalidateIntrinsicContentSize() }
        self.text = text
        self.symbol = symbol
        self.tint = tint
        toolTip = help
        setAccessibilityLabel(spoken)
        setAccessibilityHelp(help)
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width(text, symbol: symbol), height: 16)
    }

    /// How wide a badge with these words and this symbol is.
    static func width(_ text: String, symbol: String?) -> CGFloat {
        let width = text.isEmpty ? 0 : (text as NSString).size(withAttributes: [.font: font]).width
        return ceil(width) + (symbol == nil ? 0 : 12) + 11
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = isEmphasized ? NSColor.alternateSelectedControlTextColor : tint
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: (bounds.height - 1) / 2, yRadius: (bounds.height - 1) / 2)
        // A solid ground under the tint, so the words read the same on glass.
        if !isEmphasized {
            Theme.surfaceNS.setFill()
            shape.fill()
        }
        color.withAlphaComponent(isEmphasized ? 0.2 : Theme.badgeTint).setFill()
        shape.fill()
        color.withAlphaComponent(isEmphasized ? 0.5 : 0.28).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        var x: CGFloat = 5.5
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold).applying(.init(hierarchicalColor: color))) {
            let size = image.size
            image.draw(in: NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height), from: .zero,
                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 12
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: color]
        let height = (text as NSString).size(withAttributes: attributes).height
        (text as NSString).draw(at: NSPoint(x: x, y: (bounds.height - height) / 2), withAttributes: attributes)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        menuProvider == nil ? nil : super.hitTest(point)
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        menuProvider == nil ? .staticText : .menuButton
    }

    override func isAccessibilityElement() -> Bool { true }

    @objc private func openMenu() {
        guard let menu = menuProvider?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height + 3 : -3), in: self)
    }

    override func accessibilityPerformPress() -> Bool {
        guard menuProvider != nil else { return false }
        openMenu()
        return true
    }
}

/// Whether ⌥ is held while GuardDog is in front: the chart shows rates then.
@Observable
final class OptionKey {
    static let shared = OptionKey()
    private(set) var isDown = false
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observer: Any?

    private init() {
        #if DEBUG
        // `-GDOptionDown YES`: as if ⌥ were held, for snapshots of the chart's rates.
        isDown = UserDefaults.standard.bool(forKey: "GDOptionDown")
        #endif
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let down = event.modifierFlags.contains(.option)
            if self?.isDown != down { self?.isDown = down }
            return event
        }
        // A key let go of while another app is in front is never heard: start again from nothing.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isDown == true { self?.isDown = false } }
        }
    }
}

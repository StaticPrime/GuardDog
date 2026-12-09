import AppKit
import dnssd
import GuardDogKit
import Network
import os

/// Where this Mac is, from its address on the internet, for the map's lines while no place is chosen (Settings ▸
/// Monitor ▸ My location ▸ Automatic). The address is learned from the Mac itself or its router, never from a server on
/// the internet: a global IPv6 address on one of the Mac's own network interfaces (Ethernet or Wi-Fi, not a VPN or a
/// tunnel), else a public IPv4 address on one, else the address the router says it has, which macOS's mDNSResponder
/// asks it for (with PCP, NAT-PMP or UPnP, on the local network only). The location databases inside GuardDog then give
/// the town or city. Only that place is kept (`AppSettings.publicPlace`); the address is forgotten at once.
///
/// It looks as GuardDog opens, a moment after the Mac joins another network or wakes, and otherwise at most every five
/// minutes, as the Monitor or Settings ▸ Monitor shows; and only while no place is chosen and Location Services doesn't
/// place the Mac. With the sample traffic it never looks: a debug run can say which address to take (`-GDPublicAddress`).
@MainActor
final class MyPlace {
    /// What's known of where the public address puts this Mac.
    enum Standing: Equatable {
        /// Not looked for yet (with the sample traffic, never).
        case notLooked
        /// Looking for the first time.
        case looking
        case found(PublicPlace)
        case unknown(Reason)

        /// The place found; nil for anything else.
        var place: PublicPlace? {
            if case let .found(place) = self { place } else { nil }
        }
    }

    /// Why the public address doesn't place this Mac.
    enum Reason: Equatable, CaseIterable {
        /// The Mac isn't on a network.
        case offline
        /// No address of the Mac's own is public, and its router doesn't say its own: it doesn't speak PCP, NAT-PMP or
        /// UPnP, or has them turned off.
        case noAnswer
        /// The router's own address is private or shared: another router, or the provider's (carrier-grade NAT), is
        /// between it and the internet.
        case behindAnother
        /// The location databases don't place the address, or the build has none.
        case notInDatabase
    }

    private let settings: AppSettings
    private let geo: GeoLookup
    private let isSample: Bool
    /// The address to take for this Mac's instead of looking (`-GDPublicAddress`, and the self-test).
    private var pretended: String?
    private var pathMonitor: NWPathMonitor?
    private var path: NWPath?
    /// The network as last seen (its state, routers and interfaces), to tell another network from the same one.
    private var network: String?
    private var wakeObserver: (any NSObjectProtocol)?
    private var pendingLook: Task<Void, Never>?
    private var router: RouterQuestion?
    private var lastLooked: Date?
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Location")
    /// How many times it looked at the Mac's addresses (and asked the router), for the self-test.
    private(set) var looks = 0

    /// How often it looks at most, unless the Mac joined another network or woke.
    static let interval: TimeInterval = 5 * 60
    /// How long after a change of network, or waking, it waits for the network to settle.
    static let settling: Duration = .seconds(2)

    init(settings: AppSettings, geo: GeoLookup, isSample: Bool, pretend address: String? = nil) {
        self.settings = settings
        self.geo = geo
        self.isSample = isSample
        pretended = address
        follow(self, read: { _ = $0.isWanted }, changed: { $0.update() })
        update()
    }

    /// Wanted while no place is chosen and Location Services doesn't place the Mac.
    private var isWanted: Bool {
        guard settings.myLocation == nil else { return false }
        if settings.helper.usesLocationServices, case .located = settings.servicesLocation { return false }
        return true
    }

    /// Looks again, unless it looked in the last five minutes: as the Monitor or Settings ▸ Monitor shows.
    func refresh() {
        guard isWanted, pathMonitor != nil, router == nil else { return }
        if let lastLooked, Date().timeIntervalSince(lastLooked) < Self.interval { return }
        look()
    }

    #if DEBUG
    /// Takes `address` for this Mac's public address instead of looking (`-GDPublicAddress`, and the self-test); nil
    /// forgets what was found and looks again (never, with the sample traffic).
    func pretend(_ address: String?) {
        stop()
        pretended = address
        set(.notLooked)
        update()
    }
    #endif

    private func update() {
        if isWanted { start() } else { stop() }
    }

    private func start() {
        if let pretended {
            set(GuardDogKit.IPAddress(pretended).map(place) ?? .unknown(.notInDatabase))
            return
        }
        guard !isSample, pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.pathChanged(path) }
        }
        pathMonitor = monitor
        monitor.start(queue: .main)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                         queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookSoon() }
        }
    }

    /// Stops looking. What was found stays, for when it's wanted again.
    private func stop() {
        pathMonitor?.cancel()
        pathMonitor = nil
        path = nil
        network = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        pendingLook?.cancel()
        pendingLook = nil
        router?.cancel()
        router = nil
    }

    /// macOS's view of the network changed: at once the first time, then, if the Mac may be on another network, a
    /// moment later.
    private func pathChanged(_ path: NWPath) {
        self.path = path
        let network = "\(path.status) \(path.gateways) \(path.availableInterfaces.map(\.name))"
        guard network != self.network else { return }
        let first = self.network == nil
        self.network = network
        if first { look() } else { lookSoon() }
    }

    private func lookSoon() {
        pendingLook?.cancel()
        pendingLook = Task { [weak self] in
            try? await Task.sleep(for: MyPlace.settling)
            guard !Task.isCancelled else { return }
            self?.look()
        }
    }

    /// Looks at the Mac's own addresses, then asks the router. Until there's an answer, what was found before stands.
    private func look() {
        pendingLook?.cancel()
        pendingLook = nil
        router?.cancel()
        router = nil
        guard isWanted, !isSample, pretended == nil else { return }
        lastLooked = Date()
        looks += 1
        guard path?.status != .unsatisfied else {
            // Offline, the Mac is wherever it was found last.
            if settings.publicPlace.place == nil { set(.unknown(.offline), from: "the network state") }
            return
        }
        let preferred = path?.availableInterfaces.map(\.name) ?? []
        if let address = PublicAddress.pick(from: Self.interfaceAddresses(), primary: preferred) {
            set(place(address), from: address.isIPv4 ? "an IPv4 address on this Mac" : "an IPv6 address on this Mac")
            return
        }
        if settings.publicPlace == .notLooked { set(.looking) }
        let question = RouterQuestion { [weak self] answer in
            guard let self else { return }
            router = nil
            switch answer {
            case let .address(address): set(place(address), from: "the router")
            case .behindAnother: set(.unknown(.behindAnother), from: "the router")
            case .none: set(.unknown(.noAnswer), from: "the router")
            }
        }
        router = question
        question.ask()
    }

    /// Where the databases put an address, without the address.
    private func place(_ address: GuardDogKit.IPAddress) -> Standing {
        PublicPlace(geo.lookup(address.description)).map(Standing.found) ?? .unknown(.notInDatabase)
    }

    /// `source`: where the address came from, for the log (which never has the address, and keeps the place private).
    private func set(_ standing: Standing, from source: String? = nil) {
        if let source {
            switch standing {
            case let .found(place): log.info("This Mac is placed by its public address, from \(source, privacy: .public): \(place.title, privacy: .private)")
            case let .unknown(reason): log.info("This Mac's public address doesn't place it (\(String(describing: reason), privacy: .public)), from \(source, privacy: .public)")
            case .notLooked, .looking: break
            }
        }
        if settings.publicPlace != standing { settings.publicPlace = standing }
    }

    /// The addresses on the Mac's network interfaces that are up and running, loopback's left out.
    nonisolated static func interfaceAddresses() -> [PublicAddress.InterfaceAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [PublicAddress.InterfaceAddress] = []
        var next = list
        while let entry = next?.pointee {
            next = entry.ifa_next
            let flags = Int32(bitPattern: entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0, let socket = entry.ifa_addr else { continue }
            let bytes: [UInt8]
            switch Int32(socket.pointee.sa_family) {
            case AF_INET:
                bytes = socket.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } }
            case AF_INET6:
                bytes = socket.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) } }
            default:
                continue
            }
            guard let address = GuardDogKit.IPAddress(networkBytes: bytes) else { continue }
            found.append(PublicAddress.InterfaceAddress(interface: String(cString: entry.ifa_name), address: address))
        }
        return found
    }
}

/// One question for the router, through macOS's mDNSResponder: what's your address on the internet?
/// `DNSServiceNATPortMappingCreate` with no protocol, ports or lifetime asks for that alone and maps nothing.
/// mDNSResponder asks the router with PCP, NAT-PMP or UPnP, on the local network, and answers on the main queue; it
/// answers 0 when the router doesn't say, though a later answer can still bring the address. The question is open for
/// ten seconds at most.
@MainActor
private final class RouterQuestion {
    private var service: DNSServiceRef?
    private var timeout: Task<Void, Never>?
    private var answered: ((PublicAddress.RouterAnswer) -> Void)?

    static let wait: Duration = .seconds(10)

    init(answered: @escaping (PublicAddress.RouterAnswer) -> Void) {
        self.answered = answered
    }

    func ask() {
        var service: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = DNSServiceNATPortMappingCreate(&service, 0, 0, 0, 0, 0, 0, { _, _, _, error, address, _, _, _, _, context in
            guard let context else { return }
            let answer: PublicAddress.RouterAnswer = if error == kDNSServiceErr_NoError {
                PublicAddress.routerAnswer(networkOrder: address)
            } else if error == kDNSServiceErr_DoubleNAT {
                .behindAnother
            } else {
                .none
            }
            let question = Unmanaged<RouterQuestion>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { question.heard(answer) }
        }, context)
        guard error == kDNSServiceErr_NoError, let service else { return finish(.none) }
        self.service = service
        DNSServiceSetDispatchQueue(service, .main)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: RouterQuestion.wait)
            guard !Task.isCancelled else { return }
            self?.finish(.none)
        }
    }

    /// Closes the question: mDNSResponder says nothing more.
    func cancel() {
        timeout?.cancel()
        timeout = nil
        if let service { DNSServiceRefDeallocate(service) }
        service = nil
        answered = nil
    }

    /// An address or another router ends the question; nothing yet waits for the rest of the ten seconds.
    private func heard(_ answer: PublicAddress.RouterAnswer) {
        if answer != .none { finish(answer) }
    }

    private func finish(_ answer: PublicAddress.RouterAnswer) {
        let answered = answered
        cancel()
        answered?(answer)
    }
}

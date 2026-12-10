#if DEBUG
import AppKit
import GuardDogKit

extension SelfTest {
    /// Capture Traffic…: an app's new connections into a pcap file, through the sample filter's made-up bytes; macOS's
    /// own programs only with an administrator's say-so.
    static func checkCapture(_ app: AppModel, _ controller: MainWindowController) async {
        let captures = CaptureController.shared
        let monitor = app.monitor
        let connection = NSApp.mainMenu?.items.first { $0.submenu?.title == "Connection" }?.submenu
        let item = connection?.items.first { $0.title == CaptureController.title }
        check("Connection ▸ Capture Traffic… is in the menu bar", item?.target === captures
              && item?.action == #selector(CaptureController.captureSelectedApp(_:)))
        guard let safari = monitor.allApps.first(where: { $0.identity.displayName == "Safari" }) else {
            check("Safari is in the sample traffic, to capture", false)
            return
        }
        let sidebar = monitor.sidebar
        let selection = monitor.selection
        monitor.sidebar = .allConnections
        monitor.selection = .app(safari.id)
        check("Capture Traffic… is there for the app chosen", item.map(captures.validateMenuItem) == true)
        monitor.selection = nil
        check("…and not with nothing chosen", item.map(captures.validateMenuItem) == false)
        monitor.sidebar = sidebar
        monitor.selection = selection
        check("an app GuardDog can't tell can't be captured", !captures.canCapture(.unknown) && captures.canCapture(safari.identity))

        // One's own app: no administrator.
        let administrator = StandInAdministrator()
        let original = app.state.askAdministrator
        administrator.install(on: app.state)
        defer { app.state.askAdministrator = original }
        await app.state.lockNow()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GuardDog Capture \(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Safari Traffic.pcap")
        let session = captures.start(safari.identity, url: file, app: app)
        // The capture may hold what Safari sent unencrypted: no one else signed in to the Mac may read it.
        check("a capture's file is its owner's alone (0600) from the start", Self.permissions(file) == 0o600,
              Self.permissions(file).map { String($0, radix: 8) } ?? "no file")
        let panel = captures.panel(for: session.id)
        check("a capture shows its window, floating over the other windows", panel?.isVisible == true && panel?.level == .floating
              && panel?.identifier?.rawValue == "GuardDogCapture")
        let capturing = await waitFor(5) { session.state == .capturing }
        check("capturing one's own app starts without asking an administrator", capturing && administrator.asked.isEmpty,
              "\(session.state); asked: \(administrator.asked.joined(separator: " | "))")
        let seen = await waitFor(25) { session.connections >= 1 && session.bytes > 0 }
        check("Safari's new connections come into the file as they happen", seen, session.summary)
        // A web page's connection among them (the sample's video connection is UDP), looked for twice a second.
        var looked = Date.distantPast
        let request = Data("GET / HTTP/1.1".utf8)
        let web = await waitFor(45) {
            guard Date().timeIntervalSince(looked) >= 0.5 else { return false }
            looked = Date()
            return (try? Data(contentsOf: file))?.range(of: request) != nil
        }
        check("a new TCP connection's bytes are written as they come", web, session.summary)
        captures.stop(session.id)
        let finished = await waitFor(5) { session.state == .finished }
        check("Stop ends the file with the filter's last batch", finished, "\(session.state)")
        if let data = try? Data(contentsOf: file), let read = try? PcapFile.read(data) {
            check("the file is a pcap file of IP packets, as Wireshark opens it", read.linkType == PcapWriter.linkType && !read.packets.isEmpty)
            check("every packet's checksums are right", read.packets.allSatisfy { $0.hasValidIPChecksum && $0.hasValidChecksum })
            let text = String(decoding: read.packets.reduce(into: Data()) { $0 += $1.payload }, as: UTF8.self)
            check("the packets carry the bytes Safari sent and got", text.contains("GET / HTTP/1.1") && text.contains("HTTP/1.1 200 OK"))
            let tcp = read.packets.filter { $0.transport == .tcp }
            check("its TCP connections open with a handshake and close with FINs", tcp.first?.isSYN == true && tcp.contains(where: \.isFIN))
            // Each connection opens with one SYN from Safari's side (no ACK) or is a UDP one.
            let opened = read.packets.filter { $0.transport == .tcp && $0.isSYN && !$0.isACK }.count
            check("the window counts the connections the file has", opened <= session.connections && session.connections >= 1,
                  "\(opened) opened, \(session.connections) counted")
        } else {
            check("the capture's file reads back as pcap", false, file.path)
        }
        panel?.close()

        // macOS's own programs run as root: they take an administrator, and nothing is captured without one.
        guard let system = monitor.allApps.first(where: { $0.identity.isMacOSComponent && $0.identity.appPath == nil })?.identity else {
            check("the sample has a program of macOS's own, to capture", false)
            return
        }
        let systemFile = folder.appendingPathComponent("System Traffic.pcap")
        // Saved over a file anyone could read: the file is made again, owner-only, without what it had.
        FileManager.default.createFile(atPath: systemFile.path, contents: Data("an older file".utf8), attributes: [.posixPermissions: 0o644])
        let other = captures.start(system, url: systemFile, app: app)
        check("a capture saved over a file anyone could read makes it its owner's alone, and empty but for the header",
              Self.permissions(systemFile) == 0o600 && (try? Data(contentsOf: systemFile))?.range(of: Data("an older file".utf8)) == nil,
              Self.permissions(systemFile).map { String($0, radix: 8) } ?? "no file")
        let started = await waitFor(5) { other.state == .capturing }
        check("capturing macOS's own programs asks an administrator first, saying why", started && administrator.asked == [CapturePolicy.prompt],
              administrator.asked.joined(separator: " | "))
        // Closing its window stops it.
        captures.panel(for: other.id)?.close()
        let closed = await waitFor(5) { other.state == .finished }
        check("closing a capture's window stops it and finishes the file", closed && FileManager.default.fileExists(atPath: systemFile.path),
              "\(other.state)")

        await app.state.lockNow()
        administrator.closes = true
        let refusedFile = folder.appendingPathComponent("Refused Traffic.pcap")
        let refused = captures.start(system, url: refusedFile, app: app)
        let failed = await waitFor(5) { if case .failed = refused.state { true } else { false } }
        check("without an administrator nothing is captured, and no file is left", failed && !FileManager.default.fileExists(atPath: refusedFile.path),
              "\(refused.state)")
        captures.panel(for: refused.id)?.close()
    }

    /// A file's permissions (0o600), or nil when there's no file.
    private static func permissions(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.map(\.intValue)
    }
}
#endif

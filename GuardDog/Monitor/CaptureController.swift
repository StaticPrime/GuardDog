import AppKit
import GuardDogKit
import SwiftUI
import UniformTypeIdentifiers

/// Capture Traffic…: records the traffic of an app's new connections into a pcap file, which Wireshark and tcpdump open.
/// The Monitor's right-click menu and the Connection menu offer it for an app; a save panel asks where, then a small
/// floating window shows how it's going ("Capturing Safari’s traffic: 12 connections, 1.2 MB") until Stop.
///
/// The filter sends the bytes to this app alone, and they're written out as they come (`CaptureRecording`). Capturing
/// other people's programs, or macOS's own that run as root, asks for an administrator first (`CapturePolicy`).
///
/// The window has the look the alert has: the Monitor's deep blue whatever the Mac's look, white words, Stop (then
/// Close) as a white paw button and Show in Finder as a frosted pill.
@MainActor
final class CaptureController: NSObject, NSMenuItemValidation, NSWindowDelegate {
    static let shared = CaptureController()

    /// What Connection ▸ Capture Traffic… and the list's menu call it.
    static let title = "Capture Traffic…"

    private(set) var sessions: [UUID: CaptureSession] = [:]
    private var panels: [UUID: NSPanel] = [:]
    private weak var app: AppModel?
    /// Watches for the filter going away while captures run.
    private var watchdog: Timer?

    private var appModel: AppModel? { app ?? (NSApp.delegate as? AppDelegate)?.app }

    // MARK: Menus

    /// Connection ▸ Capture Traffic…: for the app chosen in the Monitor.
    @objc func captureSelectedApp(_ sender: Any?) {
        guard let app = appModel, let program = selectedProgram(app) else { return }
        capture(program, app: app)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(captureSelectedApp(_:)), let app = appModel else { return false }
        return selectedProgram(app).map(canCapture) ?? false
    }

    /// Whether a program's traffic can be captured now: GuardDog knows which program it is, and the filter runs.
    func canCapture(_ program: ProcessIdentity) -> Bool {
        guard !program.isUnknown, let app = appModel else { return false }
        return app.setup.state.isRunning && app.state.isLoaded
    }

    /// The app chosen in the Monitor's list (or one of its hosts).
    private func selectedProgram(_ app: AppModel) -> ProcessIdentity? {
        guard !app.monitor.sidebar.isRules, let key = app.monitor.selection?.app else { return nil }
        return app.monitor.identity(key)
    }

    // MARK: Starting and stopping

    /// Asks where to save the capture, then starts it.
    func capture(_ program: ProcessIdentity, app: AppModel? = nil) {
        guard let app = app ?? appModel else { return }
        let panel = NSSavePanel()
        panel.title = "Capture Traffic"
        panel.message = "GuardDog records the traffic of \(program.displayName)’s new connections into this file until you stop it. "
            + "Wireshark opens it."
        panel.prompt = "Capture"
        panel.nameFieldStringValue = Self.fileName(for: program, at: Date())
        panel.allowedContentTypes = [UTType(filenameExtension: "pcap") ?? .data]
        panel.canCreateDirectories = true
        let chosen: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.start(program, url: url, app: app)
        }
        if let window = app.mainWindow?.window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: chosen)
        } else {
            chosen(panel.runModal())
        }
    }

    /// "Safari Traffic 2026-12-09 at 14.05.12.pcap".
    static func fileName(for program: ProcessIdentity, at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = program.displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(name) Traffic \(formatter.string(from: date)).pcap"
    }

    /// Starts capturing `program` into `url`: the file first, then the window, then the filter (which asks an
    /// administrator first when the capture reaches beyond the person's own programs).
    @discardableResult
    func start(_ program: ProcessIdentity, via: ProcessIdentity? = nil, url: URL, app: AppModel) -> CaptureSession {
        self.app = app
        let target = CaptureTarget(program, via: via)
        let users = Set(app.monitor.flows(for: .app(program.key)).compactMap(\.facts.userID))
        let request = CaptureRequest(target: target, includesOthers: CapturePolicy.reachesOthers(program, users: users, person: getuid()))
        let session = CaptureSession(request: request, url: url)
        sessions[request.id] = session
        app.state.onCapture = { [weak self] batch in self?.take(batch) }
        show(session)
        guard session.open() else { return session }
        Task {
            do {
                try await app.state.perform(.startCapture(request))
                if session.state == .starting {
                    session.started()
                    startWatchdog()
                } else {
                    // Stopped while it started (the administrator dialog was open): the filter stops it too.
                    _ = try? await app.state.perform(.stopCapture(request.id))
                }
            } catch is AdminAuthorization.Canceled {
                session.failed("No administrator’s authorization was given, so nothing was captured.", removingFile: true)
            } catch {
                session.failed(error.localizedDescription, removingFile: true)
            }
        }
        return session
    }

    /// Stops a capture: the filter's last batch ends the file. When it doesn't come in a few seconds, the file is
    /// finished without it.
    func stop(_ id: UUID) {
        guard let session = sessions[id], session.state == .capturing || session.state == .starting else { return }
        session.stopping()
        let app = appModel
        Task {
            _ = try? await app?.state.perform(.stopCapture(id))
            try? await Task.sleep(for: .seconds(3))
            if session.state == .stopping { session.finish() }
        }
    }

    /// A batch from the filter, for whichever capture it's for.
    func take(_ batch: CaptureBatch) {
        sessions[batch.captureID]?.take(batch)
    }

    /// Every second while captures run: a filter that has gone sends no last batch, so its captures are finished here.
    private func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.watch() } }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func watch() {
        let running = sessions.values.filter { $0.state == .capturing }
        if let app = appModel, !(app.setup.state.isRunning && app.state.link != nil) {
            for session in running { session.failed("GuardDog’s network filter stopped. The file has what came before.", removingFile: false) }
        }
        if !sessions.values.contains(where: { $0.state == .capturing || $0.state == .stopping }) {
            watchdog?.invalidate()
            watchdog = nil
        }
    }

    // MARK: The window

    private func show(_ session: CaptureSession) {
        let view = CaptureView(session: session, stop: { [weak self] in self?.stop(session.id) },
                               close: { [weak self] in self?.panels[session.id]?.close() })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = .preferredContentSize
        let panel = KeyablePanel(contentViewController: host)
        panel.title = "Capture Traffic"
        panel.styleMask = [.titled, .closable, .nonactivatingPanel]
        panel.wearGlass()
        // Its title and close button on the deep blue, whatever the Mac's look.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.identifier = NSUserInterfaceItemIdentifier("GuardDogCapture")
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        if let screen = NSScreen.main?.visibleFrame {
            // Each capture's window a little below the last one's.
            let offset = CGFloat(panels.count) * 28
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16 - offset))
        }
        panels[session.id] = panel
        panel.orderFrontRegardless()
    }

    /// Closing a capture's window stops it.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSPanel, let id = panels.first(where: { $0.value === window })?.key else { return }
        stop(id)
        panels.removeValue(forKey: id)
        if let session = sessions[id], session.state != .stopping { sessions.removeValue(forKey: id) }
    }

    /// The window a capture shows in, for the self-test.
    func panel(for id: UUID) -> NSPanel? { panels[id] }
}

/// One capture: its file, and how it's going.
@Observable
@MainActor
final class CaptureSession {
    enum State: Equatable {
        /// Asking the filter (and maybe an administrator).
        case starting
        case capturing
        /// Stopped, waiting for the filter's last batch.
        case stopping
        case finished
        case failed(String)
    }

    let request: CaptureRequest
    let url: URL
    private(set) var state = State.starting
    private(set) var connections = 0
    private(set) var bytes: UInt64 = 0
    @ObservationIgnored private var recording: CaptureRecording
    @ObservationIgnored private var handle: FileHandle?

    init(request: CaptureRequest, url: URL) {
        self.request = request
        self.url = url
        recording = CaptureRecording(captureID: request.id)
    }

    var id: UUID { request.id }
    var target: CaptureTarget { request.target }

    /// "12 connections, 1.2 MB".
    var summary: String { CaptureText.summary(connections: connections, bytes: bytes) }

    /// Makes the file empty, for its owner alone (it may hold what the program sent unencrypted), and writes its header.
    func open() -> Bool {
        guard let handle = try? OwnerOnlyFile.create(atPath: url.path) else {
            state = .failed("\(url.lastPathComponent) can’t be written.")
            return false
        }
        self.handle = handle
        write(recording.header)
        return true
    }

    func started() {
        if state == .starting { state = .capturing }
    }

    func stopping() { state = .stopping }

    func take(_ batch: CaptureBatch) {
        guard state == .capturing || state == .stopping || state == .starting else { return }
        write(recording.take(batch))
        connections = recording.connectionCount
        bytes = recording.byteCount
        if recording.hasEnded { close(.finished) }
    }

    /// Ends the file without the filter's last batch.
    func finish() {
        write(recording.finish())
        close(.finished)
    }

    func failed(_ message: String, removingFile: Bool) {
        if removingFile {
            try? handle?.close()
            handle = nil
            try? FileManager.default.removeItem(at: url)
            state = .failed(message)
        } else {
            write(recording.finish())
            close(.failed(message))
        }
    }

    private func write(_ data: Data) {
        guard !data.isEmpty, let handle else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            try? handle.close()
            self.handle = nil
            state = .failed("\(url.lastPathComponent) couldn’t be written: \(error.localizedDescription)")
        }
    }

    private func close(_ state: State) {
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        if case .failed = self.state { return }
        self.state = state
    }
}

/// The capture's window: what's captured, how much so far, and Stop (then Show in Finder), on the Monitor's deep blue.
/// White words read at 7:1 or better on it, and the softer white at 5.8:1 (see `Backdrop`).
private struct CaptureView: View {
    let session: CaptureSession
    let stop: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                symbol
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(Theme.onBackdrop)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.gd(12).monospacedDigit()).foregroundStyle(Theme.onBackdropSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(session.url.lastPathComponent).font(.gd(11)).foregroundStyle(Theme.onBackdropSecondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(session.url.path)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 10) {
                Spacer()
                if session.state != .starting, !isFailedEarly {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.url]) }
                        .buttonStyle(PillButtonStyle(compact: true))
                        .accessibilityLabel("Show the capture file in Finder")
                }
                if isRunning {
                    Button("Stop") { stop() }
                        .buttonStyle(PawButtonStyle(symbol: "stop.fill", compact: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(session.state == .stopping)
                        .accessibilityLabel("Stop capturing \(session.target.name)’s traffic")
                } else {
                    Button("Close") { close() }
                        .buttonStyle(PawButtonStyle(compact: true))
                        .keyboardShortcut(.defaultAction)
                        .accessibilityLabel("Close this window")
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .background { CaptureBackdrop().ignoresSafeArea() }
        .onBackdrop()
    }

    private var isRunning: Bool { [.starting, .capturing, .stopping].contains(session.state) }

    /// A capture that failed before it began has no file to show.
    private var isFailedEarly: Bool {
        if case .failed = session.state { return !FileManager.default.fileExists(atPath: session.url.path) }
        return false
    }

    private var name: String { session.target.name }

    private var title: String {
        switch session.state {
        case .starting: "Starting to capture \(name)’s traffic…"
        case .capturing: "Capturing \(name)’s traffic"
        case .stopping: "Stopping…"
        case .finished: "Captured \(name)’s traffic"
        case .failed: "\(name)’s traffic couldn’t be captured"
        }
    }

    private var detail: String {
        if case let .failed(message) = session.state { return message }
        if session.state == .starting { return session.request.includesOthers ? "Other people’s programs and macOS’s own need an administrator." : " " }
        guard session.connections > 0 else { return "No new connections yet." }
        return session.summary.prefix(1).uppercased() + session.summary.dropFirst()
    }

    @ViewBuilder private var symbol: some View {
        switch session.state {
        case .starting, .capturing, .stopping:
            ZStack {
                Circle().fill(Theme.glow.opacity(0.22))
                Circle().fill(Theme.glow).frame(width: 12, height: 12)
                    .opacity(session.state == .capturing ? 1 : 0.45)
            }
        case .finished:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(Theme.onBackdropGood)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 24)).foregroundStyle(Theme.onBackdropCaution)
        }
    }
}

/// The capture window's ground: the Monitor's deep blue with a darker foot, as the alert's is, without its light.
private struct CaptureBackdrop: View {
    var body: some View {
        let colors = Backdrop.monitor.colors
        ZStack {
            LinearGradient(colors: [colors.top, colors.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            LinearGradient(colors: [.clear, .black.opacity(0.22)], startPoint: .center, endPoint: .bottom)
        }
    }
}

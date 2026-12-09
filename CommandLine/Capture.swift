import Foundation
import GuardDogKit

/// `guarddog capture`: records the traffic of a program's new connections into a pcap file, until Ctrl-C or for a time.
/// The filter sends the bytes to this command alone, and they're written out as made-up packets (`PcapWriter`) as they
/// come, so the file can be followed while it grows (`-` writes it to the output, for Wireshark to read live).
final class CaptureRun {
    private let filter: FilterClient
    private let command: GuardDogCommand.CaptureCommand
    private let target: CaptureTarget
    private let request: CaptureRequest
    private let output: FileHandle
    private var recording: CaptureRecording
    private var isStopping = false
    private var writeFailure: String?
    private var lastProgress = Date.distantPast
    /// Progress is shown on standard error only when it's a terminal.
    private let showsProgress = isatty(STDERR_FILENO) != 0
    private var signals: [DispatchSourceSignal] = []

    static func run(_ command: GuardDogCommand.CaptureCommand, _ filter: FilterClient) async throws {
        let (target, includesOthers) = try await CaptureLookup.target(for: command, filter)
        let output = try open(command.file)
        let run = CaptureRun(command: command, target: target, request: CaptureRequest(target: target, includesOthers: includesOthers),
                             output: output, filter: filter)
        do {
            try await run.start()
        } catch {
            try? output.close()
            if !command.writesToOutput { try? FileManager.default.removeItem(atPath: command.file) }
            throw error
        }
        try await run.record()
    }

    private init(command: GuardDogCommand.CaptureCommand, target: CaptureTarget, request: CaptureRequest, output: FileHandle,
                 filter: FilterClient) {
        self.command = command
        self.target = target
        self.request = request
        self.output = output
        self.filter = filter
        recording = CaptureRecording(captureID: request.id)
    }

    /// The file, made empty; or the output.
    private static func open(_ path: String) throws -> FileHandle {
        if path == "-" { return FileHandle.standardOutput }
        guard FileManager.default.createFile(atPath: path, contents: nil), let handle = FileHandle(forWritingAtPath: path) else {
            throw CommandLineError(.failure, "\(path) can’t be written.")
        }
        return handle
    }

    /// Writes the file's header and asks the filter to start: an administrator is asked first when the capture reaches
    /// beyond the person's own programs.
    private func start() async throws {
        write(recording.header)
        if let writeFailure { throw CommandLineError(.failure, writeFailure) }
        try await filter.perform(.startCapture(request))
        Console.note(CommandLineTool.captureStartText(target, file: command.file, duration: command.duration, includesOthers: request.includesOthers))
        // A closed pipe (Wireshark quitting) is a write that fails, not the end of the command.
        signal(SIGPIPE, SIG_IGN)
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.stop() } }
            source.resume()
            signals.append(source)
        }
        if let duration = command.duration {
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in MainActor.assumeIsolated { self?.stop() } }
        }
    }

    /// Writes each batch as it comes, until the filter says the capture ended.
    private func record() async throws {
        for await batch in filter.events {
            for case let .capture(capture) in batch where capture.captureID == request.id {
                write(recording.take(capture))
                progress()
            }
            if recording.hasEnded { break }
        }
        guard recording.hasEnded else {
            write(recording.finish())
            close()
            throw CommandLineError(.failure, "The connection to GuardDog’s network filter ended. \(destination) has what came before.")
        }
        try finished()
    }

    /// Ctrl-C, or the time is up: the filter is asked to stop, and its last batch ends the file. When it doesn't come, the
    /// file is finished without it.
    private func stop() {
        guard !isStopping else { return }
        isStopping = true
        Task { _ = try? await filter.send(.stopCapture(request.id)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.recording.hasEnded else { return }
                self.write(self.recording.finish())
                let status: Int32
                do {
                    try self.finished()
                    status = 0
                } catch {
                    status = Console.report(error)
                }
                exit(status)
            }
        }
    }

    private func finished() throws {
        close()
        if showsProgress { Console.noteInline("") }
        let summary = CommandLineTool.captureEndText(target, connections: recording.connectionCount, bytes: recording.byteCount,
                                                     file: command.file)
        if command.writesToOutput { Console.note(summary) } else { Console.out(summary) }
        if let writeFailure { throw CommandLineError(.failure, writeFailure) }
    }

    /// Where the pcap goes, in words.
    private var destination: String { command.writesToOutput ? "The output" : command.file }

    private func write(_ data: Data) {
        guard !data.isEmpty, writeFailure == nil else { return }
        do {
            try output.write(contentsOf: data)
        } catch {
            writeFailure = "\(destination) couldn’t be written: \(error.localizedDescription)"
            stop()
        }
    }

    private func close() {
        guard !command.writesToOutput else { return }
        try? output.synchronize()
        try? output.close()
    }

    /// "12 connections, 1.2 MB", on one line that changes, at most twice a second.
    private func progress() {
        guard showsProgress, Date().timeIntervalSince(lastProgress) >= 0.5 else { return }
        lastProgress = Date()
        Console.noteInline(recording.summary)
    }
}

/// Finds what `capture` is asked to record.
enum CaptureLookup {
    /// The program (and the process connecting for it, when given), and whether capturing it reaches beyond the
    /// person's own programs: asked for (`--all-users`), or it has been seen running as someone else, or it's one of
    /// macOS's own that run as root.
    static func target(for command: GuardDogCommand.CaptureCommand, _ filter: FilterClient) async throws -> (CaptureTarget, Bool) {
        var records: [FlowRecord] = []
        if case let .snapshot(found) = try await filter.send(.snapshot) { records = found }
        var identities = records.flatMap { [$0.facts.app] + ($0.facts.via.map { [$0] } ?? []) }
        let now = Date()
        let query = LogQuery(interval: DateInterval(start: now.addingTimeInterval(-CommandLineTool.recentSpan), end: now), limit: 5_000)
        if case let .log(connections) = try await filter.send(.log(query)) { identities += connections.map(\.app) }
        let program = try identity(command.program, among: identities)
        let via = try command.via.map { try identity($0, among: identities) }
        let target = CaptureTarget(program, via: via)
        let users = Set(records.filter { target.matches($0.facts) }.compactMap(\.facts.userID))
        return (target, command.allUsers || CapturePolicy.reachesOthers(program, users: users, person: getuid()))
    }

    /// A program by its path, or by the name GuardDog has seen it connect under; else an app in the folders apps are
    /// kept in, or a command on the PATH, by that name.
    static func identity(_ text: String, among identities: [ProcessIdentity]) throws -> ProcessIdentity {
        if text.contains("/") {
            let expanded = (text as NSString).expandingTildeInPath
            let absolute = expanded.hasPrefix("/") ? expanded : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(expanded)
            let path = (absolute as NSString).standardizingPath
            guard FileManager.default.fileExists(atPath: path) else { throw CommandLineError(.failure, "There’s no program at \(text).") }
            return CodeIdentityResolver.resolve(path: path)
        }
        if let seen = try CommandLineTool.captureProgram(named: text, among: identities) { return seen }
        if let path = installed(text) { return CodeIdentityResolver.resolve(path: path) }
        throw CommandLineError(.failure, "GuardDog hasn’t seen a program named “\(text)” connect lately, and there’s no app or command by that "
                               + "name. Give its path.")
    }

    /// "<name>.app" in the folders apps are kept in (apart from capitals, as the Finder has it), else a command named so
    /// on the PATH.
    static func installed(_ name: String) -> String? {
        let fileManager = FileManager.default
        let app = name.lowercased().hasSuffix(".app") ? name : name + ".app"
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
                       "/System/Volumes/Preboot/Cryptexes/App/System/Applications"]
        for folder in folders {
            guard let items = try? fileManager.contentsOfDirectory(atPath: folder),
                  let found = items.first(where: { $0.caseInsensitiveCompare(app) == .orderedSame }) else { continue }
            return (folder as NSString).appendingPathComponent(found)
        }
        for folder in (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":") {
            let path = (String(folder) as NSString).appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}

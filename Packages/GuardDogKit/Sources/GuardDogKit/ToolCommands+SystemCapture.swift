import Foundation

// Capturing an app's traffic into a pcap file from the command line, as the Monitor's Capture Traffic… does, and finding
// the program a person names (for `capture` and `about`).

extension ToolCommands {
    /// `capture`: records the traffic of a program's new connections into a pcap file, until Ctrl-C or for a time. The
    /// filter sends the bytes to this command alone, and they're written out as made-up packets (`CaptureRecording`) as
    /// they come, so the file can be followed while it grows (- writes it to the output, for Wireshark to read live).
    public struct SystemCapture: ToolCommand {
        public static let spec = CommandSpec(
            ["capture"], topic: .tools, summary: "Record an app’s traffic into a pcap file that Wireshark opens",
            discussion: "Records the traffic of the app’s new connections, those the rules let through from now on, into a pcap file "
                + "that Wireshark and tcpdump open, until Ctrl-C or for the time given, as the Monitor’s Capture Traffic… does. "
                + "Name the app as GuardDog shows it, by its bundle identifier or by its path, and a command by its name. With no "
                + "file, the capture goes in the current folder as “<app> Traffic <date> at <time>.pcap”; - writes it to the output, "
                + "for a program that reads it (not to a terminal).\n\n"
                + "Your own programs you can capture freely; other people’s, and macOS’s own, need an administrator (the lock’s "
                + "dialog, or sudo). Nothing is captured unless asked for: the bytes go only to guarddog, and the filter keeps none.",
            usage: "<app> [--file <path>|-] [<options>]",
            arguments: [.required("app", "The app or program: its name, bundle identifier or path"),
                        .optional("file", "Where to write it, as --file says (the older way to give it)")],
            options: [
                .value("file", "<path>", "Where to write the capture: a file, a folder, or - for the output",
                       default: "“<app> Traffic <date> at <time>.pcap” in the current folder"),
                .value("for", "<time>", "How long to capture: 30s, 10m, 1h, a day at most", default: "until Ctrl-C"),
                .value("via", "<process>", "Only what this process does for the app: its name or path"),
                .flag("all-users", "Other people’s programs too, when they run the app (asks for an administrator)"),
            ],
            examples: [CommandExample("guarddog capture Safari", "Capture Safari’s traffic until Ctrl-C, into a file named for it"),
                       CommandExample("guarddog capture Safari --file safari.pcap --for 10m", "Capture for ten minutes into safari.pcap"),
                       CommandExample("guarddog capture Terminal --via curl --for 30s", "Only what curl does for Terminal"),
                       CommandExample("guarddog capture Safari --file -", "Write it to the output, for “wireshark -k -i -” to read live")],
            follows: true,
            json: "a JSON object a line, each with \"event\", \"app\", \"file\", \"connections\" and \"bytes\": \"started\" (with "
                + "\"includesOthers\", and \"until\" when --for was given), \"progress\" as it goes, and \"finished\" at the end (with "
                + "\"complete\": false when it ended early). Not with --file -.")

        /// The app or program, as typed.
        public var app: String
        /// The file, a folder, or "-"; nil for a file named for the app in the current folder.
        public var file: String?
        public var via: String?
        public var duration: TimeInterval?
        public var allUsers: Bool

        public init(_ input: CommandInput) throws {
            app = (input.argument(0) ?? "").trimmingCharacters(in: .whitespaces)
            guard !app.isEmpty else { throw CommandLineError(.misuse, "Name the app: guarddog capture <app> [--file <path>].") }
            if let given = input.argument(1) {
                guard !input.has("file") else {
                    throw CommandLineError(.misuse, "Give the file once: after the app, or with --file, not both.")
                }
                file = given
            } else {
                file = input.string("file")
            }
            if file?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                throw CommandLineError(.misuse, "Give the file a name: guarddog capture \(app) --file <path>.")
            }
            via = input.string("via")?.trimmingCharacters(in: .whitespaces)
            if via?.isEmpty == true { throw CommandLineError(.misuse, "Name the process: --via <name or path>.") }
            duration = try input.duration("for", plainUnit: 1, longest: CommandLineTool.longestCapture)
            allUsers = input.has("all-users")
        }

        /// Whether the pcap goes to the output.
        var writesToOutput: Bool { file == "-" }

        /// "Safari Traffic 2026-12-09 at 14.05.12.pcap", as Capture Traffic… names it.
        static func defaultName(for program: ProcessIdentity, at date: Date, timeZone: TimeZone) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let name = program.displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            return "\(name) Traffic \(formatter.string(from: date)).pcap"
        }

        public func run(_ context: CommandContext) async throws {
            if writesToOutput {
                if context.output.isJSON {
                    throw CommandLineError(.misuse, "With --file -, the capture is the output, so there’s no room for --json: give a file, "
                                           + "or leave --json out.")
                }
                if context.environment.console.outputIsTerminal {
                    throw CommandLineError(.misuse, "A capture is pcap data, which a terminal can’t show: give a file (--file "
                                           + "\(Self.quoted(app)).pcap), or send it to a program that reads it, as "
                                           + "“guarddog capture \(Self.quoted(app)) --file - | wireshark -k -i -” does.")
                }
            }
            let filter = try await context.filter()
            let programs = try await SystemPrograms.gather(context, filter: filter)
            let program = try programs.one(app)
            let viaProgram = try via.map { try programs.one($0) }
            let target = CaptureTarget(program, via: viaProgram)
            let users = Set(programs.records.filter { target.matches($0.facts) }.compactMap(\.facts.userID))
            let includesOthers = allUsers || CapturePolicy.reachesOthers(program, users: users, person: context.environment.userID)
            let request = CaptureRequest(target: target, includesOthers: includesOthers)
            let path = writesToOutput ? "-" : SystemFiles.destination(file, name: Self.defaultName(for: program, at: context.now,
                                                                                                    timeZone: context.timeZone))
            let run = try SystemCaptureRun(context: context, filter: filter, request: request, path: path, duration: duration)
            try await run.start()
            try await run.record()
        }

        /// A name as typed on a command line: in quotes when it has spaces.
        static func quoted(_ name: String) -> String {
            name.contains(" ") ? "\"\(name)\"" : name
        }
    }
}

/// One capture, from its file's header to its summary.
private final class SystemCaptureRun {
    /// What the capture waits for, one at a time.
    private enum Message: Sendable {
        case events([FilterEvent])
        case interrupted
        case timeUp
        /// The filter's last batch didn't come in time after asking it to stop.
        case gaveUp
        case connectionEnded
    }

    /// What a following command writes with --json, a line at a time.
    private struct Line: Encodable {
        var event: String
        var app: String
        var file: String
        var connections: Int
        var bytes: UInt64
        var until: Date?
        var includesOthers: Bool?
        var complete: Bool?
    }

    private let context: CommandContext
    private let filter: FilterConnection
    private let request: CaptureRequest
    /// The file's path as given (or named), or "-" for the output.
    private let path: String
    private let duration: TimeInterval?
    private var handle: FileHandle?
    private var recording: CaptureRecording
    private var writeFailure: String?
    private var isStopping = false
    /// The latest time a chunk carried, so the connections the end closes close after it.
    private var latest: Date
    private var lastProgress: ContinuousClock.Instant?
    private var showsProgress: Bool
    private var progressShown = false

    /// How long to wait for the filter's last batch once it's asked to stop.
    static let lastBatchWait: Duration = .seconds(3)

    init(context: CommandContext, filter: FilterConnection, request: CaptureRequest, path: String, duration: TimeInterval?) throws {
        self.context = context
        self.filter = filter
        self.request = request
        self.path = path
        self.duration = duration
        recording = CaptureRecording(captureID: request.id)
        latest = context.now
        // Progress on standard error, a line that keeps changing, when a person is watching at a terminal.
        let console = context.environment.console
        showsProgress = !context.output.isJSON && console.errorIsTerminal
        if path != "-" {
            // The capture may hold what the programs sent unencrypted: no one else may read it (under sudo, it's given
            // to the person who ran sudo).
            let owner = OwnerOnlyFile.Owner.sudoer(userID: context.environment.userID, variables: context.environment.variables)
            guard let handle = try? OwnerOnlyFile.create(atPath: path, owner: owner) else {
                throw CommandLineError(.failure, "\(path) can’t be written.")
            }
            self.handle = handle
        }
    }

    private var writesToOutput: Bool { path == "-" }
    /// Where the pcap goes, in words.
    private var destination: String { writesToOutput ? "The output" : path }
    private var target: CaptureTarget { request.target }

    /// Writes the file's header, and asks the filter to start: an administrator is asked first when the capture reaches
    /// beyond the person's own programs. A capture that doesn't start leaves no file.
    func start() async throws {
        write(recording.header)
        do {
            if let writeFailure { throw CommandLineError(.failure, writeFailure) }
            // The filter sends a capture's batches to the client that asked for it, subscribed or not; the sample filter
            // sends to subscribers only, so guarddog subscribes too, as `traffic --follow` does (no one else gets them).
            try await filter.perform(.subscribe(true))
            try await filter.perform(.startCapture(request))
        } catch {
            close()
            if !writesToOutput { try? FileManager.default.removeItem(atPath: path) }
            throw error
        }
        let until = duration.map { context.now.addingTimeInterval($0) }
        if context.output.isJSON {
            line("started", until: until, includesOthers: request.includesOthers)
        } else {
            context.output.note(CommandLineTool.captureStartText(target, file: path, duration: duration, includesOthers: request.includesOthers))
        }
    }

    /// Writes each batch as it comes, until the capture ends: Ctrl-C, the time given running out, or the file failing,
    /// then the filter's last batch (or, when it doesn't come, a few seconds).
    func record() async throws {
        let (inbox, post) = AsyncStream.makeStream(of: Message.self)
        let events = filter.events
        let interrupts = context.environment.interrupts()
        let duration = duration
        var endedWithConnection = false
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await batch in events { post.yield(.events(batch)) }
                post.yield(.connectionEnded)
            }
            group.addTask {
                for await _ in interrupts { post.yield(.interrupted) }
            }
            if let duration {
                group.addTask {
                    try? await Task.sleep(for: .seconds(duration))
                    if !Task.isCancelled { post.yield(.timeUp) }
                }
            }
            for await message in inbox {
                switch message {
                case let .events(batch):
                    for case let .capture(capture) in batch where capture.captureID == request.id {
                        take(capture)
                    }
                    if writeFailure != nil, !isStopping { await stop(group: &group, post: post) }
                case .interrupted:
                    // Pressed again while stopping: finish now, without waiting for the filter's last batch.
                    if isStopping { finish() } else { await stop(group: &group, post: post) }
                case .timeUp:
                    await stop(group: &group, post: post)
                case .gaveUp:
                    finish()
                case .connectionEnded:
                    if !recording.hasEnded {
                        finish()
                        endedWithConnection = true
                    }
                }
                if recording.hasEnded { break }
            }
            group.cancelAll()
        }
        post.finish()
        close()
        if showsProgress, progressShown { context.environment.console.write("\r\u{1B}[K", toError: true) }
        let summary = CommandLineTool.captureEndText(target, connections: recording.connectionCount, bytes: recording.byteCount, file: path)
        if context.output.isJSON {
            line("finished", complete: !endedWithConnection && writeFailure == nil)
        } else if writesToOutput {
            context.output.note(summary)
        } else {
            context.output.text(summary)
        }
        if endedWithConnection {
            throw CommandLineError(.failure, "The connection to GuardDog’s network filter ended. \(destination) has what came before.")
        }
        if let writeFailure { throw CommandLineError(.failure, writeFailure) }
    }

    /// A batch from the filter, written out.
    private func take(_ batch: CaptureBatch) {
        if let newest = batch.chunks.map(\.time).max(), newest > latest { latest = newest }
        write(recording.take(batch, now: max(latest, context.now)))
        progress()
    }

    /// Asks the filter to stop; its last batch ends the file. When it doesn't come in a few seconds (or the filter says
    /// the capture isn't running), the file is finished without it.
    private func stop(group: inout TaskGroup<Void>, post: AsyncStream<Message>.Continuation) async {
        guard !isStopping else { return }
        isStopping = true
        do {
            _ = try await filter.send(.stopCapture(request.id))
        } catch {
            finish()
            return
        }
        let wait = Self.lastBatchWait
        group.addTask {
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { post.yield(.gaveUp) }
        }
    }

    /// Ends the file: the connections still open are closed in it.
    private func finish() {
        write(recording.finish(at: max(latest, context.now)))
    }

    private func write(_ data: Data) {
        guard !data.isEmpty, writeFailure == nil else { return }
        if writesToOutput {
            context.output.data(data)
            return
        }
        do {
            try handle?.write(contentsOf: data)
        } catch {
            writeFailure = "\(destination) couldn’t be written: \(error.localizedDescription)"
        }
    }

    private func close() {
        guard let handle else { return }
        try? handle.synchronize()
        try? handle.close()
        self.handle = nil
    }

    /// "12 connections, 1.2 MB", on one line that changes (or with --json, a line of JSON), at most twice a second.
    private func progress() {
        let now = ContinuousClock.now
        if let lastProgress, now - lastProgress < .milliseconds(500) { return }
        lastProgress = now
        if context.output.isJSON {
            line("progress")
        } else if showsProgress {
            progressShown = true
            context.environment.console.write("\r\u{1B}[K" + recording.summary, toError: true)
        }
    }

    private func line(_ event: String, until: Date? = nil, includesOthers: Bool? = nil, complete: Bool? = nil) {
        context.output.line(Line(event: event, app: target.name, file: path, connections: recording.connectionCount, bytes: recording.byteCount,
                                 until: until, includesOthers: includesOthers, complete: complete), "")
    }
}

/// The programs a person can name, for `capture` and `about`: those GuardDog has seen connecting (the filter's
/// connections now and lately, and its log of the last day), the apps installed, a program at a path, and a command on
/// the PATH.
struct SystemPrograms: Sendable {
    /// The connections open now and closed lately.
    var records: [FlowRecord] = []
    /// The programs of the last day's log.
    var logged: [ProcessIdentity] = []
    var installed: [ProcessIdentity] = []
    /// The folders commands are looked for in.
    var searchPath: [String] = []
    /// Why the filter couldn't be asked, when it couldn't.
    var filterProblem: String?

    /// What the filter knows (when `filter` is given), and what's installed. `bestEffort`: a filter that can't be reached
    /// leaves only what's installed, and says why in `filterProblem`.
    static func gather(_ context: CommandContext, filter: FilterConnection?, bestEffort: Bool = false) async throws -> SystemPrograms {
        var programs = SystemPrograms()
        programs.installed = context.environment.installedApps()
        programs.searchPath = (context.environment.variables["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        do {
            let connection: FilterConnection
            if let filter { connection = filter } else { connection = try await context.filter() }
            let filter = connection
            programs.records = try await filter.ask(.snapshot) { if case let .snapshot(records) = $0 { records } else { nil } }
            let now = context.now
            let query = LogQuery(interval: DateInterval(start: now.addingTimeInterval(-CommandLineTool.recentSpan), end: now), limit: 5_000)
            programs.logged = try await filter.ask(.log(query)) { if case let .log(connections) = $0 { connections.map(\.app) } else { nil } }
        } catch {
            guard bestEffort else { throw error }
            programs.filterProblem = (error as? CommandLineError)?.message ?? error.localizedDescription
        }
        return programs
    }

    /// The programs GuardDog has seen connecting: each connection's app, and the process that connected for it.
    var seen: [ProcessIdentity] {
        records.flatMap { [$0.facts.app] + ($0.facts.via.map { [$0] } ?? []) } + logged
    }

    /// The program a person named, for `capture`: by its path, or by the name GuardDog has seen it connect under; else
    /// an app installed, or a command on the PATH, by that name. More than one by the name is an error listing them.
    func one(_ text: String) throws -> ProcessIdentity {
        if text.contains("/") { return try Self.atPath(text) }
        if let found = try CommandLineTool.captureProgram(named: text, among: seen) { return found }
        for (found, many) in [(Self.identified(text, among: seen), "More than one program GuardDog has seen goes by"),
                              (Self.named(text, among: installed), "More than one app installed goes by")] {
            if found.count > 1 {
                let paths = found.map { $0.appPath ?? $0.path }.sorted()
                throw CommandLineError(.failure, "\(many) “\(text)”: \(CommandLineTool.list(paths)). Give the path of the one to capture.")
            }
            if let one = found.first { return one }
        }
        if let command = command(named: text) { return command }
        throw CommandLineError(.failure, "GuardDog hasn’t seen a program named “\(text)” connect lately, and there’s no app or command by that "
                               + "name. Give its path.")
    }

    /// The programs among `identities` a person named: by their names (as GuardDog shows them, or their executable's or
    /// app's file name), else by bundle identifier, signing identifier or path; each once.
    static func named(_ text: String, among identities: [ProcessIdentity]) -> [ProcessIdentity] {
        let byName = CaptureProgram.named(text, among: identities)
        return byName.isEmpty ? identified(text, among: identities) : byName
    }

    /// The programs among `identities` whose bundle identifier, signing identifier or path is the one typed.
    static func identified(_ text: String, among identities: [ProcessIdentity]) -> [ProcessIdentity] {
        var keys = Set<String>()
        return identities.filter { !$0.isUnknown && ToolLookup.app($0, matches: text) && keys.insert($0.key).inserted }
    }

    /// A program by its path ("~" for the home folder; relative to the current folder), its signature read from the disk.
    static func atPath(_ text: String) throws -> ProcessIdentity {
        let expanded = SystemFiles.expanded(text)
        let absolute = expanded.hasPrefix("/") ? expanded : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(expanded)
        let path = (absolute as NSString).standardizingPath
        guard FileManager.default.fileExists(atPath: path) else { throw CommandLineError(.failure, "There’s no program at \(text).") }
        // An app is checked quickly, as the apps installed are: enough to tell who signed it.
        return CodeIdentityResolver.resolve(path: path, quick: SystemFiles.isFolder(path))
    }

    /// A command named so on the PATH, its signature read from the disk.
    func command(named name: String) -> ProcessIdentity? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        for folder in searchPath where !folder.isEmpty {
            let path = (folder as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: path), !SystemFiles.isFolder(path) {
                return CodeIdentityResolver.resolve(path: path)
            }
        }
        return nil
    }
}

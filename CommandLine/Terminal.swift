import Foundation
import GuardDogKit

/// What the commands run with in a terminal: the real filter, console, preferences, clock and signals.
nonisolated enum Terminal {
    static func environment() -> ToolEnvironment {
        let executable = FilterClient.executablePath()
        let app = CommandLineTool.enclosingApp(ofExecutable: executable)
        return ToolEnvironment(console: TerminalConsole(),
                               connect: { try await FilterClient.connect() },
                               preferences: DefaultsPreferences.shared(),
                               now: { Date() },
                               timeZone: .current,
                               userID: getuid(),
                               version: version,
                               resources: app.map { URL(fileURLWithPath: $0).appendingPathComponent("Contents/Resources", isDirectory: true) },
                               variables: ProcessInfo.processInfo.environment,
                               installedApps: { InstalledApps.scan() },
                               runSystemLog: SystemLog.run,
                               interrupts: Interrupts.stream,
                               stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
    }

    /// "1.0.0 (3)", from the Info.plist built into the tool.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return short }
        return "\(short) (\(build))"
    }
}

/// Standard output, standard error and standard input.
nonisolated final class TerminalConsole: ToolConsole, @unchecked Sendable {
    let outputIsTerminal = isatty(STDOUT_FILENO) == 1
    let inputIsTerminal = isatty(STDIN_FILENO) == 1
    let errorIsTerminal = isatty(STDERR_FILENO) == 1

    var columns: Int {
        var size = winsize()
        if outputIsTerminal, ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 { return Int(size.ws_col) }
        if let columns = ProcessInfo.processInfo.environment["COLUMNS"].flatMap(Int.init), columns > 0 { return columns }
        return 80
    }

    func write(_ text: String, toError: Bool) {
        try? (toError ? FileHandle.standardError : FileHandle.standardOutput).write(contentsOf: Data(text.utf8))
    }

    func write(_ data: Data) {
        try? FileHandle.standardOutput.write(contentsOf: data)
    }

    func readLine() -> String? { Swift.readLine(strippingNewline: true) }

    func readInput() -> Data { FileHandle.standardInput.readDataToEndOfFile() }
}

/// Ctrl-C (and a polite request to stop), for the commands that follow along until then. Once a command asks, they
/// no longer stop guarddog at once: the command hears of them and stops in its own way (a capture writes what it has).
nonisolated enum Interrupts {
    static func stream() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let sources = SignalSources([SIGINT, SIGTERM]) { continuation.yield() }
            continuation.onTermination = { _ in sources.cancel() }
        }
    }

    /// The signals' sources, kept until the stream ends; the signals stop guarddog again after.
    private final class SignalSources: @unchecked Sendable {
        private var sources: [any DispatchSourceSignal] = []
        private let numbers: [Int32]

        init(_ numbers: [Int32], handler: @escaping @Sendable () -> Void) {
            self.numbers = numbers
            for number in numbers {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
                source.setEventHandler(handler: handler)
                source.resume()
                sources.append(source)
            }
        }

        func cancel() {
            DispatchQueue.main.async { [self] in
                for source in sources { source.cancel() }
                sources = []
                for number in numbers { signal(number, SIG_DFL) }
            }
        }
    }
}

/// `guarddog syslog`: GuardDog's messages, read with macOS's own log tool.
nonisolated enum SystemLog {
    static let tool = "/usr/bin/log"

    /// Becomes macOS's log tool, so its output, Ctrl-C and exit status are the command's. Returns only by throwing.
    static func run(_ arguments: [String]) throws {
        let argv = ([tool] + arguments).map { strdup($0) } + [nil]
        execv(tool, argv)
        let reason = String(cString: strerror(errno))
        throw CommandLineError(.failure, "macOS’s log tool couldn’t be run: \(reason).")
    }
}

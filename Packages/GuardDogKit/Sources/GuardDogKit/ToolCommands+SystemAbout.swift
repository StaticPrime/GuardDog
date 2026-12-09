import Foundation

// `guarddog about`: what GuardDog knows about a program or a server, from the notes inside it, as connection alerts and
// the Monitor's inspector show them, and from what it has seen. Nothing is looked up online.

extension ToolCommands {
    public struct SystemAbout: ToolCommand {
        public static let spec = CommandSpec(
            ["about"], topic: .monitor, summary: "Say what a program or a server is, from GuardDog’s own notes",
            discussion: "For a program: what it is, for about 170 of macOS’s own programs, services and tools, and who signed it, its "
                + "identifier and its path, from the apps installed and the programs GuardDog has seen connecting. For a server: what "
                + "it is and what denying it may break, for over 350 well-known servers and services. These are the notes connection "
                + "alerts and the Monitor’s inspector show. They’re inside GuardDog, so nothing is looked up online, and a note on one "
                + "of macOS’s programs is only for the program Apple signed.",
            arguments: [.variadic("name", "A program (its name, bundle identifier or path) or a server’s name")],
            examples: [CommandExample("guarddog about mDNSResponder", "What is mDNSResponder?"),
                       CommandExample("guarddog about gateway.icloud.com", "What is this server, and what does denying it break?"),
                       CommandExample("guarddog about /usr/libexec/nsurlsessiond", "A program by its path"),
                       CommandExample("guarddog about WebKit Networking --json", "As JSON")],
            json: "{\"query\": \"…\", \"programs\": [{\"name\", \"note\", \"signer\", \"signedBy\", \"teamID\", \"signingID\", \"bundleID\", "
                + "\"codeID\", \"kind\", \"path\", \"key\", \"source\", \"lately\": {\"connections\", \"open\"}}], \"server\": {\"host\", "
                + "\"about\", \"ifDenied\", \"isAddress\", \"lately\": [{\"app\", \"connections\"}]}}; what isn’t known is left out, and "
                + "\"server\" when the name isn’t a server’s.")

        /// The words given, as one name: "WebKit Networking".
        public var query: String

        public init(_ input: CommandInput) throws {
            query = input.arguments.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { throw CommandLineError(.misuse, "Say which program or server: guarddog about <name>.") }
        }

        /// A program, as `about` describes it.
        struct Program: Encodable {
            /// How GuardDog knows it: "connections" (seen connecting), "installed", "disk" (a path, or a command on the
            /// PATH) or "notes" (GuardDog's notes alone).
            var source: String
            var name: String
            var note: String?
            var signer: String?
            var signedBy: String?
            var teamID: String?
            var signingID: String?
            var bundleID: String?
            var codeID: String?
            var kind: String?
            var path: String?
            /// Its key in rules.
            var key: String?
            var lately: Lately?

            struct Lately: Encodable {
                var connections: Int
                var open: Int
            }
        }

        struct Server: Encodable {
            var host: String
            var about: String?
            var ifDenied: String?
            var isAddress: Bool
            var lately: [Visit]

            struct Visit: Encodable {
                var app: String
                var connections: Int
            }
        }

        struct Report: Encodable {
            var query: String
            var programs: [Program]
            var server: Server?
        }

        public func run(_ context: CommandContext) async throws {
            // A web address: its server.
            var text = query
            if text.contains("://"), let host = URL(string: text)?.host(), !host.isEmpty { text = host }
            let isAddress = IPAddress(text) != nil
            let host = isAddress ? nil : Self.hostName(text)
            // What the filter knows, if it can be asked: a note doesn't need it.
            let known = try await SystemPrograms.gather(context, filter: nil, bestEffort: true)
            let programs = isAddress ? [] : try Self.programs(text, known: known)
            var server: Server?
            if isAddress {
                server = Server(host: text, isAddress: true, lately: Self.visits(to: text, in: known.records, address: true))
            } else if let host {
                let note = ServerNotes.note(for: host)
                let visits = Self.visits(to: host, in: known.records, address: false)
                if note != nil || !visits.isEmpty || programs.isEmpty {
                    server = Server(host: host, about: note?.about, ifDenied: note?.ifDenied, isAddress: false, lately: visits)
                }
            }
            guard !programs.isEmpty || server != nil else {
                var message = "GuardDog knows nothing about “\(query)”: it hasn’t seen a program by that name connect lately, and it isn’t "
                    + "an app, a command, or one of macOS’s programs GuardDog has a note on. Give a program’s path, or a server’s name "
                    + "such as example.com."
                if let problem = known.filterProblem { message += " (GuardDog’s network filter couldn’t be asked what it has seen: \(problem))" }
                throw CommandLineError(.failure, message)
            }
            let report = Report(query: query, programs: programs, server: server)
            context.output.show(report, Self.text(report, width: SystemText.width(context), style: context.output.style))
        }

        /// The name of a server, when the text reads as one: letters, digits and hyphens in labels between dots.
        static func hostName(_ text: String) -> String? {
            let name = HostName.normalized(text)
            let labels = name.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.count >= 2, labels.allSatisfy({ label in
                !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            }) else { return nil }
            return name
        }

        // MARK: Programs

        /// The programs a person named: at a path; else those GuardDog has seen and the apps installed, then a command on
        /// the PATH; and those GuardDog has a note on by that name, when they aren't among them.
        static func programs(_ text: String, known: SystemPrograms) throws -> [Program] {
            if text.contains("/") {
                let identity = try SystemPrograms.atPath(text)
                return [describe(identity, source: "disk", records: known.records)]
            }
            var found: [Program] = []
            var keys = Set<String>()
            func add(_ identities: [ProcessIdentity], source: String) {
                for identity in identities where keys.insert(identity.key).inserted {
                    found.append(describe(identity, source: source, records: known.records))
                }
            }
            add(SystemPrograms.named(text, among: known.seen), source: "connections")
            add(SystemPrograms.named(text, among: known.installed), source: "installed")
            if found.isEmpty, let command = known.command(named: text) { add([command], source: "disk") }
            // GuardDog's notes by name, for the programs not found: at their path when they're there, else as the notes
            // say them.
            for entry in noted(text) {
                if let path = entry.path, found.contains(where: { $0.path == path }) { continue }
                if let signingID = entry.signingID, found.contains(where: { $0.signingID == signingID }) { continue }
                if let path = entry.path, SystemFiles.isFile(path) {
                    add([CodeIdentityResolver.resolve(path: path)], source: "disk")
                } else {
                    found.append(Program(source: "notes", name: entry.name, note: entry.note, signingID: entry.signingID, path: entry.path))
                }
            }
            return found
        }

        /// A program GuardDog knows, as the inspector shows it.
        static func describe(_ identity: ProcessIdentity, source: String, records: [FlowRecord]) -> Program {
            let matching = records.filter { $0.facts.app.key == identity.key || $0.facts.via?.key == identity.key }
            let lately = matching.isEmpty ? nil : Program.Lately(connections: matching.count, open: matching.filter { $0.closed == nil }.count)
            return Program(source: source, name: identity.displayName, note: ProcessNotes.note(for: identity), signer: identity.signer.rawValue,
                           signedBy: SystemText.signedBy(identity.signer), teamID: identity.teamID, signingID: identity.signingID,
                           bundleID: identity.bundleID, codeID: identity.isUnknown ? nil : identity.codeID, kind: identity.extensionKind?.rawValue,
                           path: identity.path.isEmpty ? nil : identity.path, key: identity.key, lately: lately)
        }

        /// A note in GuardDog's tables, for a program known by its path or the identifier Apple signs it with.
        struct NotedProgram {
            var name: String
            var path: String?
            var signingID: String?
            var note: String
        }

        /// The programs GuardDog has a note on that are called so: by path, by the program's file name, or by its
        /// identifier, the name made from it ("WebKit Networking") or its last part ("cloudd"); apart from capitals.
        static func noted(_ text: String) -> [NotedProgram] {
            let same = { (candidate: String) in candidate.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            var found: [NotedProgram] = []
            for (path, note) in ProcessNotes.byPath where same(path) || same((path as NSString).lastPathComponent) {
                found.append(NotedProgram(name: (path as NSString).lastPathComponent, path: path, note: note))
            }
            let identified = ProcessNotes.bySigningID.map { ($0.key, $0.value) } + ProcessNotes.byAppStoreApp.map { ($0.key, $0.value.note) }
            for (signingID, note) in identified {
                let readable = ProcessIdentity.readableName(signingID)
                let last = signingID.split(separator: ".").last.map(String.init) ?? signingID
                if same(signingID) || same(readable) || same(last) {
                    found.append(NotedProgram(name: readable == signingID ? last : readable, signingID: signingID, note: note))
                }
            }
            return found
        }

        // MARK: Servers

        /// The apps that connected to a server lately (or to the names under it), the busiest first.
        static func visits(to host: String, in records: [FlowRecord], address: Bool) -> [Server.Visit] {
            var counts: [String: Int] = [:]
            for record in records {
                let facts = record.facts
                let matches: Bool
                if address {
                    matches = facts.remote?.address == host
                } else if let name = facts.remoteHostname.map(HostName.normalized) {
                    matches = name == host || name.hasSuffix("." + host)
                } else {
                    matches = false
                }
                if matches { counts[CommandLineTool.appName(facts.app), default: 0] += 1 }
            }
            return counts.map { Server.Visit(app: $0.key, connections: $0.value) }
                .sorted { ($1.connections, $0.app) < ($0.connections, $1.app) }
        }

        // MARK: Text

        static func text(_ report: Report, width: Int?, style: TextStyle) -> String {
            var blocks: [String] = []
            for program in report.programs {
                var rows: [(String, String)] = []
                if let note = program.note {
                    rows.append(("What it is", note))
                } else if program.signer == SignerKind.apple.rawValue {
                    rows.append(("What it is", "GuardDog has no note on this one of Apple’s programs."))
                }
                if program.source == "notes" {
                    if let path = program.path {
                        rows.append(("Path", path))
                        rows.append(("Note for", "The program Apple signs at this path, which isn’t on this Mac."))
                    } else if let signingID = program.signingID {
                        rows.append(("Identifier", signingID))
                        rows.append(("Note for", "The program Apple signs with this identifier. GuardDog hasn’t seen it connect lately."))
                    }
                } else {
                    if let signedBy = program.signedBy { rows.append(("Signed by", signedBy)) }
                    if let team = program.teamID { rows.append(("Team", team)) }
                    if let signingID = program.signingID { rows.append(("Identifier", signingID)) }
                    if let bundleID = program.bundleID, bundleID != program.signingID { rows.append(("Bundle ID", bundleID)) }
                    if let codeID = program.codeID, codeID != program.path { rows.append(("Code ID", codeID)) }
                    if let kind = program.kind.flatMap(ExtensionKind.init(rawValue:)) { rows.append(("Kind", kind.title)) }
                    rows.append(("Path", program.path ?? "Not known"))
                    if let lately = program.lately {
                        let open = lately.open > 0 ? ", \(CommandLineTool.number(lately.open)) open now" : ""
                        rows.append(("Lately", CommandLineTool.count(lately.connections, "connection") + open))
                    }
                }
                blocks.append(style.bold(program.name) + "\n" + SystemText.rows(rows, width: width, style: style))
            }
            if let server = report.server {
                var rows: [(String, String)] = []
                if let about = server.about {
                    rows.append(("The server", about))
                    if let ifDenied = server.ifDenied { rows.append(("If denied", ifDenied)) }
                } else if server.isAddress {
                    rows.append(("The server", "GuardDog’s notes are about servers by name, not by address."))
                } else {
                    rows.append(("The server", "GuardDog has no note on it. Its notes cover over 350 well-known servers and services."))
                }
                if !server.lately.isEmpty {
                    let shown = server.lately.prefix(5).map { "\($0.app) (\(CommandLineTool.count($0.connections, "connection")))" }
                    let more = server.lately.count > 5 ? " and \(server.lately.count - 5) more" : ""
                    rows.append(("Lately", shown.joined(separator: ", ") + more))
                }
                blocks.append(style.bold(server.host) + "\n" + SystemText.rows(rows, width: width, style: style))
            }
            return blocks.joined(separator: "\n\n")
        }
    }
}

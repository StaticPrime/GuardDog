import Foundation

// How the JSON files other firewalls for the Mac write (rule groups, .lsrules, and backups, .lsbackup) name the programs
// and addresses of their rules, read into GuardDog's: shared by the rule-file reader and the backup reader.

/// A program as a rule file names it.
enum SharedProcessName: Equatable {
    /// "any".
    case any
    /// "appGroup.macOS": the parts of macOS that work in the background.
    case macOSServices
    /// One program: known by its signature ("identifier.TEAMID/com.example.app", "identifier.APPLE/com.apple.configd"),
    /// or by where it is ("/Applications/Example.app/Contents/MacOS/Example", "path.opt/homebrew/Cellar/wget/*/bin/wget"
    /// for one a package manager keeps, an app in the Simulator: "iOSSimulator.Example.app/Example").
    case program(ProcessIdentity, checksIdentity: Bool)

    /// The program `text` names. `home`: the home folder an app in the Simulator is installed under; nil when there's
    /// none to say. A failure says why the text names nothing GuardDog can match.
    static func parse(_ text: String, home: String?) -> Result<SharedProcessName, SharedNameError> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.lowercased() == "any" { return .success(.any) }
        if let rest = text.dropPrefix("identifier.") {
            // "TEAMID/signing identifier": Apple's own programs have APPLE for a team.
            guard let slash = rest.firstIndex(of: "/") else { return .failure(SharedNameError("“\(text)” doesn’t say who signed it")) }
            let team = String(rest[..<slash]).trimmingCharacters(in: .whitespaces)
            let signingID = String(rest[rest.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            guard !team.isEmpty, !signingID.isEmpty else { return .failure(SharedNameError("“\(text)” doesn’t say who signed it")) }
            let isApple = team.uppercased() == "APPLE"
            return .success(.program(ProcessIdentity(signingID: signingID, teamID: isApple ? nil : team, signer: isApple ? .apple : .developerID,
                                                     path: "", cdhash: nil), checksIdentity: true))
        }
        if let rest = text.dropPrefix("path.") {
            return program(atPath: "/" + rest.drop { $0 == "/" }, named: text)
        }
        if let rest = text.dropPrefix("iOSSimulator.") {
            // "Example.app/Example": the app's own program, wherever the Simulator installed it.
            let parts = rest.split(separator: "/", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[0].hasSuffix(".app") else {
                return .failure(SharedNameError("“\(text)” isn’t an app in the Simulator GuardDog can find"))
            }
            guard let home else { return .failure(SharedNameError("there’s no home folder to find the Simulator’s apps in")) }
            let path = home + "/Library/Developer/CoreSimulator/Devices/*/data/Containers/Bundle/Application/*/" + parts.joined(separator: "/")
            return .success(.program(ProcessIdentity(signingID: nil, teamID: nil, signer: .adHoc, path: path, cdhash: nil), checksIdentity: false))
        }
        if let rest = text.dropPrefix("appGroup.") {
            if rest.lowercased() == "macos" { return .success(.macOSServices) }
            return .failure(SharedNameError("“\(rest)” is a group of programs GuardDog doesn’t have"))
        }
        if text.hasPrefix("/") { return program(atPath: text, named: text) }
        if text.hasPrefix("~/"), let home { return program(atPath: home + text.dropFirst(), named: text) }
        return .failure(SharedNameError("“\(text)” isn’t a path, a signature or “any”"))
    }

    /// A program known by its path. A path with * in it is matched only where a package manager or the Simulator keeps
    /// each version in a folder of its own (`ProcessIdentity.stablePath`): the * stands for the version there.
    private static func program(atPath path: String, named text: String) -> Result<SharedProcessName, SharedNameError> {
        if path.contains("*") {
            guard let stable = ProcessIdentity.stablePath(for: path),
                  !stable.contains("*") || ProcessIdentity.stablePath(for: stable) == stable else {
                return .failure(SharedNameError("its path “\(path)” has a * GuardDog can’t match"))
            }
        }
        return .success(.program(RuleFile.pathIdentity(path), checksIdentity: false))
    }

    /// The program's name, for saying which rule was left out: "Safari", "configd", "any process".
    static func shortName(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.lowercased() == "any" { return "any process" }
        if let rest = text.dropPrefix("identifier."), let slash = rest.firstIndex(of: "/") {
            return ProcessIdentity.readableName(String(rest[rest.index(after: slash)...]))
        }
        if let rest = text.dropPrefix("appGroup.") { return rest.lowercased() == "macos" ? "macOS services" : String(rest) }
        let path = text.dropPrefix("path.").map { "/" + $0 } ?? text.dropPrefix("iOSSimulator.").map { "/" + $0 } ?? text
        if let app = ProcessIdentity.outermostApp(forExecutable: path) {
            let name = (app as NSString).lastPathComponent
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? text : name
    }

    /// The process match a rule's process and the process it connects through make, or why they make none.
    /// `anySigned`: a rule for any process holds only for programs whose signature proves who made them.
    static func match(process: SharedProcessName, via: SharedProcessName?, anySigned: Bool = false) -> Result<ProcessMatch, SharedNameError> {
        let via = via == .any ? nil : via
        switch process {
        case .any:
            guard via == nil else { return .failure(SharedNameError("“any process via” a process isn’t a rule GuardDog has")) }
            return .success(anySigned ? .anySigned : .any)
        case .macOSServices:
            guard via == nil else { return .failure(SharedNameError("“macOS services via” a process isn’t a rule GuardDog has")) }
            return .success(.macOSServices)
        case let .program(identity, checks):
            switch via {
            case nil:
                return .success(.program(ProgramMatch(identity: identity, checksIdentity: checks)))
            case let .program(viaIdentity, viaChecks)?:
                return .success(.program(ProgramMatch(identity: identity, via: viaIdentity, checksIdentity: checks,
                                                      viaChecksIdentity: viaChecks == checks ? nil : viaChecks)))
            case .macOSServices?, .any?:
                return .failure(SharedNameError("a process can’t connect “via” macOS services in GuardDog’s rules"))
            }
        }
    }

    /// A home folder, by user ID, as this Mac's accounts have it (not a sandbox's own).
    static func home(of userID: UInt32) -> String? {
        guard let entry = getpwuid(userID), let directory = entry.pointee.pw_dir else { return nil }
        let home = String(cString: directory)
        return home.isEmpty ? nil : home
    }
}

/// Why a name in a rule file means nothing GuardDog can match.
struct SharedNameError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Addresses as other firewalls' files write them, read as GuardDog's rules and blocklists write them.
enum SharedAddresses {
    /// "203.0.113.7", "203.0.113.0/24", "203.0.113.1-203.0.113.9", and the shorthand "203.0.*.*" (a network), as an
    /// address list entry; a range that is a whole network is written as one ("1.10.16.0-1.10.31.255" is "1.10.16.0/20"),
    /// as the lists themselves write networks. Nil for anything else.
    static func entry(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.contains("*") {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, let firstStar = parts.firstIndex(of: "*"), firstStar > 0,
                  parts[firstStar...].allSatisfy({ $0 == "*" }), parts[..<firstStar].allSatisfy({ UInt8($0) != nil }) else { return nil }
            let fixed = parts[..<firstStar].map(String.init)
            let network = (fixed + Array(repeating: "0", count: 4 - fixed.count)).joined(separator: ".") + "/\(fixed.count * 8)"
            return AddressPattern(network) == nil ? nil : network
        }
        guard let pattern = AddressPattern(text) else { return nil }
        if case let .range(low, high) = pattern, text.contains("-"), let network = network(low, high) { return network }
        return text
    }

    /// "1.10.16.0/20" for the range from 1.10.16.0 to 1.10.31.255; nil when the range isn't one network.
    static func network(_ low: IPAddress, _ high: IPAddress) -> String? {
        let bitCount = low.bytes.count * 8
        for bits in 0...bitCount where low.masked(bits, filling: 0) == low && low.masked(bits, filling: 0xFF) == high {
            return "\(low)/\(bits)"
        }
        return nil
    }
}

/// Addresses lists are subscribed at, compared as the same list: GitHub's mirrors of a file are one file whatever the
/// branch, so a list subscribed through one mirror is the catalog's own list through another.
enum SubscriptionAddress {
    static func canonical(_ url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        var parts = url.path.split(separator: "/").map(String.init)
        switch host {
        case "raw.githubusercontent.com" where parts.count >= 4:
            // /user/repo/branch/path…
            return "github:\(parts[0].lowercased())/\(parts[1].lowercased())/" + parts[3...].joined(separator: "/")
        case "github.com" where parts.count >= 5 && (parts[2] == "raw" || parts[2] == "blob"):
            // /user/repo/raw/branch/path…
            return "github:\(parts[0].lowercased())/\(parts[1].lowercased())/" + parts[4...].joined(separator: "/")
        case "cdn.jsdelivr.net" where parts.count >= 4 && parts[0] == "gh":
            // /gh/user/repo@branch/path…
            parts.removeFirst()
            let repo = parts[1].split(separator: "@").first.map(String.init) ?? parts[1]
            return "github:\(parts[0].lowercased())/\(repo.lowercased())/" + parts[2...].joined(separator: "/")
        default:
            let query = url.query.map { "?" + $0 } ?? ""
            return host + url.path + query
        }
    }
}

extension String {
    /// The rest of the text after `prefix`, apart from capitals; nil when it doesn't start with it.
    func dropPrefix(_ prefix: String) -> Substring? {
        guard count >= prefix.count, self.prefix(prefix.count).lowercased() == prefix.lowercased() else { return nil }
        return dropFirst(prefix.count)
    }
}

import Foundation

// `guarddog`, GuardDog's command-line tool: what it's asked (its arguments, read here into a `GuardDogCommand`) and what
// it says (the filter's answers, written out here as text and CSV). Nothing here talks to the filter, so all of it can
// be tested; the tool itself (CommandLine/ in the Xcode project) sends the requests and prints what these make of the
// answers.

/// What `guarddog` is asked to do.
public enum GuardDogCommand: Equatable, Sendable {
    case help
    case version
    /// The filter's version, how long it has run, what it has seen, and how it's set.
    case status
    /// Shows the mode (nil) or sets it.
    case mode(FilterMode?)
    /// Shows whether the rules apply (nil) or switches them.
    case filter(SwitchChange?)
    case profile(ProfileChoice)
    case rules(RulesAction)
    /// The connections of the last day, or each new one as it starts.
    case log(follow: Bool)
    /// The hosts that had connections or traffic in a time, as CSV.
    case traffic(DateInterval)
    /// Saves a backup to a file.
    case backup(String)
    /// Puts the backup in a file in place.
    case restore(String)
    /// How the DNS proxy is doing, or its latest lookups.
    case dns(log: Bool)
    /// Lists every setting, shows some, changes one, or puts some back as they start.
    case settings(SettingsAction)
    /// Lists the rule groups, or turns one on or off.
    case groups(LibraryAction)
    /// Lists the blocklists, turns one on or off, or downloads them now.
    case blocklists(LibraryAction)
    /// The connections waiting for an answer, numbered.
    case alerts
    /// Answers one of them.
    case answer(AlertChoice)
    /// GuardDog's messages in macOS's log.
    case syslog(SystemLogRequest)
    /// Each connection as it closes (or is denied), as CSV.
    case trafficFollow
    /// Records a program's traffic into a pcap file.
    case capture(CaptureCommand)

    public enum SwitchChange: Equatable, Sendable {
        case on, off
        case offFor(minutes: Int)
    }

    public enum ProfileChoice: Equatable, Sendable {
        /// Says which profile is on.
        case show
        case list
        /// Turns every profile off.
        case allOff
        /// Turns on the profile with this name.
        case activate(String)
    }

    public enum RulesAction: Equatable, Sendable {
        case list
        /// To a file, or to standard output (nil).
        case export(String?)
        case `import`(String)
        /// Gives the apps installed since rules in the groups for the apps on the Mac: in the kinds named (their groups
        /// made when missing), or with none named, in each of the two groups there is.
        case updateAppGroups([InstalledApps.Kind])
    }

    public enum SettingsAction: Equatable, Sendable {
        /// Every setting.
        case list
        /// The settings these keys name.
        case get([String])
        /// Changes one: its key and the value typed.
        case set(String, String)
        /// Puts these back as they start.
        case reset([String])
    }

    /// For rule groups and blocklists.
    public enum LibraryAction: Equatable, Sendable {
        case list
        /// Turns the one with this name on (true) or off.
        case setEnabled(String, Bool)
        /// Downloads these (by name) now; every one, subscribed rule groups too, when none is named.
        case update([String])
    }

    /// An answer to an alert, as `answer` is given it. What isn't given is chosen as Settings ▸ Alerts has an alert start.
    public struct AlertChoice: Equatable, Sendable {
        /// What covers the answer: any server, the server's domain, or the server itself.
        public enum Scope: String, Equatable, Sendable {
            case any, domain, host
        }

        /// The alert's number, as `alerts` lists it.
        public var number: Int
        /// Allow or Deny.
        public var action: RuleAction
        public var lifetime: AlertLifetime?
        public var scope: Scope?
        /// Only the connection's protocol and port (`--port`); nil for as Settings has it.
        public var onlyPort: Bool?

        public init(number: Int, action: RuleAction, lifetime: AlertLifetime? = nil, scope: Scope? = nil, onlyPort: Bool? = nil) {
            self.number = number
            self.action = action
            self.lifetime = lifetime
            self.scope = scope
            self.onlyPort = onlyPort
        }
    }

    /// What `syslog` shows: the messages of a past while (`--last 10m`), or new ones as they come (`--stream`).
    public struct SystemLogRequest: Equatable, Sendable {
        public var stream: Bool
        /// How far back: "10m", "1h", "1d".
        public var last: String

        public init(stream: Bool = false, last: String = CommandLineTool.systemLogSpan) {
            self.stream = stream
            self.last = last
        }
    }

    /// What `capture` records, and where to.
    public struct CaptureCommand: Equatable, Sendable {
        /// The app or program: its name, or its path.
        public var program: String
        /// Only the connections this process (a name or a path) makes for it.
        public var via: String?
        /// How long to capture for; nil until Ctrl-C.
        public var duration: TimeInterval?
        /// Other people's programs' connections too (asks for an administrator).
        public var allUsers: Bool
        /// The pcap file, or "-" for the output.
        public var file: String

        public init(program: String, via: String? = nil, duration: TimeInterval? = nil, allUsers: Bool = false, file: String) {
            self.program = program
            self.via = via
            self.duration = duration
            self.allUsers = allUsers
            self.file = file
        }

        /// Whether the pcap goes to the output.
        public var writesToOutput: Bool { file == "-" }
    }
}

/// Why `guarddog` stopped, with the exit status it stops with.
public struct CommandLineError: Error, Equatable, LocalizedError {
    public enum Kind: Equatable, Sendable {
        /// It didn't work: the filter couldn't be reached, or turned the request down for a reason of its own.
        case failure
        /// It isn't allowed: the command is turned off, or no administrator said yes.
        case notAllowed
        /// The command was given wrongly.
        case misuse
    }

    public var kind: Kind
    public var message: String
    /// Whether the usage is shown after the message.
    public var showsUsage: Bool

    public init(_ kind: Kind, _ message: String, showsUsage: Bool = false) {
        self.kind = kind
        self.message = message
        self.showsUsage = showsUsage
    }

    /// 1 for a failure, 2 for something not allowed or given wrongly.
    public var exitCode: Int32 { kind == .failure ? 1 : 2 }

    public var errorDescription: String? { message }

    /// The filter's answer when Settings ▸ Security doesn't let the command in.
    public static let commandLineOff = CommandLineError(.notAllowed,
                                                        "The guarddog command is turned off. Turn it on in GuardDog ▸ Settings ▸ Security.")
    public static let unexpectedAnswer = CommandLineError(.failure, "GuardDog’s network filter answered something unexpected.")
}

public enum CommandLineTool {
    /// The most minutes `filter off-for` takes: a week.
    public static let longestPause = 7 * 24 * 60
    /// How many connections `log` lists, and how many lookups `dns log` does.
    public static let recentLimit = 100
    /// How far back `log` looks, and `traffic` without `--from`.
    public static let recentSpan: TimeInterval = 24 * 60 * 60
    /// What `rules export` calls the rules it writes.
    public static let exportName = "GuardDog Rules"
    /// The authorization right restoring a backup needs.
    public static let restoreRight = "com.pugglesoft.GuardDog.restore"
    /// What the administrator dialog says when a backup is restored.
    public static let restorePrompt = "GuardDog wants to replace its rules and settings with a backup."

    public static let usage = """
        guarddog: GuardDog’s network filter, from the command line.

        Usage: guarddog <command> [arguments]

        Commands:
          status                       The filter’s version, how long it has run, what it has seen and how it’s set
          mode [ask|allow|deny]        Show or set what happens to a connection no rule covers
          filter [on|off|off-for <minutes>]
                                       Show or switch whether the rules apply
          profile [list|<name>|none]   Show the profile that’s on, list them, or turn one on (none: every one off)
          rules list                   List the rules
          rules export [<file>|-]      Write your rules in GuardDog’s rule file format (- or no file: to the output)
          rules import <file>          Add the rules of a GuardDog rule file or a JSON rule-group file (.lsrules),
                                       as new rules in a new group named after the file
          rules update-app-groups [--apple-apps|-a] [--third-party-apps|-t]
                                       Add rules for the apps installed since to the Apple Apps and Third Party Apps
                                       groups: to those named (made if missing), or with none named, to each one there is
          groups [list]                List the rule groups
          groups enable|disable <name> Turn a rule group on or off
          blocklists [list]            List the blocklists
          blocklists enable|disable <name>
                                       Turn a blocklist on or off
          blocklists update [<name>…]  Download blocklists and subscribed rule groups now: the ones named, or every one
          settings                     List every setting, as key = value
          settings get <key>…          Show settings (a key such as dns shows every one under it)
          settings set <key> <value>   Change a setting: true or false, a number, a word, or JSON for a list or structure
          settings reset <key>…        Put settings back as they start
          alerts                       The connections waiting for an answer, numbered
          answer <number> allow|deny [--once|--forever|--for \(answerDurations)|--until-quit|--until-logout|--until-restart]
                 [--any|--domain|--host] [--port]
                                       Answer an alert as its window would: what isn’t given is chosen as Settings ▸ Alerts
                                       starts an alert
          log [--follow]               The connections of the last day; with --follow, each new one as it starts,
                                       until Ctrl-C
          traffic --csv [--from <date>] [--to <date>]
                                       The hosts that had connections or traffic, as CSV: app, host, direction,
                                       connections, bytes sent and received. Dates are ISO 8601 (2026-12-01 or
                                       2026-12-01T09:30:00Z); the last day unless given
          traffic --follow             Each connection as it closes (or is denied), as a line of CSV, until Ctrl-C
          capture <app> [--via <process>] [--for <time>] [--all-users] <file.pcap>
                                       Record the traffic of an app’s new connections (the app by name or path) into a
                                       pcap file Wireshark opens, until Ctrl-C or for a time (30s, 10m, 1h); - writes it
                                       to the output. --via: only what that process does for the app. Other people’s
                                       programs and macOS’s own need an administrator (or sudo)
          syslog [--last <time>] [--stream]
                                       GuardDog’s messages in macOS’s log: those of the last 10 minutes (or 30s, 1h,
                                       1d), or with --stream, new ones as they come, until Ctrl-C
          backup <file>                Save the rules, groups, blocklists, profiles and settings to a file
          restore <file>               Replace them with a backup’s (asks for an administrator)
          dns [log]                    How GuardDog’s DNS proxy is doing, or its latest lookups
          help                         Show this help
          --version                    Show guarddog’s version

        The command works only when it’s turned on in GuardDog ▸ Settings ▸ Security. A change that needs an
        administrator there asks for one; run guarddog with sudo to make it as one.

        Exit status: 0 when it worked, 1 when it failed, 2 when it isn’t allowed or the command was given wrongly.

        """

    // MARK: Reading the arguments

    /// Reads the arguments (without the tool's own name). `now` and `timeZone` are for the dates `traffic` takes.
    public static func parse(_ arguments: [String], now: Date = Date(), timeZone: TimeZone = .current) throws -> GuardDogCommand {
        guard let first = arguments.first else { throw CommandLineError(.misuse, "Give a command.", showsUsage: true) }
        let rest = Array(arguments.dropFirst())
        if ["help", "--help", "-h"].contains(first) || rest.contains(where: { $0 == "--help" || $0 == "-h" }) { return .help }
        switch first {
        case "--version", "version":
            try noMore(rest, after: first)
            return .version
        case "status":
            try noMore(rest, after: first)
            return .status
        case "mode":
            guard let value = rest.first else { return .mode(nil) }
            try noMore(rest.dropFirst(), after: "mode \(value)")
            guard let mode = mode(named: value) else { throw misuse("The mode is ask, allow or deny, not “\(value)”.") }
            return .mode(mode)
        case "filter":
            return .filter(try switchChange(rest))
        case "profile":
            guard let value = rest.first else { return .profile(.show) }
            if rest.count == 1, value == "list" { return .profile(.list) }
            if rest.count == 1, value == "none" { return .profile(.allOff) }
            // A name with spaces can be given in quotes or not.
            let name = rest.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw misuse("Name the profile to turn on.") }
            return .profile(.activate(name))
        case "rules":
            return .rules(try rulesAction(rest))
        case "log":
            var follow = false
            for argument in rest {
                guard argument == "--follow" || argument == "-f" else { throw misuse("“log” doesn’t take “\(argument)”. It takes --follow.") }
                follow = true
            }
            return .log(follow: follow)
        case "traffic":
            if rest.contains("--follow") || rest.contains("-f") {
                for argument in rest where !["--follow", "-f", "--csv"].contains(argument) {
                    throw misuse("“traffic --follow” doesn’t take “\(argument)”: it writes each connection as it closes, from now on.")
                }
                return .trafficFollow
            }
            return .traffic(try trafficInterval(rest, now: now, timeZone: timeZone))
        case "backup", "restore":
            guard let file = rest.first else { throw misuse("Name the file: guarddog \(first) <file>.") }
            try noMore(rest.dropFirst(), after: "\(first) \(file)")
            return first == "backup" ? .backup(file) : .restore(file)
        case "dns":
            switch rest.first {
            case nil, "status":
                try noMore(rest.dropFirst(), after: "dns")
                return .dns(log: false)
            case "log":
                try noMore(rest.dropFirst(), after: "dns log")
                return .dns(log: true)
            case let other?:
                throw misuse("“dns” takes nothing, or log, not “\(other)”.")
            }
        case "settings":
            return .settings(try settingsAction(rest))
        case "groups", "blocklists":
            return try libraryCommand(first, rest)
        case "alerts":
            try noMore(rest, after: first)
            return .alerts
        case "answer":
            return .answer(try alertChoice(rest))
        case "syslog":
            return .syslog(try systemLogRequest(rest))
        case "capture":
            return .capture(try captureCommand(rest))
        default:
            throw misuse("“\(first)” isn’t a guarddog command. Run “guarddog help” to see them.")
        }
    }

    /// The mode a word names: ask, allow or deny.
    public static func mode(named word: String) -> FilterMode? {
        switch word.lowercased() {
        case "ask": .ask
        case "allow": .allowSilently
        case "deny": .denySilently
        default: nil
        }
    }

    /// Reads a date given in ISO 8601: with a time zone ("2026-12-01T09:30:00Z", "2026-12-01T10:30:00+01:00"), or
    /// without one, in `timeZone` ("2026-12-01T09:30", "2026-12-01 09:30:00"); a date alone means its midnight.
    public static func parseDate(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = options
            if let date = iso.date(from: text) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.isLenient = false
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func misuse(_ message: String) -> CommandLineError { CommandLineError(.misuse, message) }

    static func noMore(_ rest: some Collection<String>, after words: String) throws {
        if let extra = rest.first { throw misuse("“\(words)” doesn’t take “\(extra)”.") }
    }

    private static func switchChange(_ rest: [String]) throws -> GuardDogCommand.SwitchChange? {
        guard let value = rest.first else { return nil }
        switch value.lowercased() {
        case "on":
            try noMore(rest.dropFirst(), after: "filter on")
            return .on
        case "off":
            try noMore(rest.dropFirst(), after: "filter off")
            return .off
        case "off-for":
            guard rest.count >= 2 else { throw misuse("Say for how many minutes: guarddog filter off-for <minutes>.") }
            try noMore(rest.dropFirst(2), after: "filter off-for \(rest[1])")
            guard let minutes = Int(rest[1]), (1...longestPause).contains(minutes) else {
                throw misuse("The minutes are a whole number from 1 to \(longestPause) (a week), not “\(rest[1])”.")
            }
            return .offFor(minutes: minutes)
        default:
            throw misuse("The filter is switched on, off or off-for <minutes>, not “\(value)”.")
        }
    }

    private static func rulesAction(_ rest: [String]) throws -> GuardDogCommand.RulesAction {
        switch rest.first ?? "list" {
        case "list":
            try noMore(rest.dropFirst(), after: "rules list")
            return .list
        case "export":
            let file = rest.dropFirst().first
            try noMore(rest.dropFirst(2), after: "rules export \(file ?? "")")
            return .export(file == "-" ? nil : file)
        case "import":
            guard rest.count >= 2 else { throw misuse("Name the rule file: guarddog rules import <file>.") }
            try noMore(rest.dropFirst(2), after: "rules import \(rest[1])")
            return .import(rest[1])
        case "update-app-groups":
            var kinds: [InstalledApps.Kind] = []
            for argument in rest.dropFirst() {
                let kind: InstalledApps.Kind
                switch argument {
                case "--apple-apps", "-a": kind = .apple
                case "--third-party-apps", "-t": kind = .thirdParty
                default:
                    throw misuse("“rules update-app-groups” takes --apple-apps (-a) and --third-party-apps (-t), not “\(argument)”.")
                }
                if !kinds.contains(kind) { kinds.append(kind) }
            }
            return .updateAppGroups(kinds)
        case let other:
            throw misuse("Rules are listed, exported, imported or added for the apps installed since (rules list, rules export, "
                + "rules import, rules update-app-groups), not “\(other)”.")
        }
    }

    private static func trafficInterval(_ rest: [String], now: Date, timeZone: TimeZone) throws -> DateInterval {
        var csv = false
        var from: Date?
        var to: Date?
        var index = 0
        while index < rest.count {
            let argument = rest[index]
            switch argument {
            case "--csv":
                csv = true
            case "--from", "--to":
                guard index + 1 < rest.count else { throw misuse("Give \(argument) a date, such as 2026-12-01 or 2026-12-01T09:30:00Z.") }
                let text = rest[index + 1]
                guard let date = parseDate(text, timeZone: timeZone) else {
                    throw misuse("“\(text)” isn’t a date guarddog can read. Give one in ISO 8601, such as 2026-12-01 or 2026-12-01T09:30:00Z.")
                }
                if argument == "--from" { from = date } else { to = date }
                index += 1
            default:
                throw misuse("“traffic” doesn’t take “\(argument)”.")
            }
            index += 1
        }
        guard csv else { throw misuse("guarddog traffic writes CSV: add --csv.") }
        let end = to ?? now
        let start = from ?? end.addingTimeInterval(-recentSpan)
        guard start < end else { throw misuse("The start (--from) has to be before the end (--to).") }
        return DateInterval(start: start, end: end)
    }

    // MARK: Changes

    /// The settings with the mode changed, and the mode marked as chosen.
    public static func settings(_ settings: FilterSettings, withMode mode: FilterMode) -> FilterSettings {
        var settings = settings
        settings.mode = mode
        settings.hasChosenMode = true
        return settings
    }

    /// The filter switch a change asks for.
    public static func filterSwitch(_ change: GuardDogCommand.SwitchChange, now: Date = Date()) -> FilterSwitch {
        switch change {
        case .on: .on
        case .off: .off
        case let .offFor(minutes): .offUntil(now.addingTimeInterval(Double(minutes) * 60))
        }
    }

    /// The profile with a name: the one named exactly so, else the one named so apart from capitals and accents.
    public static func profile(named name: String, in library: RuleLibrary) throws -> Profile {
        if let exact = library.profiles.first(where: { $0.name == name }) { return exact }
        let close = library.profiles.filter { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if close.count == 1 { return close[0] }
        if close.count > 1 { throw CommandLineError(.failure, "More than one profile is named “\(name)”. Give its name exactly.") }
        guard !library.profiles.isEmpty else { throw CommandLineError(.failure, "There’s no profile named “\(name)”: there are no profiles.") }
        let names = library.profiles.map { "“\($0.name)”" }
        throw CommandLineError(.failure, "There’s no profile named “\(name)”. The profiles are \(list(names)).")
    }

    /// The rules `rules export` writes: the person's own, not those that come with GuardDog or with a subscribed group.
    public static func exportableRules(_ rules: [Rule], library: RuleLibrary) -> [Rule] {
        rules.filter { $0.origin != .factory && library.group($0.groupID)?.isRemote != true }
    }

    /// The group `rules import` puts a file's rules in is named after the file: the name it gives itself, else the
    /// file's name without its extension.
    public static func importGroupName(_ file: RuleFile, path: String) -> String {
        let own = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return own }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// What `rules import` asks of the filter, as the app's Import Rules does when nothing in it is changed: a new
    /// local group, and the file's rules filed in it as new rules that apply in every profile, with deny rules for the
    /// hosts, domains and addresses it lists. Rules about the same connections as one before them are left out.
    public static func importChanges(_ file: RuleFile, groupName: String, now: Date = Date()) -> RuleChanges {
        let lists: [RemoteMatch] = [
            file.deniedHosts.isEmpty ? nil : .hosts(file.deniedHosts),
            file.deniedDomains.isEmpty ? nil : .domains(file.deniedDomains),
            file.deniedAddresses.isEmpty ? nil : .addresses(file.deniedAddresses),
        ].compactMap { $0 }
        let group = RuleGroup(name: groupName.trimmingCharacters(in: .whitespaces), notes: file.description, created: now)
        let rules = (file.rules + lists.map { Rule(process: .any, direction: .outgoing, remote: $0, action: .deny, origin: .imported, created: now) })
            .map { rule in
                var rule = rule
                rule.groupID = group.id
                rule.profileID = nil
                return rule
            }
        var changes = RuleMerge.merge(existing: [], imported: rules, policy: .preferExisting)
        changes.groups = [group]
        return changes
    }

    // MARK: Writing out

    /// What `status` prints.
    public static func statusText(_ status: FilterStatus, settings: FilterSettings, library: RuleLibrary, now: Date = Date(),
                                  timeZone: TimeZone = .current) -> String {
        let dns = status.dns?.title ?? (settings.dns.isOn ? "On" : "Off")
        return table([
            ("Version", "\(status.version) (\(status.build))"),
            ("Running since", "\(timestamp(status.startedAt, seconds: false, timeZone: timeZone)) (\(duration(now.timeIntervalSince(status.startedAt))))"),
            ("Connections", "\(number(status.connectionsSeen)) seen, \(number(status.connectionsDenied)) denied"),
            ("Mode", settings.mode.title),
            ("Filter", switchSummary(settings.filterSwitch, now: now, timeZone: timeZone)),
            ("Profile", library.profile(settings.activeProfileID)?.name ?? "None"),
            ("DNS proxy", dns),
        ])
    }

    /// The mode, and what it does.
    public static func modeText(_ mode: FilterMode) -> String { "\(mode.title): \(mode.explanation)" }

    /// "On", "Off", or "Off until 2026-12-09 10:35 (25 minutes from now)".
    public static func switchSummary(_ filterSwitch: FilterSwitch, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        switch filterSwitch {
        case .on: return "On"
        case .off: return "Off"
        case let .offUntil(end):
            guard end > now else { return "On" }
            return "Off until \(timestamp(end, seconds: false, timeZone: timeZone)) (\(duration(end.timeIntervalSince(now))) from now)"
        }
    }

    /// What `filter` prints: whether the rules apply.
    public static func switchText(_ filterSwitch: FilterSwitch, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard !filterSwitch.isOn(at: now) else { return "The filter is on: the rules apply." }
        let summary = switchSummary(filterSwitch, now: now, timeZone: timeZone)
        return "The filter is \(summary.prefix(1).lowercased() + summary.dropFirst()): every connection is allowed, and still shown."
    }

    /// What `profile` prints.
    public static func activeProfileText(_ library: RuleLibrary, active: UUID?) -> String {
        library.profile(active).map { "\($0.name) is on." } ?? "No profile is on."
    }

    /// What `profile list` prints: the profiles, the one that's on marked with a star.
    public static func profileList(_ library: RuleLibrary, active: UUID?) -> String {
        guard !library.profiles.isEmpty else { return "There are no profiles." }
        return library.profiles.map { profile in
            (profile.id == active ? "* " : "  ") + profile.name + (profile.mode.map { "  (mode: \($0.title))" } ?? "")
        }.joined(separator: "\n")
    }

    /// A rule as `rules list` prints it: what it does, then its group, its profile, how long it lasts, and whether it's
    /// off or waits for review.
    public static func ruleLine(_ rule: Rule, library: RuleLibrary, timeZone: TimeZone = .current) -> String {
        var notes: [String] = []
        if let group = library.group(rule.groupID) { notes.append("group \(group.name)") }
        if let profile = library.profile(rule.profileID) { notes.append("in \(profile.name)") }
        switch rule.lifetime {
        case .forever: break
        case let .until(end): notes.append("until \(timestamp(end, seconds: false, timeZone: timeZone))")
        case .untilQuit: notes.append("until the app quits")
        case .untilLogout: notes.append("until logout")
        case .untilRestart: notes.append("until restart")
        }
        if !rule.isEnabled { notes.append("off") }
        if rule.needsReview { notes.append("to review") }
        return notes.isEmpty ? rule.sentence : "\(rule.sentence)  [\(notes.joined(separator: ", "))]"
    }

    /// What `rules list` prints.
    public static func rulesText(_ rules: [Rule], library: RuleLibrary, timeZone: TimeZone = .current) -> String {
        rules.isEmpty ? "There are no rules." : rules.map { ruleLine($0, library: library, timeZone: timeZone) }.joined(separator: "\n")
    }

    /// What `rules import` prints: the rules added, and what the file had that couldn't be read.
    public static func importSummary(_ changes: RuleChanges, file: RuleFile) -> String {
        var lines = ["Added \(count(changes.add.count, "rule")) to the new group “\(changes.groups.first?.name ?? "")”\(changes.add.isEmpty ? "." : ":")"]
        lines += changes.add.map { "  " + $0.sentence }
        if !file.skipped.isEmpty {
            lines.append("Left out \(file.skipped.count) that couldn’t be read:")
            lines += file.skipped.map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    /// What `backup` and `restore` say a backup holds.
    public static func backupSummary(_ backup: FilterBackup) -> String {
        "\(count(backup.rules.count, "rule")), \(count(backup.library.groups.count, "group")), "
            + "\(count(backup.library.blocklists.count, "blocklist")) and \(count(backup.library.profiles.count, "profile"))"
    }

    /// A connection as `log` prints it: when it started, the app, → for outgoing or ← for incoming, the host (or the
    /// address) and port, the protocol, and what the filter did.
    public static func logLine(_ connection: LoggedConnection, timeZone: TimeZone = .current) -> String {
        connectionLine(started: connection.started, app: connection.app, direction: connection.key.direction,
                       remote: remoteText(name: connection.key.name, endpoint: connection.remote, transport: connection.transport),
                       transport: connection.transport, verdict: connection.verdict, timeZone: timeZone)
    }

    /// A connection that just started, as `log --follow` prints it: the same as `logLine`.
    public static func eventLine(_ facts: FlowFacts, verdict: FlowVerdict, timeZone: TimeZone = .current) -> String {
        connectionLine(started: facts.started, app: facts.app, direction: facts.direction,
                       remote: remoteText(name: facts.remoteHostname, endpoint: facts.remote, transport: facts.transport),
                       transport: facts.transport, verdict: verdict, timeZone: timeZone)
    }

    /// What `log` prints: the connections oldest first, so the newest ends up at the bottom.
    public static func logText(_ connections: [LoggedConnection], timeZone: TimeZone = .current) -> String {
        connections.sorted { $0.started < $1.started }.map { logLine($0, timeZone: timeZone) }.joined(separator: "\n")
    }

    /// "allowed", "denied (blocklist: ads.example.net)", "allowed (filter off)": what the filter did, and why when no
    /// rule decided.
    public static func verdictText(_ verdict: FlowVerdict) -> String {
        let why: String? = switch verdict.reason {
        case .rule, .waiting: nil
        case .blocklist: verdict.entry.map { "blocklist: \($0)" } ?? "blocklist"
        case .silentMode: "silently"
        case .fallback: "no one could answer"
        case .answered: "answered"
        case .autoAnswered: "answered by itself"
        case .filterOff: "filter off"
        case .exempt: "exempt"
        case .expired: "expired"
        case .watching: "watching"
        }
        return why.map { "\(verdict.action.rawValue) (\($0))" } ?? verdict.action.rawValue
    }

    /// The columns of `traffic --csv`.
    public static let trafficColumns = ["app", "host", "direction", "connections", "sent", "received"]

    /// What `traffic --csv` prints: a header, then a row for each app's connections to each host one way, sorted by
    /// app, host and direction. Bytes are whole numbers.
    public static func trafficCSV(_ hosts: [HistoryHost]) -> String {
        let rows = hosts.map { host in
            [appName(host.app), host.key.name, host.key.direction.rawValue, String(host.counts.connections), String(host.counts.sent),
             String(host.counts.received)]
        }.sorted { a, b in
            for (x, y) in zip(a.prefix(3), b.prefix(3)) where x != y {
                let order = x.caseInsensitiveCompare(y)
                return order == .orderedSame ? x < y : order == .orderedAscending
            }
            return false
        }
        return ([trafficColumns] + rows).map { $0.map(csvField).joined(separator: ",") + "\n" }.joined()
    }

    /// A CSV field: in quotes, with its quotes doubled, when it has a comma, a quote, a line break or space at either end.
    public static func csvField(_ text: String) -> String {
        let needsQuotes = text.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
            || text.hasPrefix(" ") || text.hasSuffix(" ")
        return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }

    /// What `dns` prints.
    public static func dnsStatusText(_ report: DNSStatusReport, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var rows = [("DNS proxy", report.state.title)]
        guard report.isRunning else { return table(rows) }
        if let started = report.startedAt {
            rows.append(("Running since", "\(timestamp(started, seconds: false, timeZone: timeZone)) (\(duration(now.timeIntervalSince(started))))"))
        }
        if report.servers.isEmpty { rows.append(("Servers", "The network’s own")) }
        for (index, item) in report.servers.enumerated() {
            var facts = ["\(count(item.health.successes, "answer")), \(count(item.health.failures, "failure"))"]
            if let average = item.health.averageMilliseconds { facts.append("\(milliseconds(average)) on average") }
            if item.health.isDemoted(at: now) { facts.append("asked last for now") }
            rows.append((index == 0 ? "Servers" : "", "\(item.server.title): \(facts.joined(separator: ", "))"))
        }
        rows.append(("Lookups", "\(number(report.lookups)) since it started: \(number(report.blocked)) blocked, \(number(report.failed)) failed, "
                     + "\(number(report.fellBack)) sent to the network’s servers"))
        var recent = count(report.recentLookups, "lookup")
        if let rate = report.recentSuccessRate { recent += ", \(Int((rate * 100).rounded()))% answered" }
        if let average = report.averageMilliseconds { recent += ", \(milliseconds(average)) on average" }
        rows.append(("Last 5 minutes", recent))
        if !report.networkServers.isEmpty { rows.append(("Network’s servers", report.networkServers.joined(separator: ", "))) }
        return table(rows)
    }

    /// A lookup as `dns log` prints it: when, for which app, the name and record type, the answer, who answered (and
    /// whether in the clear), and how long it took.
    public static func dnsLogLine(_ entry: DNSLogEntry, timeZone: TimeZone = .current) -> String {
        let outcome = switch entry.outcome {
        case let .answered(addresses): addresses.isEmpty ? "no addresses" : addresses.joined(separator: ", ")
        case .noSuchName: "no such name"
        case let .blocked(listed): "blocked (\(listed))"
        case let .failed(reason): "failed: \(reason)"
        }
        var fields = [timestamp(entry.date, timeZone: timeZone), entry.app.map(appName) ?? "-", entry.name, entry.type, outcome]
        if !entry.outcome.isBlocked {
            if !entry.answeredBy.isEmpty { fields.append(entry.answeredBy + (entry.encrypted ? "" : " (unencrypted)")) }
            if let time = entry.milliseconds { fields.append(milliseconds(time)) }
        }
        return fields.joined(separator: "  ")
    }

    /// What `dns log` prints: the lookups oldest first.
    public static func dnsLogText(_ entries: [DNSLogEntry], timeZone: TimeZone = .current) -> String {
        entries.sorted { $0.date < $1.date }.map { dnsLogLine($0, timeZone: timeZone) }.joined(separator: "\n")
    }

    /// What `--version` prints: "guarddog 1.0.0 (3)", from the tool's own Info.plist.
    public static func versionText(_ info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String ?? "(unknown version)"
        let build = (info?["CFBundleVersion"] as? String).map { " (\($0))" } ?? ""
        return "guarddog \(version)\(build)"
    }

    /// The app an executable is inside of: the nearest folder above it whose name ends in ".app". Nil when there's none.
    public static func enclosingApp(ofExecutable path: String) -> String? {
        let folders = (path as NSString).pathComponents.dropLast()
        guard let index = folders.lastIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else { return nil }
        return NSString.path(withComponents: Array(folders[...index]))
    }

    // MARK: Pieces

    /// "2026-12-09 14:05:09", or without the seconds.
    public static func timestamp(_ date: Date, seconds: Bool = true, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = seconds ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// "less than a minute", "12 minutes", "2 hours 5 minutes", "3 days 4 hours".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        guard minutes > 0 else { return "less than a minute" }
        let days = minutes / 1_440
        let hours = minutes % 1_440 / 60
        let rest = minutes % 60
        if days > 0 { return hours > 0 ? "\(count(days, "day")) \(count(hours, "hour"))" : count(days, "day") }
        if hours > 0 { return rest > 0 ? "\(count(hours, "hour")) \(count(rest, "minute"))" : count(hours, "hour") }
        return count(rest, "minute")
    }

    /// "1,234,567": digits grouped in threes, the same everywhere.
    public static func number(_ value: Int) -> String {
        let digits = Array(String(value.magnitude))
        var text = ""
        for (offset, digit) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % 3 == 0 { text.append(",") }
            text.append(digit)
        }
        return value < 0 ? "-" + text : text
    }

    /// "1 rule", "3 rules".
    public static func count(_ value: Int, _ noun: String) -> String { count(value, noun, noun + "s") }

    /// "1 entry", "3 entries".
    public static func count(_ value: Int, _ noun: String, _ plural: String) -> String { "\(number(value)) \(value == 1 ? noun : plural)" }

    /// "“a”", "“a” and “b”", "“a”, “b” and “c”".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    static func milliseconds(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f ms", value) : "\(Int(value.rounded())) ms"
    }

    static func appName(_ app: ProcessIdentity) -> String { app.isUnknown ? "Unknown" : app.displayName }

    /// "example.com:443", "192.0.2.1:443" or "[2001:db8::1]:443": the name when it's known, else the address, and the
    /// port (none for ICMP).
    static func remoteText(name: String?, endpoint: NetworkEndpoint?, transport: TransportProtocol) -> String {
        guard let endpoint else { return name ?? "Unknown address" }
        let hasPort = transport != .icmp && endpoint.port != 0
        guard let name, name != endpoint.address else { return hasPort ? endpoint.description : endpoint.address }
        return hasPort ? "\(name):\(endpoint.port)" : name
    }

    static func connectionLine(started: Date, app: ProcessIdentity, direction: FlowDirection, remote: String, transport: TransportProtocol,
                               verdict: FlowVerdict, timeZone: TimeZone) -> String {
        [timestamp(started, timeZone: timeZone), appName(app), direction == .outgoing ? "→" : "←", remote, transport.title, verdictText(verdict)]
            .joined(separator: "  ")
    }

    /// Labels and values in two columns.
    static func table(_ rows: [(String, String)]) -> String {
        let width = rows.map(\.0.count).max() ?? 0
        return rows.map { label, value in label + String(repeating: " ", count: width - label.count + 2) + value }.joined(separator: "\n")
    }
}

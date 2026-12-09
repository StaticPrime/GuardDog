import Foundation

// Clean Up from the command line, finding what the app's Clean Up finds: `rules clean-up`. And the temporary rules that
// ended lately, kept or forgotten as Clean Up's Ended list does: `rules ended`, `rules restore`, `rules forget`.

/// What Clean Up lists, by the words guarddog takes for them.
enum RulesCleanUpKind: String, CaseIterable, Sendable {
    case redundant
    case neverDecides = "never-decides"
    case priority, unused, ended, gone
    case codeChanged = "code-changed"
    case notChecked = "not-checked"

    /// Its name in JSON.
    var key: String {
        switch self {
        case .neverDecides: "neverDecides"
        case .codeChanged: "codeChanged"
        case .notChecked: "notChecked"
        default: rawValue
        }
    }

    /// Clean Up's title for it.
    var title: String {
        switch self {
        case .redundant: "Redundant"
        case .neverDecides: "Never Decide"
        case .priority: "Priority"
        case .unused: "Unused"
        case .ended: "Ended"
        case .gone: "Gone"
        case .codeChanged: "Code Changed"
        case .notChecked: "Not Checked"
        }
    }

    var summary: String {
        switch self {
        case .redundant: "Rules another rule already does the work of"
        case .neverDecides: "Rules a rule with another action always comes before"
        case .priority: "High priorities that change nothing"
        case .unused: "Rules that haven’t decided a connection for a while"
        case .ended: "Temporary rules that ended lately"
        case .gone: "Rules for programs that aren’t where they were"
        case .codeChanged: "Rules for apps now signed differently"
        case .notChecked: "Rules that don’t check the app’s code signature"
        }
    }

    /// What Clean Up says about the kind.
    func explanation(unused phrase: String) -> String {
        switch self {
        case .redundant:
            "Each of these rules does nothing another rule doesn’t already do: deleting it changes no decision."
        case .neverDecides:
            "Another rule always comes first for every connection each of these would decide, with another action: these rules never decide anything."
        case .priority:
            "These rules have high priority, but no rule of lower priority, and no blocklist, decides otherwise about their connections: they’d decide the same at normal priority."
        case .unused:
            "These rules haven’t decided a connection for \(phrase) or more. Rules that come with GuardDog or from a subscription aren’t listed."
        case .gone:
            "The programs these rules are about aren’t where the rules say any more: deleted, or moved. Programs in home folders and on other disks aren’t looked for."
        case .ended:
            "Temporary rules that ended lately. Keep one to make it last forever."
        case .codeChanged:
            "The app at the rule’s path is now signed differently, so the rule no longer applies to it. If you trust the change (an update from the same developer, say), accept it."
        case .notChecked:
            "These rules apply to whatever program is at the path, however it’s signed. Checking the signature keeps another program from taking the rule over."
        }
    }

    /// What Clean Up says when there's nothing of the kind.
    func empty(unused phrase: String) -> String {
        switch self {
        case .redundant: "No redundant rules. Every rule makes a difference."
        case .neverDecides: "Every rule can decide. No rule is always beaten by another."
        case .priority: "Every high priority counts. Each rule with high priority beats a rule or blocklist that decides otherwise."
        case .unused: "No unused rules. Every rule has decided a connection in the last \(phrase)."
        case .ended: "No ended rules. Temporary rules that end are listed here for a while."
        case .gone: "Every program is there. Each rule’s program is where the rule says."
        case .codeChanged: "No changed code. Every app’s rules match the app as it’s signed now."
        case .notChecked: "Every rule checks the signature. Rules for apps apply only while the app is signed as it was."
        }
    }

    /// What can be done about the rules of the kind, as Clean Up's buttons do it.
    var fixes: [RulesCleanUpFix] {
        switch self {
        case .redundant, .gone: [.delete]
        case .neverDecides, .unused: [.turnOff, .delete]
        case .priority: [.normalPriority]
        case .codeChanged: [.acceptChanges]
        case .notChecked: [.checkSignatures]
        case .ended: []
        }
    }
}

/// What `rules clean-up` can do about the rules it finds, by the option that asks for it.
enum RulesCleanUpFix: String, CaseIterable, Sendable {
    case delete
    case turnOff = "turn-off"
    case normalPriority = "normal-priority"
    case acceptChanges = "accept-changes"
    case checkSignatures = "check-signatures"

    var kinds: [RulesCleanUpKind] { RulesCleanUpKind.allCases.filter { $0.fixes.contains(self) } }
}

/// One rule Clean Up lists, with why.
struct RulesCleanUpItem {
    var rule: Rule
    var why: String
    /// The rule that covers it, or comes before it.
    var other: Rule?
    /// The app as it's signed now, for changed code.
    var current: ProcessIdentity?
    /// When it ended, for an ended rule.
    var ended: Date?
}

/// What Clean Up finds among the rules, as the app finds it.
struct RulesCleanUpFindings {
    var items: [RulesCleanUpKind: [RulesCleanUpItem]] = [:]

    /// Whether a program's place can be looked at: not in a home folder, on another disk that may not be connected, or
    /// where macOS runs apps from for a while (as Clean Up leaves them out).
    static func canLook(_ path: String) -> Bool {
        !["/Users/", "/Volumes/", "/private/var/folders/", "/var/folders/"].contains { path.hasPrefix($0) }
    }

    /// `seen`: the apps seen lately, the latest last (a program seen at a path more than once counts as last seen).
    static func find(_ kinds: [RulesCleanUpKind], rules: [Rule], ended: [EndedRule], library: RuleLibrary, seen: [ProcessIdentity],
                     now: Date, unusedAge: TimeInterval, exists: (String) -> Bool) -> RulesCleanUpFindings {
        let byID = Dictionary(rules.map { ($0.id, $0) }) { first, _ in first }
        let subscribed: (Rule) -> Bool = { library.group($0.groupID)?.isRemote == true }
        // A list entry could come between an allow rule and a broader one: with lists on, only allow rules that one of
        // higher priority covers count as redundant. Lists only deny, so they never come between deny rules.
        let hasLists = library.blocklists.contains(where: \.isEnabled)
        var findings = RulesCleanUpFindings()
        for kind in kinds {
            switch kind {
            case .redundant:
                let loose = RuleMaintenance.redundant(rules, library: library)
                let strict = hasLists ? RuleMaintenance.redundant(rules, library: library, isBlocklisted: { _ in true }) : loose
                findings.items[kind] = rules.compactMap { rule in
                    guard let other = (rule.action == .deny ? loose[rule.id] : strict[rule.id]).flatMap({ byID[$0] }) else { return nil }
                    return RulesCleanUpItem(rule: rule, why: "Covered by: " + other.sentence, other: other)
                }
            case .neverDecides:
                findings.items[kind] = RuleMaintenance.neverDeciding(rules, library: library).compactMap { id, above in
                    guard let rule = byID[id], let other = byID[above] else { return nil }
                    return RulesCleanUpItem(rule: rule, why: "Always beaten by: " + other.sentence, other: other)
                }.sorted { ($0.rule.sentence, $0.rule.id.uuidString) < ($1.rule.sentence, $1.rule.id.uuidString) }
            case .priority:
                findings.items[kind] = RuleMaintenance.unnecessaryPriority(rules, library: library, isBlocklisted: { _ in hasLists })
                    .map { RulesCleanUpItem(rule: $0, why: "Nothing of lower priority decides otherwise") }
            case .unused:
                findings.items[kind] = RuleMaintenance.unused(rules, now: now, olderThan: unusedAge).map { rule in
                    RulesCleanUpItem(rule: rule, why: "Last used " + (rule.lastUsed.map { RulesSupport.ago($0, now: now) } ?? "never"))
                }
            case .ended:
                findings.items[kind] = ended.sorted { $0.ended > $1.ended }.map { item in
                    RulesCleanUpItem(rule: item.rule, why: "Ended " + RulesSupport.ago(item.ended, now: now), ended: item.ended)
                }
            case .gone:
                findings.items[kind] = RuleMaintenance.programsGone(rules, exists: exists, canLook: canLook).filter { !subscribed($0) }.map { rule in
                    RulesCleanUpItem(rule: rule, why: "Not at " + (rule.process.program?.identity.path ?? ""))
                }
            case .codeChanged:
                findings.items[kind] = RuleMaintenance.identityMismatches(rules, seen: seen).map { found in
                    RulesCleanUpItem(rule: found.rule, why: "Now signed by " + found.current.signer.title, current: found.current)
                }
            case .notChecked:
                findings.items[kind] = RuleMaintenance.withoutIdentityCheck(rules).filter { !subscribed($0) }.map { rule in
                    RulesCleanUpItem(rule: rule, why: rule.process.program?.identity.path ?? "")
                }
            }
        }
        return findings
    }
}

/// What `rules clean-up --json` writes.
struct RulesCleanUpJSON: Encodable, Sendable {
    struct Finding: Encodable, Sendable {
        var rule: RulesRuleJSON
        var why: String
        /// The rule that covers it or always comes first.
        var otherRule: UUID?
        /// The app as it's signed now, for changed code.
        var current: RulesProgramJSON?
        var ended: Date?
    }

    struct Kind: Encodable, Sendable {
        /// redundant, neverDecides, priority, unused, ended, gone, codeChanged or notChecked.
        var kind: String
        var title: String
        var explanation: String
        var findings: [Finding]
    }

    var unusedDays: Double
    var kinds: [Kind]
}

/// The apps GuardDog has seen lately, as Clean Up looks at them for changed code: the history's, then the connections
/// open now, the latest last.
enum RulesSeenApps {
    static func find(_ filter: FilterConnection, now: Date) async -> [ProcessIdentity] {
        let span = RulesProgramFinder.historySpan
        let query = HistoryQuery(interval: DateInterval(start: now.addingTimeInterval(-span), end: now))
        let hosts = (try? await filter.ask(.history(query)) { response -> [HistoryHost]? in
            if case let .history(hosts) = response { return hosts }
            return nil
        }) ?? []
        let records = (try? await filter.ask(.snapshot) { response -> [FlowRecord]? in
            if case let .snapshot(records) = response { return records }
            return nil
        }) ?? []
        return hosts.sorted { $0.lastActivity < $1.lastActivity }.map(\.app) + records.map(\.facts.app)
    }

    /// The temporary rules that ended lately.
    static func ended(_ filter: FilterConnection) async throws -> [EndedRule] {
        try await filter.ask(.endedRules) { response -> [EndedRule]? in
            if case let .endedRules(ended) = response { return ended }
            return nil
        }
    }
}

extension ToolCommands {
    /// `rules clean-up`: what Clean Up finds, and what its buttons do about it.
    public struct RulesCleanUp: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "clean-up"], topic: .rules, summary: "Find rules to tidy up, as Clean Up does, and tidy them",
            discussion: "Lists, for each kind of rule Clean Up looks for, the rules it finds and why: redundant ones, ones that never "
                + "decide, high priorities that change nothing, unused ones, temporary ones that ended, ones for programs that are "
                + "gone, ones for apps whose code changed, and ones that don’t check the app’s signature. --kind lists only some.\n\n"
                + "To tidy them, add what to do, as Clean Up’s buttons do: --delete (after asking), --turn-off, --normal-priority, "
                + "--accept-changes or --check-signatures. It’s done to every rule of the kinds listed, or to the ones named with "
                + "--rule. Ended rules are kept with “guarddog rules restore” and forgotten with “guarddog rules forget”.",
            options: [
                .list("kind", "<kind>", "Only these kinds", choices: RulesCleanUpKind.allCases.map { OptionSpec.Choice($0.rawValue, $0.summary) }),
                .value("unused-for", "<time>", "How long a rule goes without deciding a connection to be unused: a number of days, or a time such as 8w",
                       default: "90 days"),
                .list("rule", "<rule>", "Only these of the rules listed"),
                .flag("delete", "Delete the rules listed, after asking: for redundant, never-decides, unused and gone"),
                .flag("turn-off", "Turn the rules listed off: for never-decides and unused"),
                .flag("normal-priority", "Give the rules listed normal priority: for priority"),
                .flag("accept-changes", "Make the rules listed apply to the apps as they’re signed now: for code-changed"),
                .flag("check-signatures", "Make the rules listed check the app’s signature: for not-checked"),
            ],
            examples: [CommandExample("guarddog rules clean-up", "Everything Clean Up finds"),
                       CommandExample("guarddog rules clean-up --kind unused --unused-for 30", "The rules unused for a month"),
                       CommandExample("guarddog rules clean-up --kind redundant --delete", "Delete the redundant rules, after asking"),
                       CommandExample("guarddog rules clean-up --accept-changes", "Accept every app’s changed code")],
            asksFirst: true,
            json: "{\"unusedDays\": 90, \"kinds\": [{\"kind\": \"redundant\", \"title\", \"explanation\", \"findings\": [{\"rule\": {the "
                + "rule, as “guarddog rules list” writes each}, \"why\", \"otherRule\", \"current\", \"ended\"}]}]}; with something to do, "
                + "{\"message\", \"changed\", \"rules\": [the rules changed or deleted]}.")

        var kinds: [RulesCleanUpKind]
        var unusedAge: TimeInterval
        var named: [String]
        var fix: RulesCleanUpFix?
        /// --unused-for as it was given.
        var unusedText: String?

        public init(_ input: CommandInput) throws {
            fix = try input.oneOf(RulesCleanUpFix.allCases.map(\.rawValue)).flatMap(RulesCleanUpFix.init(rawValue:))
            var kinds: [RulesCleanUpKind] = []
            for word in input.strings("kind") {
                if let kind = RulesCleanUpKind(rawValue: word), !kinds.contains(kind) { kinds.append(kind) }
            }
            if let fix {
                if kinds.isEmpty {
                    guard fix.kinds.count == 1 else {
                        throw CommandLineError(.misuse, "Say which rules to \(Self.verb(fix)) with --kind: "
                                               + RulesProgramFinder.or(fix.kinds.map(\.rawValue)) + ".")
                    }
                    kinds = fix.kinds
                }
                if let wrong = kinds.first(where: { !$0.fixes.contains(fix) }) {
                    let instead = wrong == .ended ? " Keep ended rules with “guarddog rules restore”, or forget them with “guarddog rules forget”." : ""
                    throw CommandLineError(.misuse, "--\(fix.rawValue) is for \(CommandLineTool.list(fix.kinds.map(\.rawValue))) rules, not "
                                           + "\(wrong.rawValue) ones.\(instead)")
                }
            } else if input.has("rule") {
                throw CommandLineError(.misuse, "--rule names the rules to tidy: say what to do with them too, such as --delete.")
            }
            self.kinds = kinds.isEmpty ? RulesCleanUpKind.allCases : kinds
            unusedAge = try input.string("unused-for").map { try CommandInput.duration($0, named: "--unused-for", plainUnit: 86_400) }
                ?? RuleMaintenance.unusedAfter
            named = input.strings("rule")
            unusedText = input.string("unused-for")
        }

        static func verb(_ fix: RulesCleanUpFix) -> String {
            switch fix {
            case .delete: "delete"
            case .turnOff: "turn off"
            case .normalPriority: "give normal priority"
            case .acceptChanges: "accept the changes for"
            case .checkSignatures: "check the signature for"
            }
        }

        /// "three months", as Clean Up's menu says its times; other times as guarddog says them.
        static func phrase(_ age: TimeInterval) -> String {
            switch age / 86_400 {
            case 30: "a month"
            case 90: "three months"
            case 182: "six months"
            case 365: "a year"
            default: CommandLineTool.duration(age)
            }
        }

        /// The same after "in the last": "month", "three months", "45 days".
        static func lastPhrase(_ age: TimeInterval) -> String {
            switch age / 86_400 {
            case 30: "month"
            case 365: "year"
            default: phrase(age)
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let rules = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let ended = kinds.contains(.ended) ? try await RulesSeenApps.ended(filter) : []
            let seen = kinds.contains(.codeChanged) ? await RulesSeenApps.find(filter, now: now) : []
            let findings = RulesCleanUpFindings.find(kinds, rules: rules, ended: ended, library: library, seen: seen, now: now,
                                                     unusedAge: unusedAge, exists: { FileManager.default.fileExists(atPath: $0) })
            if let fix {
                try await tidy(fix, findings, rules: rules, library: library, settings: settings, filter: filter, context: context)
                return
            }
            let phrase = Self.phrase(unusedAge)
            let json = RulesCleanUpJSON(unusedDays: unusedAge / 86_400, kinds: kinds.map { kind in
                RulesCleanUpJSON.Kind(kind: kind.key, title: kind.title, explanation: kind.explanation(unused: phrase),
                                      findings: (findings.items[kind] ?? []).map { item in
                                          RulesCleanUpJSON.Finding(rule: RulesRuleJSON(item.rule, library: library, settings: settings, now: now),
                                                                   why: item.why, otherRule: item.other?.id,
                                                                   current: item.current.map(RulesProgramJSON.init), ended: item.ended)
                                      })
            })
            context.output.show(json, Self.text(findings, kinds: kinds, unusedAge: unusedAge, unusedText: unusedText, style: context.output.style))
        }

        /// Each kind with what was found, the kinds with nothing in a line each, and what can be done.
        static func text(_ findings: RulesCleanUpFindings, kinds: [RulesCleanUpKind], unusedAge: TimeInterval, unusedText: String?,
                         style: TextStyle) -> String {
            let phrase = Self.phrase(unusedAge)
            var sections: [String] = []
            var hints: [String] = []
            for kind in kinds {
                let items = findings.items[kind] ?? []
                guard !items.isEmpty else {
                    sections.append(style.bold(kind.title) + ": " + kind.empty(unused: Self.lastPhrase(unusedAge)))
                    continue
                }
                let table = TextTable([.init("ID"), .init("Action"), .init("Rule", limit: 60), .init("Why")],
                                      rows: items.map { [ToolLookup.shortID($0.rule.id), RulesSupport.shortTitle($0.rule.action), $0.rule.sentence, $0.why] })
                let body = table.render(style: style) { row, column, cell in
                    let rule = items[row].rule
                    if column == 1 { return RulesSupport.colored(rule.action, cell, style: style) }
                    if column == 2, !rule.isEnabled { return style.dim(cell) }
                    if column == 3 { return style.dim(cell) }
                    return cell
                }
                sections.append(style.bold("\(kind.title): \(CommandLineTool.count(items.count, "rule"))") + "\n"
                                + style.dim(kind.explanation(unused: phrase)) + "\n" + body)
                let unused = unusedText.map { " --unused-for \($0)" } ?? ""
                let command = "guarddog rules clean-up --kind \(kind.rawValue)" + (kind == .unused ? unused : "")
                switch kind {
                case .ended: hints.append("Keep them: guarddog rules restore --all. Forget them: guarddog rules forget --all.")
                default: hints += kind.fixes.map { "\(Self.hint($0)): \(command) --\($0.rawValue)" }
                }
            }
            var text = sections.joined(separator: "\n\n")
            if !hints.isEmpty { text += "\n\n" + hints.map { style.dim($0) }.joined(separator: "\n") }
            return text
        }

        static func hint(_ fix: RulesCleanUpFix) -> String {
            switch fix {
            case .delete: "Delete them"
            case .turnOff: "Turn them off"
            case .normalPriority: "Give them normal priority"
            case .acceptChanges: "Accept the changes"
            case .checkSignatures: "Check the signatures"
            }
        }

        /// Does what was asked to the rules found, as Clean Up's buttons do.
        private func tidy(_ fix: RulesCleanUpFix, _ findings: RulesCleanUpFindings, rules: [Rule], library: RuleLibrary,
                          settings: FilterSettings, filter: FilterConnection, context: CommandContext) async throws {
            let now = context.now
            var items: [RulesCleanUpItem] = []
            for kind in kinds {
                for item in findings.items[kind] ?? [] where !items.contains(where: { $0.rule.id == item.rule.id }) { items.append(item) }
            }
            if !named.isEmpty {
                let wanted = try RulesSupport.rules(named, in: rules)
                if let stray = wanted.first(where: { rule in !items.contains { $0.rule.id == rule.id } }) {
                    throw CommandLineError(.failure, "\(RulesSupport.named(stray)) isn’t among the rules listed: run "
                                           + "“guarddog rules clean-up --kind \(kinds.map(\.rawValue).joined(separator: ","))” to see them.")
                }
                items = wanted.compactMap { rule in items.first { $0.rule.id == rule.id } }
            }
            let what = kinds.count == 1 ? "\(kinds[0].title.lowercased()) rules" : "rules of those kinds"
            guard !items.isEmpty else {
                let message = "Nothing to do: there are no \(what)."
                context.output.show(RulesChangeJSON(message: message, changed: false, rules: []), message)
                return
            }
            var changed: [Rule] = []
            switch fix {
            case .delete:
                let json = items.map { RulesRuleJSON($0.rule, library: library, settings: settings, now: now) }
                let count = items.count == 1 ? "the rule \(RulesSupport.named(items[0].rule))" : CommandLineTool.count(items.count, "rule")
                if context.isDryRun {
                    context.output.wouldChange("delete \(count)", json)
                    return
                }
                try context.confirm(items.count == 1 ? "Delete the rule “\(items[0].rule.sentence)”?" : "Delete \(items.count) rules?")
                try await filter.perform(.deleteRules(items.map(\.rule.id)))
                let message = "Deleted \(count)."
                context.output.show(RulesChangeJSON(message: message, changed: true, rules: json), message)
                return
            case .turnOff:
                changed = items.map(\.rule).filter(\.isEnabled).map { rule in
                    var rule = rule
                    rule.isEnabled = false
                    return rule
                }
            case .normalPriority:
                changed = items.map(\.rule).filter { $0.priority == .high }.map { rule in
                    var rule = rule
                    rule.priority = .normal
                    return rule
                }
            case .acceptChanges:
                changed = items.compactMap { item in
                    guard case let .program(program) = item.rule.process, let current = item.current else { return nil }
                    var rule = item.rule
                    rule.process = .program(ProgramMatch(identity: current, via: program.via, checksIdentity: true,
                                                          viaChecksIdentity: program.viaChecksIdentity))
                    return rule
                }
            case .checkSignatures:
                changed = items.compactMap { item in
                    guard case let .program(program) = item.rule.process else { return nil }
                    var rule = item.rule
                    rule.process = .program(ProgramMatch(identity: program.identity, via: program.via, checksIdentity: true,
                                                          viaChecksIdentity: program.viaChecksIdentity))
                    return rule
                }
            }
            guard !changed.isEmpty else {
                let one = items.count == 1
                let message = switch fix {
                case .turnOff: one ? "The rule is already off." : "The \(items.count) rules are already off."
                case .normalPriority: one ? "The rule already has normal priority." : "The \(items.count) rules already have normal priority."
                case .acceptChanges: "Nothing to do: GuardDog doesn’t know how the apps are signed now."
                case .checkSignatures, .delete: one ? "The rule checks the app’s signature already." : "The rules check the apps’ signatures already."
                }
                context.output.show(RulesChangeJSON(message: message, changed: false, rules: []), message)
                return
            }
            let json = changed.map { RulesRuleJSON($0, library: library, settings: settings, now: now) }
            let count = changed.count == 1 ? "the rule \(RulesSupport.named(changed[0]))" : CommandLineTool.count(changed.count, "rule")
            let (dry, done): (String, String) = switch fix {
            case .turnOff: ("turn off \(count)", "Turned off \(count).")
            case .normalPriority: ("give \(count) normal priority", "Gave \(count) normal priority: \(changed.count == 1 ? "it decides" : "they decide") the same.")
            case .acceptChanges:
                ("make \(count) apply to the apps as they’re signed now",
                 "Accepted the changed code: \(count) \(changed.count == 1 ? "applies" : "apply") to the apps as they’re signed now.")
            case .checkSignatures:
                ("make \(count) check the app’s signature",
                 "Done: \(count) \(changed.count == 1 ? "applies" : "apply") only while the app is signed as it is now.")
            case .delete: ("", "")
            }
            if context.isDryRun {
                context.output.wouldChange(dry, json)
                return
            }
            try await filter.perform(.updateRules(changed))
            context.output.show(RulesChangeJSON(message: done, changed: true, rules: json), done)
        }
    }

    /// `rules ended`: the temporary rules that ended lately.
    public struct RulesEnded: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "ended"], topic: .rules, summary: "List the temporary rules that ended lately",
            discussion: "Temporary rules that end are listed for a while, as Clean Up’s Ended list has them. Keep one, to make it last "
                + "forever, with “guarddog rules restore”; take it off the list with “guarddog rules forget”.",
            examples: [CommandExample("guarddog rules ended", "The rules that ended lately, the latest first")],
            json: "{\"rules\": [{\"rule\": {the rule, as “guarddog rules list” writes each}, \"ended\": \"2026-12-09T14:05:09Z\"}]}.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let ended = try await RulesSeenApps.ended(filter).sorted { $0.ended > $1.ended }
            let json = RulesEndedJSON(rules: ended.map { RulesEndedJSON.Item(rule: RulesRuleJSON($0.rule, library: library, settings: settings, now: now),
                                                                             ended: $0.ended) })
            let style = context.output.style
            guard !ended.isEmpty else {
                context.output.show(json, RulesCleanUpKind.ended.empty(unused: ""))
                return
            }
            let table = TextTable([.init("ID"), .init("Action"), .init("Rule", limit: 70), .init("Ended")],
                                  rows: ended.map { [ToolLookup.shortID($0.id), RulesSupport.shortTitle($0.rule.action), $0.rule.sentence,
                                                     RulesSupport.ago($0.ended, now: now)] })
            let body = table.render(style: style) { row, column, cell in
                column == 1 ? RulesSupport.colored(ended[row].rule.action, cell, style: style) : cell
            }
            context.output.show(json, body + "\n" + style.dim("Keep one forever: guarddog rules restore <rule>. Forget one: guarddog rules forget <rule>."))
        }
    }

    /// `rules restore`: ended rules brought back, to last forever.
    public struct RulesRestore: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "restore"], topic: .rules, summary: "Keep temporary rules that ended, to last forever",
            discussion: "Brings back rules “guarddog rules ended” lists, as Clean Up’s Keep does: each lasts forever from now on, in its "
                + "group and profile when they’re still there.",
            usage: "<rule>… | --all",
            arguments: [.variadic("rule", "The ended rules: their IDs as “guarddog rules ended” lists them", optional: true)],
            options: [.flag("all", "Every ended rule")],
            examples: [CommandExample("guarddog rules restore 5a3b1e00", "Keep one rule forever"),
                       CommandExample("guarddog rules restore --all", "Keep every rule that ended")],
            changes: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rules kept]}.")

        public var rules: [String]
        public var all: Bool

        public init(_ input: CommandInput) throws {
            (rules, all) = try RulesEndedChoice.read(input, verb: "keep")
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let chosen = try await RulesEndedChoice.chosen(rules, all: all, filter: filter)
            guard !chosen.isEmpty else {
                let message = RulesCleanUpKind.ended.empty(unused: "")
                context.output.show(RulesChangeJSON(message: message, changed: false, rules: []), message)
                return
            }
            let kept = chosen.map { item -> Rule in
                var rule = item.rule
                rule.lifetime = .forever
                rule.modified = now
                return rule
            }
            let json = kept.map { RulesRuleJSON($0, library: library, settings: settings, now: now) }
            let what = kept.count == 1 ? "the rule \(RulesSupport.named(kept[0]))" : CommandLineTool.count(kept.count, "rule")
            if context.isDryRun {
                context.output.wouldChange("keep \(what) forever", json)
                return
            }
            try await filter.perform(.restoreEnded(chosen.map(\.id)))
            let message = "Kept \(what): " + (kept.count == 1 ? "it lasts" : "they last") + " forever now."
            context.output.show(RulesChangeJSON(message: message, changed: true, rules: json), message)
        }
    }

    /// `rules forget`: ended rules taken off the list.
    public struct RulesForget: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "forget"], topic: .rules, summary: "Take temporary rules that ended off the list",
            discussion: "Takes rules “guarddog rules ended” lists off the list, after asking, as Clean Up’s Forget does. They can’t be "
                + "kept after that.",
            usage: "<rule>… | --all",
            arguments: [.variadic("rule", "The ended rules: their IDs as “guarddog rules ended” lists them", optional: true)],
            options: [.flag("all", "Every ended rule")],
            examples: [CommandExample("guarddog rules forget --all --yes", "Forget every rule that ended, without asking")],
            asksFirst: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rules forgotten]}.")

        public var rules: [String]
        public var all: Bool

        public init(_ input: CommandInput) throws {
            (rules, all) = try RulesEndedChoice.read(input, verb: "forget")
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let chosen = try await RulesEndedChoice.chosen(rules, all: all, filter: filter)
            guard !chosen.isEmpty else {
                let message = RulesCleanUpKind.ended.empty(unused: "")
                context.output.show(RulesChangeJSON(message: message, changed: false, rules: []), message)
                return
            }
            let json = chosen.map { RulesRuleJSON($0.rule, library: library, settings: settings, now: now) }
            let what = chosen.count == 1 ? "the ended rule \(RulesSupport.named(chosen[0].rule))" : CommandLineTool.count(chosen.count, "ended rule")
            if context.isDryRun {
                context.output.wouldChange("forget \(what)", json)
                return
            }
            try context.confirm(chosen.count == 1 ? "Forget the ended rule “\(chosen[0].rule.sentence)”?" : "Forget \(chosen.count) ended rules?")
            try await filter.perform(.forgetEnded(chosen.map(\.id)))
            let message = "Forgot \(what): " + (chosen.count == 1 ? "it’s" : "they’re") + " off the list."
            context.output.show(RulesChangeJSON(message: message, changed: true, rules: json), message)
        }
    }
}

/// What `rules ended --json` writes.
struct RulesEndedJSON: Encodable, Sendable {
    struct Item: Encodable, Sendable {
        var rule: RulesRuleJSON
        var ended: Date
    }

    var rules: [Item]
}

/// The ended rules `rules restore` and `rules forget` are about: those named, or every one.
enum RulesEndedChoice {
    static func read(_ input: CommandInput, verb: String) throws -> (rules: [String], all: Bool) {
        let rules = input.arguments
        let all = input.has("all")
        if rules.isEmpty, !all { throw CommandLineError(.misuse, "Say which ended rules to \(verb), or --all: guarddog rules ended lists them.") }
        if !rules.isEmpty, all { throw CommandLineError(.misuse, "Give the rules to \(verb) or --all, not both.") }
        return (rules, all)
    }

    static func chosen(_ names: [String], all: Bool, filter: FilterConnection) async throws -> [EndedRule] {
        let ended = try await RulesSeenApps.ended(filter).sorted { $0.ended > $1.ended }
        if all { return ended }
        var chosen: [EndedRule] = []
        for name in names {
            let item = try RulesSupport.ended(name, in: ended)
            if !chosen.contains(where: { $0.id == item.id }) { chosen.append(item) }
        }
        return chosen
    }
}

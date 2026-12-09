import Foundation

// Rule files from the command line, as File ▸ Export Rules and Import Rules make and read them: `rules export` and
// `rules import`. And the groups for the apps on the Mac brought up to date: `rules update-app-groups`.

/// The formats `rules export` writes.
enum RulesFileFormat: String, CaseIterable, Sendable {
    /// GuardDog's own rule file: every rule as it is.
    case guarddog
    /// The shared JSON rule-group format other tools read: what of each rule it can hold.
    case lsrules

    /// The format a file's name asks for: .lsrules for the shared one, GuardDog's own for anything else.
    static func forFile(_ path: String) -> RulesFileFormat {
        (path as NSString).pathExtension.lowercased() == RuleFile.sharedFileExtension ? .lsrules : .guarddog
    }
}

/// What `rules export --json` writes, when the rules go to a file.
struct RulesExportJSON: Encodable, Sendable {
    var exported: Int
    var file: String
    /// guarddog or lsrules.
    var format: String
    var name: String
    /// The rules the format had no place for, each with why.
    var skipped: [String]
}

/// What `rules import --json` writes.
struct RulesImportJSON: Encodable, Sendable {
    struct Group: Encodable, Sendable {
        var id: UUID
        var name: String
        /// Made by the import.
        var isNew: Bool
    }

    var message: String
    var changed: Bool
    /// The group the rules went in; none for no group.
    var group: Group?
    var added: [RulesRuleJSON]
    var updated: [RulesRuleJSON]
    var deleted: [UUID]
    /// What the file had that couldn't be read, with why.
    var skipped: [String]
}

/// What `rules update-app-groups --json` writes.
struct RulesAppGroupsJSON: Encodable, Sendable {
    struct Group: Encodable, Sendable {
        /// apple or thirdParty.
        var kind: String
        var name: String
        /// Made now, because it wasn't there.
        var madeGroup: Bool
        var added: [RulesRuleJSON]
    }

    var message: String
    var changed: Bool
    var groups: [Group]
}

extension ToolCommands {
    /// `rules export`: rules written to a file, as File ▸ Export Rules writes them.
    public struct RulesExport: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "export"], topic: .rules, summary: "Write rules to a rule file, or to the output",
            discussion: "Writes your own rules (not the ones that come with GuardDog or with a subscribed group), a group’s with "
                + "--group, or the ones named with --rule, to a rule file. Without a file, or with -, they’re written to the "
                + "output.\n\n"
                + "GuardDog’s own format keeps every rule as it is. The .lsrules format is the shared JSON rule-group format other "
                + "tools read: it knows programs only by path, and has no profiles, owners, temporary rules or rules that only tell "
                + "about connections, so rules it can’t hold are left out, each with why. A file named .lsrules is written in it "
                + "unless --format says otherwise.",
            arguments: [.optional("file", "Where to write the rules; - (or nothing) for the output")],
            options: [
                .value("format", "<format>", "The file’s format", choices: [
                    OptionSpec.Choice("guarddog", "GuardDog’s own, with every rule as it is"),
                    OptionSpec.Choice("lsrules", "The shared JSON rule-group format other tools read"),
                ], default: "lsrules for a file named .lsrules, else guarddog"),
                .value("group", "<group>", "The rules in this rule group"),
                .list("rule", "<rule>", "These rules"),
                .value("name", "<name>", "The name the file gives its rules", default: "the group’s name, the app’s, or “GuardDog Rules”"),
            ],
            examples: [CommandExample("guarddog rules export ~/Desktop/rules.guarddogrules", "Your own rules, to a file"),
                       CommandExample("guarddog rules export team.lsrules --group \"Work Tools\"", "A group’s rules, in the shared format"),
                       CommandExample("guarddog rules export --rule 5a3b1e00", "One rule, to the output")],
            json: "to a file, {\"exported\": 3, \"file\", \"format\", \"name\", \"skipped\": [the rules left out, with why]}; to the "
                + "output, the rule file itself.")

        public var file: String?
        var format: RulesFileFormat?
        public var group: String?
        public var rules: [String]
        public var name: String?

        public init(_ input: CommandInput) throws {
            file = input.argument(0)
            format = input.string("format").flatMap(RulesFileFormat.init(rawValue:))
            _ = try input.oneOf(["group", "rule"])
            group = input.string("group")
            rules = input.strings("rule")
            name = input.string("name").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if name?.isEmpty == true { throw CommandLineError(.misuse, "Give the rules a name with --name, or leave it out.") }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let current = try await filter.rules()
            let library = try await filter.library()
            var title = name
            let chosen: [Rule]
            if let group {
                let found = try ToolLookup.find(group, in: library.groups, kind: "rule group", id: \.id, name: \.name)
                chosen = current.filter { $0.groupID == found.id }
                title = title ?? found.name
                guard !chosen.isEmpty else { throw CommandLineError(.failure, "“\(found.name)” has no rules to export.") }
            } else if !rules.isEmpty {
                chosen = try RulesSupport.rules(rules, in: current)
            } else {
                chosen = CommandLineTool.exportableRules(current, library: library)
                guard !chosen.isEmpty else { throw CommandLineError(.failure, "There are no rules of your own to export.") }
            }
            let fileName = title ?? (chosen.count == 1 ? (chosen[0].process.program?.identity.displayName ?? "Rule") : CommandLineTool.exportName)
            let path = file ?? "-"
            let format = format ?? (path == "-" ? .guarddog : RulesFileFormat.forFile(path))
            let data: Data
            var skipped: [String] = []
            switch format {
            case .guarddog:
                data = try RuleFile.export(chosen, name: fileName, now: context.now)
            case .lsrules:
                (data, skipped) = try RuleFile.exportShared(chosen, name: fileName)
                if skipped.count == chosen.count {
                    throw CommandLineError(.failure, "None of the rules can be written in the .lsrules format: it has no place for them. "
                                           + "GuardDog’s own format (--format guarddog) keeps every rule as it is.\n"
                                           + skipped.map { "  " + $0 }.joined(separator: "\n"))
                }
            }
            let leftOut = skipped.isEmpty ? "" : "Left out \(CommandLineTool.count(skipped.count, "rule")) the format has no place for:\n"
                + skipped.map { "  " + $0 }.joined(separator: "\n")
            if path == "-" {
                try context.write(data + Data("\n".utf8), to: "-")
                if !leftOut.isEmpty { context.output.note(leftOut) }
                return
            }
            try context.write(data, to: path)
            let exported = chosen.count - skipped.count
            let message = "Exported \(CommandLineTool.count(exported, "rule")) to \(path)." + (leftOut.isEmpty ? "" : "\n" + leftOut)
            context.output.show(RulesExportJSON(exported: exported, file: path, format: format.rawValue, name: fileName, skipped: skipped), message)
        }
    }

    /// `rules import`: a rule file's rules put where they belong, as File ▸ Import Rules puts them.
    public struct RulesImport: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "import"], topic: .rules, summary: "Add the rules in a rule file, in a new group named after it",
            discussion: "Reads GuardDog’s own rule file, or a file in the shared JSON rule-group format (.lsrules), and puts its rules "
                + "in a new rule group named after the file, as Import Rules does unless you choose otherwise. Hosts, domains and "
                + "addresses the file lists to deny become deny rules for every app, unless --skip-listed.\n\n"
                + "--group puts the rules in a group of your own that’s there already, and --no-group in no group. Then --merge "
                + "says what happens to a rule already there for the same app and connections: kept as it is (keep), given the "
                + "imported rule’s action, priority and state (prefer-imported), or, for a group, every rule there replaced by "
                + "the imported ones (replace).",
            usage: "<file> [<options>]",
            arguments: [.required("file", "The rule file; - to read it from the input")],
            options: [
                .value("name", "<name>", "The new group’s name", default: "the name the file gives, else the file’s"),
                .value("group", "<group>", "Put the rules in this group of your own, instead of a new one"),
                .flag("no-group", "Put the rules in no group"),
                .value("profile", "<profile>", "The rules apply only in this profile", default: "every profile"),
                .value("merge", "<policy>", "With --group or --no-group: what happens to the rules already there", choices: [
                    OptionSpec.Choice("keep", "A rule there for the same connections stays as it is; the imported one is left out"),
                    OptionSpec.Choice("prefer-imported", "A rule there for the same connections takes the imported one’s action, priority and state"),
                    OptionSpec.Choice("replace", "With --group: the group’s rules are deleted, and the imported ones take their place"),
                ], default: "keep"),
                .flag("skip-listed", "Leave out the hosts, domains and addresses the file lists to deny"),
            ],
            examples: [CommandExample("guarddog rules import ~/Downloads/team.lsrules", "Its rules, in a new group named after it"),
                       CommandExample("guarddog rules import rules.guarddogrules --group \"Work Tools\" --merge prefer-imported",
                                      "Into a group you have, the file winning over rules there"),
                       CommandExample("guarddog rules import - --name \"From the team\"", "A rule file read from the input")],
            changes: true,
            json: "{\"message\", \"changed\", \"group\": {\"id\", \"name\", \"isNew\"}, \"added\": [rules, as “guarddog rules list” writes "
                + "each], \"updated\": [rules], \"deleted\": [rule IDs], \"skipped\": [what couldn’t be read, with why]}.")

        public var file: String
        public var name: String?
        public var group: String?
        public var noGroup: Bool
        public var profile: String?
        public var merge: MergePolicy?
        public var skipsListed: Bool

        public init(_ input: CommandInput) throws {
            file = input.arguments[0]
            _ = try input.oneOf(["name", "group", "no-group"])
            name = input.string("name")
            group = input.string("group")
            noGroup = input.has("no-group")
            profile = input.string("profile")
            switch input.string("merge") {
            case "keep": merge = .preferExisting
            case "prefer-imported": merge = .preferImported
            case "replace": merge = .replace
            default: merge = nil
            }
            skipsListed = input.has("skip-listed")
            if merge != nil, group == nil, !noGroup {
                throw CommandLineError(.misuse, "--merge is for rules put where there are rules already: with --group or --no-group. "
                                       + "A new group has none.")
            }
            if merge == .replace, noGroup {
                throw CommandLineError(.misuse, "--merge replace is for a group: the rules in no group are every rule not filed in one.")
            }
        }

        public func run(_ context: CommandContext) async throws {
            let shown = file == "-" ? "The rule file on the input" : file
            let ruleFile: RuleFile
            do {
                ruleFile = try RuleFile.read(try context.read(file), now: context.now)
            } catch let error as CommandLineError {
                throw error
            } catch {
                throw CommandLineError(.failure, "\(shown) can’t be imported. \(error.localizedDescription)")
            }
            let filter = try await context.filter()
            let current = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let profileID = try profile.map { try ToolLookup.find($0, in: library.profiles, kind: "profile", id: \.id, name: \.name).id }
            let destination: RulesImportPlan.Destination
            if let group {
                destination = .group(try RulesRuleOptions.ownGroup(group, in: library))
            } else if noGroup {
                destination = .noGroup
            } else {
                let fileName = file == "-" ? "" : CommandLineTool.importGroupName(ruleFile, path: file)
                let groupName = (name ?? (ruleFile.name.isEmpty ? fileName : ruleFile.name)).trimmingCharacters(in: .whitespaces)
                guard !groupName.isEmpty else {
                    throw CommandLineError(.misuse, "Give the new group a name, with --name" + (file == "-" ? ": rules from the input have no "
                                           + "file name to name it after." : "."))
                }
                destination = .newGroup(groupName)
            }
            if ruleFile.rules.isEmpty, skipsListed { throw CommandLineError(.failure, "There’s nothing left to import.") }
            let plan = RulesImportPlan.make(ruleFile, destination: destination, profile: profileID, policy: merge ?? .preferExisting,
                                            deniesListed: !skipsListed, rules: current, library: library, now: now)
            let changes = plan.changes
            let groupJSON = plan.group.map { RulesImportJSON.Group(id: $0.id, name: $0.name, isNew: plan.isNewGroup) }
            let json: (String, Bool) -> RulesImportJSON = { message, changed in
                RulesImportJSON(message: message, changed: changed, group: groupJSON,
                                added: changes.add.map { RulesRuleJSON($0, library: plan.library, settings: settings, now: now) },
                                updated: changes.update.map { RulesRuleJSON($0, library: plan.library, settings: settings, now: now) },
                                deleted: changes.delete, skipped: ruleFile.skipped)
            }
            guard !changes.add.isEmpty || !changes.update.isEmpty || !changes.delete.isEmpty || !changes.groups.isEmpty else {
                let message = "Nothing to import: " + plan.place + " has every rule in the file already."
                context.output.show(json(message, false), message)
                return
            }
            if context.isDryRun {
                context.output.wouldChange(plan.summary(future: true), json(plan.summary(future: true), false))
                return
            }
            try await filter.perform(.changeRules(changes))
            let message = plan.isNewGroup ? CommandLineTool.importSummary(changes, file: ruleFile) : plan.summary(future: false, file: ruleFile)
            context.output.show(json(message.components(separatedBy: "\n")[0], true), message)
        }
    }

    /// `rules update-app-groups`: the groups for the apps on the Mac given rules for the apps installed since.
    public struct RulesUpdateAppGroups: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "update-app-groups"], topic: .rules, summary: "Give the apps installed since setup their rules in the app groups",
            discussion: "The Apple Apps and Third Party Apps groups let the apps that were on the Mac when GuardDog was set up connect "
                + "anywhere. This adds a rule to them for each app of their kind installed since that has none there. With neither "
                + "option, each group there is brought up to date; naming one makes its group when it isn’t there.",
            options: [.flag("apple-apps", short: "a", "The Apple Apps group: apps that come from Apple"),
                      .flag("third-party-apps", short: "t", "The Third Party Apps group: apps signed by the App Store or an identified developer")],
            examples: [CommandExample("guarddog rules update-app-groups", "Bring both groups up to date"),
                       CommandExample("guarddog rules update-app-groups --third-party-apps", "Only Third Party Apps, made if it isn’t there")],
            changes: true,
            json: "{\"message\", \"changed\", \"groups\": [{\"kind\": \"apple\", \"name\", \"madeGroup\", \"added\": [rules, as “guarddog rules "
                + "list” writes each]}]}.")

        public var kinds: [InstalledApps.Kind]

        public init(_ input: CommandInput) throws {
            kinds = []
            if input.has("apple-apps") { kinds.append(.apple) }
            if input.has("third-party-apps") { kinds.append(.thirdParty) }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let kinds = CommandLineTool.appGroupKinds(named: self.kinds, library: library)
            guard !kinds.isEmpty else { throw CommandLineError(.failure, CommandLineTool.noAppGroups) }
            let updates = CommandLineTool.appGroupUpdates(kinds, apps: context.environment.installedApps(), existing: try await filter.rules(),
                                                          library: library, now: now)
            let changes = CommandLineTool.combined(updates)
            var after = library
            for group in changes.groups where after.group(group.id) == nil { after.groups.append(group) }
            let json: (String, Bool) -> RulesAppGroupsJSON = { message, changed in
                RulesAppGroupsJSON(message: message, changed: changed, groups: updates.map { update in
                    RulesAppGroupsJSON.Group(kind: update.kind.rawValue, name: update.name, madeGroup: update.makesGroup,
                                             added: update.changes.add.map { RulesRuleJSON($0, library: after, settings: settings, now: now) })
                })
            }
            let text = CommandLineTool.appGroupsText(updates)
            guard !changes.isEmpty else {
                context.output.show(json(text, false), text)
                return
            }
            if context.isDryRun {
                let parts = updates.filter { !$0.changes.add.isEmpty }.map { update in
                    "add \(CommandLineTool.count(update.changes.add.count, "rule")) to “\(update.name)”" + (update.makesGroup ? ", a new group" : "")
                }
                context.output.wouldChange(CommandLineTool.list(parts), json("", false))
                return
            }
            // The same way as any change to the rules: an administrator first when Settings ▸ Security locks them.
            try await filter.perform(.changeRules(changes))
            context.output.show(json(text, true), text)
        }
    }
}

/// What importing a rule file asks of the filter, as Import Rules works it out: a new group if one is wanted, and the
/// file's rules (with deny rules for the hosts, domains and addresses it lists, if wanted) merged with those already where
/// they're put.
struct RulesImportPlan {
    enum Destination {
        case newGroup(String)
        case noGroup
        case group(RuleGroup)
    }

    var changes: RuleChanges
    var group: RuleGroup?
    var isNewGroup: Bool
    /// The library with the new group in it, to describe the rules by.
    var library: RuleLibrary
    /// Where the rules go, in words: "the new group “Team”", "“Work Tools”", "the rules in no group".
    var place: String

    static func make(_ file: RuleFile, destination: Destination, profile: UUID?, policy: MergePolicy, deniesListed: Bool, rules: [Rule],
                     library: RuleLibrary, now: Date) -> RulesImportPlan {
        var imported = file.rules
        if deniesListed {
            let lists: [RemoteMatch] = [
                file.deniedHosts.isEmpty ? nil : .hosts(file.deniedHosts),
                file.deniedDomains.isEmpty ? nil : .domains(file.deniedDomains),
                file.deniedAddresses.isEmpty ? nil : .addresses(file.deniedAddresses),
            ].compactMap { $0 }
            imported += lists.map { Rule(process: .any, direction: .outgoing, remote: $0, action: .deny, origin: .imported, created: now) }
        }
        var changes = RuleChanges()
        var library = library
        let group: RuleGroup?
        let place: String
        switch destination {
        case let .newGroup(name):
            let made = RuleGroup(name: name, notes: file.description, created: now)
            changes.groups = [made]
            library.groups.append(made)
            group = made
            place = "the new group “\(name)”"
        case .noGroup:
            group = nil
            place = "the rules in no group"
        case let .group(there):
            group = there
            place = "“\(there.name)”"
        }
        imported = imported.map { rule in
            var rule = rule
            rule.groupID = group?.id
            rule.profileID = profile
            return rule
        }
        let isNew: Bool
        if case .newGroup = destination { isNew = true } else { isNew = false }
        let existing = isNew ? [] : rules.filter { rule in
            rule.groupID == group?.id && rule.profileID == profile && library.group(rule.groupID)?.isRemote != true
        }
        let merged = RuleMerge.merge(existing: existing, imported: imported, policy: policy)
        changes.add = merged.add
        changes.update = merged.update
        changes.delete = merged.delete
        return RulesImportPlan(changes: changes, group: group, isNewGroup: isNew, library: library, place: place)
    }

    /// "add 3 rules to “Work Tools”, change 1 and delete 2", or as it was done: "Added 3 rules to “Work Tools”, changed 1
    /// and deleted 2." with what the file had that couldn't be read.
    func summary(future: Bool, file: RuleFile? = nil) -> String {
        var parts: [String] = []
        let into = isNewGroup || group != nil ? " to \(place)" : " in no group"
        if !changes.add.isEmpty || (changes.update.isEmpty && changes.delete.isEmpty) {
            parts.append((future ? "add " : "Added ") + CommandLineTool.count(changes.add.count, "rule") + into)
        }
        if !changes.update.isEmpty {
            let what = parts.isEmpty ? CommandLineTool.count(changes.update.count, "rule") + into : String(changes.update.count)
            parts.append((future ? "change " : (parts.isEmpty ? "Changed " : "changed ")) + what)
        }
        if !changes.delete.isEmpty {
            let what = parts.isEmpty ? CommandLineTool.count(changes.delete.count, "rule") + into : String(changes.delete.count)
            parts.append((future ? "delete " : (parts.isEmpty ? "Deleted " : "deleted ")) + what)
        }
        var text = CommandLineTool.list(parts)
        if !future { text += "." }
        if let file, !file.skipped.isEmpty {
            text += "\nLeft out \(file.skipped.count) that couldn’t be read:\n" + file.skipped.map { "  " + $0 }.joined(separator: "\n")
        }
        return text
    }
}

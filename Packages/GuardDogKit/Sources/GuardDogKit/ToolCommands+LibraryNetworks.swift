import Foundation

// `guarddog networks …`: the Networks page, and what Settings ▸ Profiles & Networks says happens on a network GuardDog
// hasn't seen, from the command line.

extension ToolCatalog {
    static var libraryNetworkCommands: [any ToolCommand.Type] {
        [ToolCommands.NetworksList.self, ToolCommands.NetworksSet.self, ToolCommands.NetworksUnknown.self, ToolCommands.NetworksRename.self,
         ToolCommands.NetworksForget.self]
    }
}

/// What joining a network does, as JSON says it.
struct LibraryJoinItem: Codable, Equatable, Sendable {
    /// nothing, ask (for a network GuardDog hasn't seen), profilesOff or profile.
    var action: String
    /// The profile it turns on.
    var profileID: UUID?
    var profileName: String?
    /// As the app's menu says it: "Turn on Presenting".
    var title: String
}

/// A network, as the networks commands write it with --json.
struct LibraryNetworkItem: Codable, Equatable, Sendable {
    /// Its router's hardware address.
    var id: String
    var name: String
    var wifiName: String?
    var whenJoined: LibraryJoinItem
    /// The Mac is on it now.
    var isCurrent: Bool
    var firstSeen: Date
    var lastSeen: Date
}

/// What `networks list` writes with --json.
struct LibraryNetworkList: Codable, Equatable, Sendable {
    /// The network the Mac is on, when GuardDog can tell it by its router.
    var currentNetworkID: String?
    /// What happens on a network GuardDog hasn't seen.
    var unknownNetwork: LibraryJoinItem
    var networks: [LibraryNetworkItem]
}

/// What `networks set` and `rename` write with --json.
struct LibraryNetworkChange: Codable, Equatable, Sendable {
    var changed: Bool
    var network: LibraryNetworkItem
}

/// What joining a network does, as the app's menus offer it: nothing, ask (for a network GuardDog hasn't seen), turn
/// profiles off, or turn one on.
enum LibraryJoinChoice: Equatable, Sendable {
    case nothing, ask, profilesOff
    case profile(UUID)

    init(_ action: NetworkAction) {
        switch action {
        case .nothing: self = .nothing
        case .activate(nil): self = .profilesOff
        case let .activate(id?): self = .profile(id)
        }
    }

    init(_ action: UnknownNetworkAction) {
        switch action {
        case .nothing: self = .nothing
        case .ask: self = .ask
        case .activate(nil): self = .profilesOff
        case let .activate(id?): self = .profile(id)
        }
    }

    var networkAction: NetworkAction {
        switch self {
        case .nothing, .ask: .nothing
        case .profilesOff: .activate(nil)
        case let .profile(id): .activate(id)
        }
    }

    var unknownAction: UnknownNetworkAction {
        switch self {
        case .nothing: .nothing
        case .ask: .ask
        case .profilesOff: .activate(nil)
        case let .profile(id): .activate(id)
        }
    }

    /// As the app's menus say it: "Do nothing", "Ask what to do", "Turn profiles off", "Turn on Presenting".
    func title(_ library: RuleLibrary) -> String {
        switch self {
        case .nothing: "Do nothing"
        case .ask: "Ask what to do"
        case .profilesOff: "Turn profiles off"
        case let .profile(id): "Turn on " + (library.profile(id)?.name ?? "a profile that’s gone")
        }
    }

    /// In a sentence: "does nothing", "asks what to do", "turns every profile off", "turns on Presenting".
    func phrase(_ library: RuleLibrary) -> String {
        switch self {
        case .nothing: "does nothing"
        case .ask: "asks what to call it and what joining it does"
        case .profilesOff: "turns every profile off"
        case let .profile(id): "turns on " + (library.profile(id)?.name ?? "a profile that’s gone")
        }
    }

    func item(_ library: RuleLibrary) -> LibraryJoinItem {
        switch self {
        case .nothing: LibraryJoinItem(action: "nothing", title: title(library))
        case .ask: LibraryJoinItem(action: "ask", title: title(library))
        case .profilesOff: LibraryJoinItem(action: "profilesOff", title: title(library))
        case let .profile(id): LibraryJoinItem(action: "profile", profileID: id, profileName: library.profile(id)?.name, title: title(library))
        }
    }
}

/// What joining a network should do, as it was typed: the profile not looked up yet.
enum LibraryJoinRequest: Equatable, Sendable {
    case nothing, ask, profilesOff
    case profile(String)

    /// From --profile, --profiles-off and --nothing, and --ask when it's offered. Nil when none was given.
    static func read(_ input: CommandInput, offersAsk: Bool) throws -> LibraryJoinRequest? {
        let names = ["profile", "profiles-off", "nothing"] + (offersAsk ? ["ask"] : [])
        switch try input.oneOf(names) {
        case "profile":
            let name = input.string("profile") ?? ""
            return LibraryProfiles.meansNone(name) ? .profilesOff : .profile(name)
        case "profiles-off": return .profilesOff
        case "nothing": return .nothing
        case "ask": return .ask
        default: return nil
        }
    }

    func resolved(in library: RuleLibrary) throws -> LibraryJoinChoice {
        switch self {
        case .nothing: .nothing
        case .ask: .ask
        case .profilesOff: .profilesOff
        case let .profile(name): .profile(try LibraryTool.profile(name, in: library).id)
        }
    }
}

/// What the networks commands share.
enum LibraryNetworks {
    static func item(_ network: KnownNetwork, library: RuleLibrary) -> LibraryNetworkItem {
        LibraryNetworkItem(id: network.id, name: network.name, wifiName: network.wifiName, whenJoined: LibraryJoinChoice(network.action).item(library),
                           isCurrent: library.currentNetworkID == network.id, firstSeen: network.firstSeen, lastSeen: network.lastSeen)
    }

    /// "When the Mac joins a network GuardDog hasn’t seen, GuardDog turns on Presenting."
    static func unknownText(_ choice: LibraryJoinChoice, library: RuleLibrary) -> String {
        switch choice {
        case .ask: "When the Mac joins a network GuardDog hasn’t seen, an alert asks what to call it and what joining it does."
        default: "When the Mac joins a network GuardDog hasn’t seen, GuardDog \(choice.phrase(library))."
        }
    }
}

extension ToolCommands {
    /// `networks list`: the Networks page.
    public struct NetworksList: ToolCommand {
        public static let spec = CommandSpec(
            ["networks", "list"], topic: .profiles, summary: "List the networks GuardDog knows, and what joining each does",
            discussion: "GuardDog’s network filter notes each network the Mac joins, by its router’s hardware address. Name a network "
                + "by its name, its Wi-Fi name or its router’s address. Wi-Fi names come from GuardDog Helper, with Settings ▸ "
                + "Profiles & Networks ▸ Name networks by their Wi-Fi name on.",
            examples: [CommandExample("guarddog networks", "The networks, and the one the Mac is on"),
                       CommandExample("guarddog networks list --json", "The same, as JSON")],
            json: "{\"currentNetworkID\", \"unknownNetwork\": {\"action\", \"profileID\", \"profileName\", \"title\"}, \"networks\": [{\"id\" "
                + "(the router’s address), \"name\", \"wifiName\", \"whenJoined\" (as unknownNetwork), \"isCurrent\", \"firstSeen\", "
                + "\"lastSeen\"}]}; an action is nothing, ask, profilesOff or profile.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let networks = library.networks.sorted { $0.lastSeen > $1.lastSeen }
            let unknown = LibraryJoinChoice(settings.unknownNetwork)
            let value = LibraryNetworkList(currentNetworkID: library.currentNetwork?.id, unknownNetwork: unknown.item(library),
                                           networks: networks.map { LibraryNetworks.item($0, library: library) })
            context.output.show(value, text(networks, unknown: unknown, library: library, context: context))
        }

        private func text(_ networks: [KnownNetwork], unknown: LibraryJoinChoice, library: RuleLibrary, context: CommandContext) -> String {
            let style = context.output.style
            let now = library.currentNetwork.map { style.bold($0.name) } ?? "a network GuardDog can’t tell apart (no router, or a VPN)"
            var lines = ["Now on: \(now)", "On a network GuardDog hasn’t seen: \(unknown.title(library))", ""]
            guard !networks.isEmpty else {
                lines.append("GuardDog doesn’t know any networks yet: its network filter notes each one the Mac joins, by its router.")
                return lines.joined(separator: "\n")
            }
            let table = TextTable([.init(""), .init("Name"), .init("Wi-Fi name"), .init("Router"), .init("When joined"), .init("Last joined")],
                                  rows: networks.map { network in
                [network.id == library.currentNetworkID ? "*" : "", network.name, network.wifiName ?? "", network.id,
                 LibraryJoinChoice(network.action).title(library), LibraryTool.ago(network.lastSeen, now: context.now, timeZone: context.timeZone)]
            })
            lines.append(table.render(style: style) { row, column, text in
                networks[row].id == library.currentNetworkID && column <= 1 ? style.green(text) : text
            })
            if library.currentNetwork != nil { lines.append("* The Mac is on it now.") }
            return lines.joined(separator: "\n")
        }
    }

    /// `networks set`: the When Joined menu on the Networks page.
    public struct NetworksSet: ToolCommand {
        public static let spec = CommandSpec(
            ["networks", "set"], topic: .profiles, summary: "Choose what joining a network does: which profile it turns on, if any",
            discussion: "When the Mac joins the network, GuardDog turns the profile on (--profile), turns every profile off "
                + "(--profiles-off), or does nothing (--nothing). When the Mac is on it now, the change happens at once.",
            usage: "<network> --profile <profile>|--profiles-off|--nothing",
            arguments: [.required("network", "The network, by name, Wi-Fi name or router address")],
            options: [.value("profile", "<profile>", "Turn this profile on when the Mac joins it"),
                      .flag("profiles-off", "Turn every profile off when the Mac joins it"),
                      .flag("nothing", "Do nothing when the Mac joins it")],
            examples: [CommandExample("guarddog networks set \"Corner Café\" --profile \"Public Wi-Fi\"", "Turn Public Wi-Fi on at the café"),
                       CommandExample("guarddog networks set Home --profiles-off", "Turn every profile off at home")],
            changes: true,
            json: "{\"changed\", \"network\"}: the network as “networks list” writes it.")

        var target: String
        var request: LibraryJoinRequest

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            guard let request = try LibraryJoinRequest.read(input, offersAsk: false) else {
                throw CommandLineError(.misuse, "Say what joining it does: --profile <profile>, --profiles-off or --nothing.", command: Self.spec.path)
            }
            self.request = request
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let network = try LibraryTool.network(target, in: library.networks)
            let choice = try request.resolved(in: library)
            let quoted = LibraryTool.quoted(network.name)
            guard choice.networkAction != network.action else {
                context.output.show(LibraryNetworkChange(changed: false, network: LibraryNetworks.item(network, library: library)),
                                    "Joining \(quoted) already \(choice.phrase(library)).")
                return
            }
            var edited = network
            edited.action = choice.networkAction
            let value = LibraryNetworkChange(changed: true, network: LibraryNetworks.item(edited, library: library))
            let isCurrent = library.currentNetworkID == network.id
            if context.isDryRun {
                let now = isCurrent && choice != .nothing ? ", and do it now, as the Mac is on it" : ""
                context.output.wouldChange("set what joining \(quoted) does to “\(choice.title(library))”\(now)", value)
                return
            }
            try await filter.perform(.saveNetwork(edited))
            var text = "Joining \(quoted) now \(choice.phrase(library))."
            if isCurrent, case let .activate(profile) = edited.action, try await filter.settings().activeProfileID == profile {
                text += " The Mac is on it, so " + (library.profile(profile).map { "\($0.name) is on now." } ?? "every profile is off now.")
            }
            context.output.show(value, text)
        }
    }

    /// `networks unknown`: Settings ▸ Profiles & Networks ▸ On a network GuardDog hasn't seen.
    public struct NetworksUnknown: ToolCommand {
        public static let spec = CommandSpec(
            ["networks", "unknown"], topic: .profiles, summary: "Show or choose what happens on a network GuardDog hasn’t seen",
            discussion: "With nothing given, says what happens. --ask shows a New Network alert the first time the Mac joins a "
                + "network, asking what to call it and what joining it does; --profile turns a profile on, --profiles-off turns "
                + "every profile off, and --nothing does nothing. GuardDog notes the network either way.",
            usage: "[--ask|--profile <profile>|--profiles-off|--nothing]",
            options: [.flag("ask", "Ask what to call it and what joining it does"),
                      .value("profile", "<profile>", "Turn this profile on"),
                      .flag("profiles-off", "Turn every profile off"),
                      .flag("nothing", "Do nothing")],
            examples: [CommandExample("guarddog networks unknown", "Say what happens on a network GuardDog hasn’t seen"),
                       CommandExample("guarddog networks unknown --profile \"Public Wi-Fi\"", "Turn Public Wi-Fi on at networks not seen before")],
            changes: true,
            json: "{\"unknownNetwork\": {\"action\", \"profileID\", \"profileName\", \"title\"}}, with \"changed\" when one was given.")

        var request: LibraryJoinRequest?

        public init(_ input: CommandInput) throws {
            request = try LibraryJoinRequest.read(input, offersAsk: true)
        }

        struct State: Codable, Equatable, Sendable {
            var changed: Bool?
            var unknownNetwork: LibraryJoinItem
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            var settings = try await filter.settings()
            let current = LibraryJoinChoice(settings.unknownNetwork)
            guard let request else {
                context.output.show(State(unknownNetwork: current.item(library)), LibraryNetworks.unknownText(current, library: library))
                return
            }
            let choice = try request.resolved(in: library)
            guard choice != current else {
                context.output.show(State(changed: false, unknownNetwork: choice.item(library)),
                                    "That’s already so. " + LibraryNetworks.unknownText(choice, library: library))
                return
            }
            if context.isDryRun {
                context.output.wouldChange("set what happens on a network GuardDog hasn’t seen to “\(choice.title(library))”",
                                           State(changed: true, unknownNetwork: choice.item(library)))
                return
            }
            settings.unknownNetwork = choice.unknownAction
            try await filter.perform(.setSettings(settings))
            context.output.show(State(changed: true, unknownNetwork: choice.item(library)), LibraryNetworks.unknownText(choice, library: library))
        }
    }

    /// `networks rename`: Rename on the Networks page.
    public struct NetworksRename: ToolCommand {
        public static let spec = CommandSpec(
            ["networks", "rename"], topic: .profiles, summary: "Rename a network",
            arguments: [.required("network", "The network, by name, Wi-Fi name or router address"), .required("name", "Its new name")],
            examples: [CommandExample("guarddog networks rename \"Network 34:56\" Office", "Call a network GuardDog named for its router “Office”")],
            changes: true,
            json: "{\"changed\", \"network\"}: the network as “networks list” writes it.")

        var target: String
        var name: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            name = try LibraryTool.newName(input.arguments[1], what: "network", usage: "guarddog networks rename <network> <name>")
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let network = try LibraryTool.network(target, in: library.networks)
            guard network.name != name else {
                context.output.show(LibraryNetworkChange(changed: false, network: LibraryNetworks.item(network, library: library)),
                                    "The network is already named “\(name)”.")
                return
            }
            if LibraryTool.isTaken(name, among: library.networks.filter { $0.id != network.id }.map(\.name)) {
                throw CommandLineError(.failure, "There’s a network named “\(name)” already: give this one another name.")
            }
            var edited = network
            edited.name = name
            let value = LibraryNetworkChange(changed: true, network: LibraryNetworks.item(edited, library: library))
            if context.isDryRun {
                context.output.wouldChange("rename “\(network.name)” to “\(name)”", value)
                return
            }
            try await filter.perform(.saveNetwork(edited))
            context.output.show(value, "Renamed “\(network.name)” to “\(name)”.")
        }
    }

    /// `networks forget`: Forget… on the Networks page.
    public struct NetworksForget: ToolCommand {
        public static let spec = CommandSpec(
            ["networks", "forget"], topic: .profiles, summary: "Forget networks",
            discussion: "When the Mac joins a network again after it’s forgotten, GuardDog treats it as a network it hasn’t seen "
                + "(see “guarddog networks unknown”).",
            arguments: [.variadic("network", "The networks, by name, Wi-Fi name or router address")],
            examples: [CommandExample("guarddog networks forget \"Corner Café\"", "Forget the café’s network, after asking"),
                       CommandExample("guarddog networks forget a4:2b:b0:12:34:56 --yes", "Forget a network by its router, without asking")],
            asksFirst: true,
            json: "{\"forgotten\": [the networks as “networks list” writes them]}.")

        var targets: [String]

        public init(_ input: CommandInput) throws {
            targets = input.arguments
        }

        struct Forgotten: Codable, Equatable, Sendable {
            var forgotten: [LibraryNetworkItem]
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let library = try await filter.library()
            let networks = try LibraryTool.networks(targets, in: library.networks)
            let value = Forgotten(forgotten: networks.map { LibraryNetworks.item($0, library: library) })
            let what = networks.count == 1 ? LibraryTool.quoted(networks[0].name) : "\(networks.count) networks"
            if context.isDryRun {
                context.output.wouldChange("forget \(what)", value)
                return
            }
            try context.confirm("Forget \(what)?")
            try await filter.perform(.forgetNetworks(networks.map(\.id)))
            let names = CommandLineTool.list(networks.map { LibraryTool.quoted($0.name) })
            context.output.show(value, "Forgot \(names). When the Mac joins \(networks.count == 1 ? "it" : "one") again, GuardDog treats it as a "
                                + "network it hasn’t seen.")
        }
    }
}

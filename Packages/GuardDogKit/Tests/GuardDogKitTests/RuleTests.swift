import Foundation
import Testing
@testable import GuardDogKit

/// Connections for the rule tests: an incoming one's port is this Mac's.
enum RuleFixtures {
    static let safari = SampleTraffic.safari
    static let webKit = SampleTraffic.webKitNetworking
    static let terminal = SampleTraffic.terminal
    static let curl = SampleTraffic.curl
    static let mail = SampleTraffic.mail
    static let syncTool = SampleTraffic.syncTool
    static let softwareUpdate = SampleTraffic.softwareUpdate
    static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    static func flow(app: ProcessIdentity = safari, via: ProcessIdentity? = nil, host: String? = "www.example.com",
                     address: String = "192.0.2.10", port: UInt16 = 443, direction: FlowDirection = .outgoing,
                     transport: TransportProtocol = .tcp, instance: ProcessInstance? = nil, user: UInt32? = 501) -> FlowFacts {
        let incoming = direction == .incoming
        return FlowFacts(id: UUID(), started: t0, direction: direction, transport: transport,
                         remote: NetworkEndpoint(address: address, port: incoming ? 51_000 : port),
                         local: NetworkEndpoint(address: "192.168.1.5", port: incoming ? port : 50_000), remoteHostname: host,
                         app: app, via: via, pid: 400, appInstance: instance, userID: user)
    }

    static func rule(_ process: ProcessMatch = .program(ProgramMatch(identity: safari)), _ remote: RemoteMatch = .any,
                     action: RuleAction = .allow, direction: DirectionMatch = .outgoing, ports: PortSet = .any,
                     transport: TransportProtocol? = nil, priority: RulePriority = .normal, created: Date = t0,
                     lifetime: RuleLifetime = .forever) -> Rule {
        Rule(process: process, direction: direction, remote: remote, ports: ports, transport: transport, action: action,
             priority: priority, lifetime: lifetime, created: created)
    }
}

struct RuleMatchingTests {
    typealias F = RuleFixtures

    @Test("a domain covers itself and every name under it, and nothing that merely ends the same way")
    func domains() {
        let rule = F.rule(.any, .domains(["Example.COM."]))
        #expect(rule.matchScore(F.flow(host: "example.com")) != nil)
        #expect(rule.matchScore(F.flow(host: "a.b.example.com")) != nil)
        #expect(rule.matchScore(F.flow(host: "notexample.com")) == nil)
        #expect(rule.matchScore(F.flow(host: "example.com.evil.net")) == nil)
        #expect(rule.matchScore(F.flow(host: nil)) == nil)
        #expect(F.rule(.any, .domains(["*.example.com"])).matchScore(F.flow(host: "www.example.com")) != nil)
    }

    @Test("a host matches only itself")
    func hosts() {
        let rule = F.rule(.any, .hosts(["www.example.com"]))
        #expect(rule.matchScore(F.flow(host: "www.example.com")) == RemoteScore.exact)
        #expect(rule.matchScore(F.flow(host: "a.www.example.com")) == nil)
        #expect(rule.matchScore(F.flow(host: "example.com")) == nil)
    }

    @Test("addresses, ranges and networks, IPv4 and IPv6, never mixed")
    func addresses() {
        let v4 = F.rule(.any, .addresses(["192.0.2.0/24"]))
        #expect(v4.matchScore(F.flow(address: "192.0.2.200")) == RemoteScore.range(openBits: 8))
        #expect(v4.matchScore(F.flow(address: "192.0.3.1")) == nil)
        #expect(v4.matchScore(F.flow(address: "::ffff:192.0.2.9")) != nil)
        #expect(v4.matchScore(F.flow(address: "2001:db8::1")) == nil)
        let v6 = F.rule(.any, .addresses(["2001:db8::/32"]))
        #expect(v6.matchScore(F.flow(address: "2001:db8:ffff::1")) != nil)
        #expect(v6.matchScore(F.flow(address: "2001:db9::1")) == nil)
        let range = F.rule(.any, .addresses(["198.51.100.10-198.51.100.20"]))
        #expect(range.matchScore(F.flow(address: "198.51.100.10")) != nil)
        #expect(range.matchScore(F.flow(address: "198.51.100.20")) != nil)
        #expect(range.matchScore(F.flow(address: "198.51.100.21")) == nil)
        #expect(F.rule(.any, .addresses(["198.51.100.7"])).matchScore(F.flow(address: "198.51.100.7")) == RemoteScore.exact)
        #expect(F.rule(.any, .addresses(["198.51.100.7/32"])).matchScore(F.flow(address: "198.51.100.7")) == RemoteScore.exact)
    }

    @Test("address patterns that aren't are refused")
    func badPatterns() {
        for text in ["", "300.1.1.1", "192.0.2.0/33", "2001:db8::/129", "10.0.0.9-10.0.0.1", "10.0.0.1-2001:db8::1", "example.com"] {
            #expect(AddressPattern(text) == nil, "\(text)")
        }
        #expect(AddressPattern("10.0.0.0/8")?.openBits == 24)
        #expect(AddressPattern("10.0.0.1-10.0.0.50")?.openBits == 6)
        #expect(AddressPattern("0.0.0.0/0")?.contains(IPAddress("8.8.4.4")!) == true)
    }

    @Test("the local network, multicast, broadcast and Bonjour")
    func kinds() {
        #expect(F.rule(.any, .localNetwork).matchScore(F.flow(address: "192.168.1.20")) != nil)
        #expect(F.rule(.any, .localNetwork).matchScore(F.flow(address: "fe80::1")) != nil)
        #expect(F.rule(.any, .localNetwork).matchScore(F.flow(address: "192.0.2.1")) == nil)
        #expect(F.rule(.any, .multicast).matchScore(F.flow(address: "239.255.255.250")) != nil)
        #expect(F.rule(.any, .broadcast).matchScore(F.flow(address: "255.255.255.255")) != nil)
        #expect(F.rule(.any, .bonjour).matchScore(F.flow(address: "224.0.0.251")) != nil)
        #expect(F.rule(.any, .bonjour).matchScore(F.flow(address: "ff02::fb")) != nil)
        #expect(F.rule(.any, .bonjour).matchScore(F.flow(address: "239.255.255.250")) == nil)
    }

    @Test("ports are the server's for outgoing connections and this Mac's for incoming ones")
    func ports() {
        let ssh = F.rule(.any, direction: .incoming, ports: .single(22))
        #expect(ssh.matchScore(F.flow(address: "192.168.1.20", port: 22, direction: .incoming)) != nil)
        #expect(ssh.matchScore(F.flow(address: "192.168.1.20", port: 22, direction: .outgoing)) == nil)
        let web = F.rule(.any, ports: PortSet(parsing: "80, 443, 8000-8100")!)
        #expect(web.matchScore(F.flow(port: 8080)) != nil)
        #expect(web.matchScore(F.flow(port: 8443)) == nil)
        #expect(PortSet(parsing: "80-")?.isAny != true)
        #expect(PortSet(parsing: "") == .any)
        #expect(PortSet(parsing: "443-80") == nil)
        #expect(PortSet(parsing: "80,443")?.count == 2)
    }

    @Test("protocol and direction")
    func protocolAndDirection() {
        #expect(F.rule(.any, transport: .udp).matchScore(F.flow(transport: .tcp)) == nil)
        #expect(F.rule(.any, transport: .udp).matchScore(F.flow(transport: .udp)) != nil)
        #expect(F.rule(.any, direction: .both).matchScore(F.flow(direction: .incoming)) != nil)
        #expect(F.rule(.any, direction: .incoming).matchScore(F.flow(direction: .outgoing)) == nil)
    }

    @Test("a program rule matches by signature, or by path when the check is off; a via rule only through that process")
    func programs() {
        let safari = F.rule(.program(ProgramMatch(identity: F.safari)))
        #expect(safari.matchScore(F.flow(app: F.safari, via: F.webKit)) != nil)
        var moved = F.safari
        moved.path = "/Users/Shared/Safari.app/Contents/MacOS/Safari"
        #expect(safari.matchScore(F.flow(app: moved)) != nil, "same signature, another place")
        var resigned = F.syncTool
        resigned.cdhash = "changed"
        let sync = F.rule(.program(ProgramMatch(identity: F.syncTool)))
        #expect(sync.matchScore(F.flow(app: resigned)) == nil, "ad hoc code that changed is another program")
        let syncByPath = F.rule(.program(ProgramMatch(identity: F.syncTool, checksIdentity: false)))
        #expect(syncByPath.matchScore(F.flow(app: resigned)) != nil)
        let throughCurl = F.rule(.program(ProgramMatch(identity: F.terminal, via: F.curl)))
        #expect(throughCurl.matchScore(F.flow(app: F.terminal, via: F.curl)) != nil)
        #expect(throughCurl.matchScore(F.flow(app: F.terminal)) == nil)
        #expect(F.rule(.program(ProgramMatch(identity: F.terminal))).matchScore(F.flow(app: F.terminal, via: F.curl)) != nil)
    }

    @Test("macOS services leave out macOS's apps and its general-purpose tools; signed processes leave out ad hoc code")
    func broadProcesses() {
        let services = F.rule(.macOSServices)
        #expect(services.matchScore(F.flow(app: F.softwareUpdate)) != nil)
        #expect(services.matchScore(F.flow(app: F.curl)) == nil)
        #expect(services.matchScore(F.flow(app: F.terminal, via: F.curl)) == nil)
        #expect(services.matchScore(F.flow(app: F.mail)) == nil, "Mail is in /System/Applications")
        #expect(services.matchScore(F.flow(app: F.syncTool)) == nil)
        #expect(F.rule(.macOS).matchScore(F.flow(app: F.mail)) != nil)
        #expect(F.rule(.anySigned).matchScore(F.flow(app: F.syncTool)) == nil)
        #expect(F.rule(.anySigned).matchScore(F.flow(app: F.safari, via: F.webKit)) != nil)
        #expect(F.rule(.any).matchScore(F.flow(app: .unknown)) != nil)
    }

    @Test("what a rule says, in a sentence")
    func sentences() {
        let rule = F.rule(.program(ProgramMatch(identity: F.safari)), .domains(["example.com"]), ports: .single(443), transport: .tcp)
        #expect(rule.sentence == "Allow Safari to connect to example.com on TCP port 443")
        #expect(F.rule(.any, action: .deny).sentence == "Deny any process to connect to any server")
        #expect(F.rule(.macOSServices, .localNetwork, direction: .incoming).sentence == "Allow the local network to connect to macOS services")
    }

    @Test("giving rules another process keeps the rest, and a rule about that app already as it is: catches a process connecting for the old app kept, or the signature check lost")
    func givingProcess() {
        var rule = F.rule(.program(ProgramMatch(identity: F.safari, via: F.webKit, checksIdentity: false)), .domains(["example.com"]),
                          action: .deny, ports: .single(443), transport: .tcp)
        rule.groupID = UUID()
        let mail = rule.giving(.program(ProgramMatch(identity: F.mail)))
        #expect(mail.process == .program(ProgramMatch(identity: F.mail, checksIdentity: false)))
        #expect(mail.id == rule.id && mail.remote == rule.remote && mail.action == .deny && mail.ports == rule.ports && mail.groupID == rule.groupID)
        #expect(rule.giving(.program(ProgramMatch(identity: F.safari))) == rule)
        #expect(rule.giving(.anySigned).process == .anySigned)
        #expect(F.rule(.any).giving(.program(ProgramMatch(identity: F.mail))).process == .program(ProgramMatch(identity: F.mail)))
    }
}

/// Which rule decides when several match: the first difference in the precedence order.
/// A rule about an app covers the app's other programs by the same developer: GuardDog names them all by the app.
struct AppProgramsTests {
    typealias F = RuleFixtures
    static let browserApp = "/Applications/Example Browser.app"
    static let helperPath = "/Contents/Frameworks/Example Browser Framework.framework/Versions/159.0.8154.59/Helpers/"
        + "Example Browser Helper (Network).app/Contents/MacOS/Example Browser Helper (Network)"

    static func browser(_ app: String = browserApp) -> ProcessIdentity {
        ProcessIdentity(signingID: "com.example.Browser", teamID: "EXAMPLE123", signer: .developerID, path: app + "/Contents/MacOS/Example Browser",
                        cdhash: "a1", bundleID: "com.example.Browser")
    }

    static func helper(_ app: String = browserApp) -> ProcessIdentity {
        ProcessIdentity(signingID: "com.example.Browser.helper", teamID: "EXAMPLE123", signer: .developerID, path: app + helperPath, cdhash: "b2",
                        bundleID: "com.example.Browser.helper")
    }

    @Test("a rule for a browser covers its helper app's connections, which GuardDog names by the browser: catches being asked anyway")
    func appCoversItsHelper() throws {
        let https = F.rule(.program(ProgramMatch(identity: Self.browser())), .any, action: .allow, ports: .single(443), transport: .tcp)
        let compiled = CompiledRules([https])
        #expect(Self.helper().displayName == "Example Browser")
        #expect(compiled.decide(F.flow(app: Self.helper(), host: "accounts.example.com"))?.rule.id == https.id)
        #expect(compiled.decide(F.flow(app: Self.helper(), host: "accounts.example.com", transport: .udp)) == nil, "the rule's protocol still counts")
        // With the filter: no alert.
        let core = FilterCore(rules: [https], settings: FilterSettings(mode: .ask, hasChosenMode: true), environment: FixedEnvironment(),
                              clock: { F.t0 })
        #expect(core.decide(F.flow(app: Self.helper(), host: "accounts.example.com"), presenter: .helper)
            == .allow(FlowVerdict(.allowed, .rule, rule: https.id)))
    }

    @Test("the app a rule covers is found by scanning the path's bytes, and is the app GuardDog names the program by")
    func appPathScanned() {
        for path in [Self.browserApp + Self.helperPath, "/Applications/Safari.app/Contents/MacOS/Safari", "/usr/bin/curl", "/Applications/Foo.appx/bin/x",
                     "/Applications/.app/x/Bar.app/y", "/Applications/Foo.app", "/Applications/Foo.app.bundle/Contents/MacOS/Foo", "/a.app/b.app/c",
                     "/Applications/Café ☕️.app/Contents/MacOS/Café", "a.app", ".app", "/x/.app", ""] {
            let scanned = ProcessIdentity.outermostAppLength(path).map { String(decoding: path.utf8.prefix($0), as: UTF8.self) }
            #expect(scanned == ProcessIdentity.outermostApp(forExecutable: path), "\(path)")
        }
        #expect(Self.helper().appKey == "EXAMPLE123@/Applications/Example Browser.app")
    }

    @Test("a rule for the helper covers the app itself, and a copy of the app elsewhere still matches by the program's own signature")
    func helperCoversTheApp() {
        let deny = F.rule(.program(ProgramMatch(identity: Self.helper())), .any, action: .deny)
        let compiled = CompiledRules([deny])
        #expect(compiled.decide(F.flow(app: Self.browser()))?.rule.id == deny.id)
        let copy = "/Users/someone/Downloads/Example Browser.app"
        #expect(compiled.decide(F.flow(app: Self.helper(copy)))?.rule.id == deny.id, "the same program, signed the same way")
        #expect(compiled.decide(F.flow(app: Self.browser(copy))) == nil, "another program of another copy")
    }

    @Test("only the same developer's programs, of the same app, signed so the developer is known; never Apple's, nor a path rule")
    func onlyTheSameDevelopersApp() {
        let rule = F.rule(.program(ProgramMatch(identity: Self.browser())), .any, action: .allow)
        var stranger = Self.helper()
        stranger.teamID = "ZZZZZ99999"
        #expect(!rule.process.matches(app: stranger, via: nil), "another developer's program inside the app")
        var adHoc = Self.helper()
        adHoc.signer = .adHoc
        adHoc.teamID = nil
        #expect(!rule.process.matches(app: adHoc, via: nil))
        let other = ProcessIdentity(signingID: "com.example.Browser.helper", teamID: "EXAMPLE123", signer: .developerID,
                                    path: "/Applications/Example Drive.app/Contents/MacOS/Helper", cdhash: "c3")
        #expect(!rule.process.matches(app: other, via: nil), "the same developer's other app")
        #expect(rule.process.matches(app: Self.helper(), via: nil))
        let xcode = ProcessIdentity(signingID: "com.apple.dt.Xcode", teamID: nil, signer: .apple, path: "/Applications/Xcode.app/Contents/MacOS/Xcode",
                                    cdhash: "d4")
        let git = ProcessIdentity(signingID: "com.apple.git", teamID: nil, signer: .apple, path: "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
                                  cdhash: "e5")
        let allowXcode = F.rule(.program(ProgramMatch(identity: xcode)), .any, action: .allow)
        #expect(CompiledRules([allowXcode]).decide(F.flow(app: git)) == nil, "Xcode's general-purpose tools stay apart")
        let byPath = F.rule(.program(ProgramMatch(identity: Self.browser(), checksIdentity: false)), .any, action: .allow)
        #expect(CompiledRules([byPath]).decide(F.flow(app: Self.helper())) == nil, "a rule by path is about that path")
    }
}

struct PrecedenceTests {
    typealias F = RuleFixtures

    /// The rule that decides `facts` among `rules`.
    func winner(_ rules: [Rule], _ facts: FlowFacts = F.flow()) -> Rule? {
        CompiledRules(rules).decide(facts)?.rule
    }

    @Test("priority first: override, then high, then normal, whatever else")
    func priority() {
        let exactAllow = F.rule(.program(ProgramMatch(identity: F.safari)), .hosts(["www.example.com"]))
        let highDeny = F.rule(.any, action: .deny, direction: .both, priority: .high)
        #expect(winner([exactAllow, highDeny])?.id == highDeny.id)
        let override = F.rule(.program(ProgramMatch(identity: F.safari)), action: .allow, direction: .both, priority: .override)
        #expect(winner([exactAllow, highDeny, override])?.id == override.id)
    }

    @Test("then the remote: exact host, then address range (narrower first), then domain (more labels first), then kinds, then any")
    func remote() {
        let any = F.rule(.program(ProgramMatch(identity: F.safari, via: F.webKit)), action: .deny)
        let domain = F.rule(.any, .domains(["example.com"]), action: .allow)
        let longerDomain = F.rule(.any, .domains(["www.example.com"]), action: .deny)
        let wideRange = F.rule(.any, .addresses(["192.0.0.0/8"]), action: .allow)
        let narrowRange = F.rule(.any, .addresses(["192.0.2.0/24"]), action: .deny)
        let host = F.rule(.any, .hosts(["www.example.com"]), action: .allow)
        let facts = F.flow(via: F.webKit)
        #expect(winner([any, domain], facts)?.id == domain.id, "a domain beats any server, even for a broader process")
        #expect(winner([any, domain, longerDomain], facts)?.id == longerDomain.id)
        #expect(winner([any, domain, longerDomain, wideRange], facts)?.id == wideRange.id, "any range beats any domain")
        #expect(winner([any, domain, longerDomain, wideRange, narrowRange], facts)?.id == narrowRange.id)
        #expect(winner([any, domain, longerDomain, wideRange, narrowRange, host], facts)?.id == host.id)
        let local = F.rule(.any, .localNetwork, action: .deny)
        let bonjour = F.rule(.any, .bonjour, action: .allow)
        let multicast = F.rule(.any, .multicast, action: .deny)
        let mdns = F.flow(host: nil, address: "224.0.0.251", port: 5353, transport: .udp)
        #expect(winner([F.rule(.any, action: .deny), multicast, bonjour], mdns)?.id == bonjour.id)
        #expect(winner([F.rule(.any, action: .deny), local], F.flow(host: nil, address: "192.168.1.9"))?.id == local.id)
    }

    @Test("then fewer ports, then a named protocol")
    func portsAndProtocol() {
        let anyPort = F.rule(.any, .domains(["example.com"]), action: .deny)
        let twoPorts = F.rule(.any, .domains(["example.com"]), action: .allow, ports: PortSet(parsing: "80,443")!)
        let onePort = F.rule(.any, .domains(["example.com"]), action: .deny, ports: .single(443))
        #expect(winner([anyPort, twoPorts])?.id == twoPorts.id)
        #expect(winner([anyPort, twoPorts, onePort])?.id == onePort.id)
        let tcp = F.rule(.any, .domains(["example.com"]), action: .allow, ports: .single(443), transport: .tcp)
        #expect(winner([anyPort, twoPorts, onePort, tcp])?.id == tcp.id)
    }

    @Test("then the process: through a process, then a program, then macOS, then signed, then any")
    func process() {
        let facts = F.flow(app: F.terminal, via: F.curl)
        let any = F.rule(.any, action: .deny)
        let signed = F.rule(.anySigned, action: .allow)
        let macOS = F.rule(.macOS, action: .deny)
        let program = F.rule(.program(ProgramMatch(identity: F.terminal)), action: .allow)
        let through = F.rule(.program(ProgramMatch(identity: F.terminal, via: F.curl)), action: .deny)
        #expect(winner([any, signed], facts)?.id == signed.id)
        #expect(winner([any, signed, macOS], facts)?.id == macOS.id)
        #expect(winner([any, signed, macOS, program], facts)?.id == program.id)
        #expect(winner([any, signed, macOS, program, through], facts)?.id == through.id)
    }

    @Test("then one direction over both, then deny over ask over allow, then the newer rule")
    func lastTieBreakers() {
        let both = F.rule(.any, action: .deny, direction: .both)
        let outgoing = F.rule(.any, action: .allow)
        #expect(winner([both, outgoing])?.id == outgoing.id)
        let allow = F.rule(.any, action: .allow, created: F.t0 + 10)
        let ask = F.rule(.any, action: .ask)
        let deny = F.rule(.any, action: .deny)
        #expect(winner([allow, ask])?.id == ask.id)
        #expect(winner([allow, ask, deny])?.id == deny.id)
        let older = F.rule(.any, action: .allow, created: F.t0)
        let newer = F.rule(.any, action: .allow, created: F.t0 + 60)
        #expect(winner([older, newer])?.id == newer.id)
        #expect(winner([newer, older])?.id == newer.id)
    }

    @Test("a rule's best-matching entry is what ranks: a rule naming a host and its domain ranks as the host")
    func bestEntry() {
        let both = F.rule(.any, .domains(["example.com", "www.example.com"]), action: .allow)
        let other = F.rule(.any, .domains(["www.example.com"]), action: .deny, created: F.t0 - 10)
        // Same labels; deny ranks before allow.
        #expect(winner([both, other])?.id == other.id)
        let matches = CompiledRules([both, other]).matching(F.flow())
        #expect(matches.map(\.rule.id) == [other.id, both.id])
    }

    @Test("disabled rules never match")
    func disabled() {
        var deny = F.rule(.any, action: .deny)
        deny.isEnabled = false
        #expect(winner([deny]) == nil)
    }

    @Test("the index finds what going through every rule finds, for thousands of random rules and connections")
    func indexAgreesWithBruteForce() {
        var random = SplitMix64(seed: 42)
        let apps = [F.safari, F.mail, F.terminal, F.syncTool, F.softwareUpdate]
        let hosts = ["www.example.com", "example.com", "a.b.example.org", "cdn.example.net", "example.org", nil]
        let addresses = ["192.0.2.10", "192.0.2.77", "198.51.100.3", "192.168.1.20", "2001:db8::5", "224.0.0.251", "255.255.255.255"]
        func pick<T>(_ list: [T]) -> T { list[Int(random.next(in: 0...UInt64(list.count - 1)))] }
        var rules: [Rule] = []
        for index in 0..<2_000 {
            let process: ProcessMatch = switch random.next(in: 0...5) {
            case 0: .any
            case 1: .anySigned
            case 2: .macOSServices
            case 3: .program(ProgramMatch(identity: pick(apps), checksIdentity: random.next(in: 0...3) > 0))
            default: .program(ProgramMatch(identity: pick(apps)))
            }
            let remote: RemoteMatch = switch random.next(in: 0...6) {
            case 0: .any
            case 1: .hosts([pick(hosts) ?? "example.com"])
            case 2: .domains([pick(["example.com", "example.org", "b.example.org", "net"])])
            case 3: .addresses([pick(["192.0.2.0/24", "192.0.2.10", "2001:db8::/32", "198.51.100.1-198.51.100.9"])])
            case 4: .localNetwork
            case 5: .bonjour
            default: .multicast
            }
            rules.append(F.rule(process, remote, action: pick([.allow, .deny, .ask]), direction: pick(DirectionMatch.allCases),
                                ports: pick([.any, .single(443), PortSet(parsing: "80,443")!, .single(5353)]),
                                transport: pick([nil, .tcp, .udp]), priority: pick([.normal, .normal, .high]),
                                created: F.t0 + Double(index)))
        }
        let compiled = CompiledRules(rules)
        for _ in 0..<1_000 {
            let facts = F.flow(app: pick(apps), host: pick(hosts), address: pick(addresses), port: pick([443, 80, 5353, 22]),
                               direction: pick(FlowDirection.allCases), transport: pick([.tcp, .udp]))
            let brute = rules.compactMap { rule in rule.matchScore(facts).map { RuleMatch(rule: rule, rank: RuleRank(rule: rule, remoteScore: $0)) } }
                .max { $0.rank < $1.rank }
            #expect(compiled.decide(facts)?.rule.id == brute?.rule.id)
            #expect(compiled.matching(facts).count == rules.count { $0.matchScore(facts) != nil })
        }
    }
}

struct DomainNameTests {
    @Test("the registrable domain, including under two-label suffixes")
    func registrable() {
        #expect(DomainName.registrable("www.example.com") == "example.com")
        #expect(DomainName.registrable("example.com") == "example.com")
        #expect(DomainName.registrable("news.example.co.uk") == "example.co.uk")
        #expect(DomainName.registrable("someone.github.io") == "someone.github.io")
        #expect(DomainName.registrable("localhost") == "localhost")
    }

    @Test("international names are read from Punycode")
    func punycode() {
        #expect(DomainName.isInternational("xn--bcher-kva.example"))
        #expect(!DomainName.isInternational("books.example"))
        #expect(DomainName.unicode("www.xn--bcher-kva.example") == "www.bücher.example")
        #expect(DomainName.unicode("xn--mnchen-3ya.de") == "münchen.de")
        #expect(DomainName.unicode("xn--80ak6aa92e.com") == "аррӏе.com")
        #expect(DomainName.unicode("xn--!!.example") == "xn--!!.example", "unreadable labels stay as they are")
    }
}

struct RuleStoreTests {
    @Test("rules and settings are kept and read back; a damaged file is set aside, not lost")
    func roundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GuardDogKit RuleStore \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RuleStore(directory: directory)
        #expect(store.load().isNew)
        let rules = SampleTraffic.rules(now: RuleFixtures.t0) + [
            RuleFixtures.rule(lifetime: .untilQuit(ProcessInstance(pid: 4, pidVersion: 9), bootSession: "b")),
            RuleFixtures.rule(lifetime: .untilLogout(LoginSession(userID: 501, sessionID: "257"), bootSession: "b")),
        ]
        var settings = FilterSettings(mode: .ask, filterSwitch: .offUntil(RuleFixtures.t0), fallback: .deny, hasChosenMode: true)
        settings.autoAnswer = AutoAnswer(after: 60, action: .deny)
        try store.save(rules: rules)
        try store.save(settings: settings)
        let loaded = store.load()
        #expect(!loaded.isNew && loaded.problems.isEmpty)
        #expect(loaded.rules == rules)
        #expect(loaded.settings == settings)
        #expect(loaded.listUse == nil, "no lists' use kept yet")
        let listUse = [BlocklistUse(list: UUID(), count: 3, alone: 1, last: RuleFixtures.t0)]
        try store.save(listUse: listUse)
        #expect(store.load().listUse == listUse)

        try Data("{ not json".utf8).write(to: store.rulesURL)
        let damaged = store.load()
        #expect(damaged.rules.isEmpty && damaged.problems.count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.contains { $0.hasPrefix("rules damaged ") })
    }

    @Test("settings and rules kept by an earlier version read with defaults for what they lack")
    func earlierVersions() throws {
        let settings = try JSONDecoder().decode(FilterSettings.self, from: Data(#"{"mode":"ask"}"#.utf8))
        #expect(settings.mode == .ask && settings.fallback == .allow && settings.filterSwitch == .on)
        let id = UUID()
        let rule = try JSONDecoder().decode(Rule.self, from: Data(#"{"id":"\#(id.uuidString)","process":{"any":{}},"action":"deny"}"#.utf8))
        #expect(rule.id == id && rule.action == .deny && rule.remote == .any && rule.isEnabled && rule.lifetime == .forever)
    }
}

/// Hide rules: they decide nothing, and keep connections out of the history and the Monitor.
struct HideRuleTests {
    typealias F = RuleFixtures

    @Test("a Hide rule never decides: catches it winning over an Allow or Deny")
    func decidesNothing() throws {
        let hide = F.rule(.any, .domains(["example.com"]), action: .hide, priority: .high)
        let deny = F.rule(.program(ProgramMatch(identity: F.safari)), .any, action: .deny)
        let rules = CompiledRules([hide, deny])
        #expect(rules.decide(F.flow())?.rule.id == deny.id)
        #expect(rules.matching(F.flow()).map(\.rule.id) == [deny.id])
        #expect(CompiledRules([hide]).decide(F.flow()) == nil)
    }

    @Test("a Hide rule covers what it names, while it's enabled and lasts")
    func hides() {
        let hide = F.rule(.any, .domains(["example.com"]), action: .hide)
        var disabled = F.rule(.program(ProgramMatch(identity: F.terminal)), .any, action: .hide)
        disabled.isEnabled = false
        let rules = CompiledRules([hide, disabled])
        #expect(rules.hides(F.flow(host: "cdn.example.com")))
        #expect(!rules.hides(F.flow(host: "example.org")))
        #expect(!rules.hides(F.flow(app: F.terminal, host: "example.org")))
        #expect(!rules.hides(F.flow(host: "cdn.example.com")) { _ in false })
        #expect(rules.hidingRules(F.flow(host: "www.example.com")).map(\.id) == [hide.id])
    }

    @Test("the filter keeps deciding as usual for hidden connections, and says they're hidden")
    func coreHides() {
        let core = FilterCore(rules: [F.rule(.any, .hosts(["www.example.com"]), action: .hide)], settings: FilterSettings(mode: .denySilently),
                              environment: FixedEnvironment(bootSession: "boot-1", sessions: [:]), clock: { F.t0 })
        #expect(core.hides(F.flow()))
        if case .deny = core.decide(F.flow(), presenter: nil) {} else { Issue.record("denied silently, as with no Hide rule") }
    }
}

/// What phase 3 added to the messages and settings.
struct HistoryMessageTests {
    @Test("history questions and answers round-trip")
    func roundTrips() throws {
        let interval = DateInterval(start: Date(timeIntervalSince1970: 1_700_000_000), duration: 3_600)
        let key = HostKey(app: RuleFixtures.safari.key, direction: .outgoing, name: "www.example.com")
        let requests: [FilterRequest] = [.history(HistoryQuery(interval: interval, scope: HistoryScope(apps: ["a"]))),
                                         .chart(ChartQuery(interval: interval, step: 60, scope: HistoryScope(hosts: [key]))),
                                         .log(LogQuery(interval: interval, limit: 50)), .forgetHistory(.everything)]
        for request in requests {
            #expect(try XPCCodec.decode(FilterRequest.self, from: XPCCodec.encode(request)) == request)
        }
        let host = HistoryHost(key: key, app: RuleFixtures.safari, addresses: ["192.0.2.1"], ports: [443], transports: [.tcp], viaNames: [],
                               counts: HistoryCounts(sent: 1, received: 2, connections: 3, denied: 1), ruleIDs: [UUID()],
                               firstSeen: interval.start, lastActivity: interval.end)
        let responses: [FilterResponse] = [.history([host]), .chart([ChartBucket(start: interval.start, counts: host.counts)]), .log([])]
        for response in responses {
            #expect(try XPCCodec.decode(FilterResponse.self, from: XPCCodec.encode(response)) == response)
        }
    }

    @Test("settings from before the history kept it a month; a found name says where it came from")
    func settingsAndNames() throws {
        let old = Data(#"{"mode":"ask","filterSwitch":{"on":{}},"fallback":"deny"}"#.utf8)
        let settings = try JSONDecoder().decode(FilterSettings.self, from: old)
        #expect(settings.historyRetention == .month && settings.mode == .ask)
        var facts = RuleFixtures.flow(host: nil)
        #expect(facts.hostnameSource == nil)
        facts = FlowFacts(id: facts.id, started: facts.started, direction: facts.direction, transport: facts.transport, remote: facts.remote,
                          local: facts.local, remoteHostname: "www.example.com", app: facts.app, via: facts.via, pid: facts.pid, hostnameSource: .tls)
        #expect(try JSONDecoder().decode(FlowFacts.self, from: JSONEncoder().encode(facts)).hostnameSource == .tls)
    }
}

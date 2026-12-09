import Foundation
import Testing
@testable import GuardDogKit

/// "Play Sound" and "Show Notification" rules: what they cue and where it goes; rule owners; GuardDog's own tones; and
/// Settings ▸ Advanced.
struct CueTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let environment = FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")])

    func core(_ rules: [Rule] = [], mode: FilterMode = .allowSilently, settings: FilterSettings? = nil) -> FilterCore {
        let clock = clock
        return FilterCore(rules: rules, settings: settings ?? FilterSettings(mode: mode, hasChosenMode: true),
                          environment: environment, clock: { clock.now })
    }

    func cues(_ core: FilterCore) -> [ConnectionCue] {
        core.drain().events.compactMap { if case let .cue(cue) = $0 { cue } else { nil } }
    }

    func alertID(_ decision: CoreDecision) -> UUID? {
        if case let .pause(id, _) = decision { id } else { nil }
    }

    static func telling(_ action: RuleAction, scope: NoticeScope = .both, sound: String? = nil, _ remote: RemoteMatch = .any) -> Rule {
        var rule = F.rule(.any, remote, action: action)
        rule.noticeScope = scope
        rule.sound = sound
        return rule
    }

    // MARK: Cues

    @Test("a sound rule decides nothing: the deciding rule still decides, and the sound is cued with what it decided: catches a sound rule that allows")
    func soundDecidesNothing() throws {
        let deny = F.rule(.any, .hosts(["www.example.com"]), action: .deny)
        let sound = Self.telling(.playSound, sound: "drip")
        let core = core([deny, sound])
        #expect(core.decide(F.flow(), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: deny.id)))
        let cue = try #require(cues(core).first)
        #expect(cue.kind == .sound("drip") && !cue.allowed && cue.ruleID == sound.id)
        #expect(core.currentRules.first { $0.id == sound.id }?.useCount == 1, "a sound rule counts its use too")
    }

    @Test("a rule's scope picks allowed or denied connections: catches a sound for every denial when only allowed ones were asked for")
    func scope() {
        let allowedOnly = Self.telling(.notify, scope: .allowed)
        let deniedOnly = Self.telling(.playSound, scope: .denied)
        let deny = F.rule(.any, .hosts(["blocked.example.com"]), action: .deny)
        let core = core([allowedOnly, deniedOnly, deny])
        _ = core.decide(F.flow(host: "www.example.com"), presenter: .helper)
        var got = cues(core)
        #expect(got.map(\.kind) == [.notification] && got.first?.allowed == true)
        _ = core.decide(F.flow(host: "blocked.example.com", address: "192.0.2.99"), presenter: .helper)
        got = cues(core)
        #expect(got.map(\.kind) == [.sound(nil)] && got.first?.allowed == false)
    }

    @Test("of the sound rules that match, the most specific one plays, once: catches two sounds for one connection")
    func mostSpecificSound() {
        let broad = Self.telling(.playSound, sound: "bell")
        let narrow = Self.telling(.playSound, sound: "chirp", .hosts(["www.example.com"]))
        let core = core([broad, narrow])
        _ = core.decide(F.flow(), presenter: .helper)
        #expect(cues(core).map(\.kind) == [.sound("chirp")])
    }

    @Test("a connection waiting for an answer is cued once it's answered, with the answer; nothing while the filter is off")
    func waitingAndOff() throws {
        let core = core([Self.telling(.playSound)], mode: .ask)
        let id = try #require(alertID(core.decide(F.flow(), presenter: .helper)))
        #expect(cues(core).isEmpty, "not while it waits")
        try core.answer(AlertAnswer(alertID: id, action: .deny, remote: .any, lifetime: .once))
        let got = cues(core)
        #expect(got.count == 1 && got.first?.allowed == false)

        let off = self.core([Self.telling(.playSound)], settings: FilterSettings(mode: .ask, filterSwitch: .off, hasChosenMode: true))
        _ = off.decide(F.flow(), presenter: .helper)
        #expect(cues(off).isEmpty, "the filter decides nothing while it's off")
    }

    @Test("at most so many cues a second, so a rule covering everything can't flood anyone: catches a cue for every connection of a burst")
    func cueLimit() {
        let core = core([Self.telling(.notify)])
        for index in 0..<40 { _ = core.decide(F.flow(address: "192.0.2.\(index + 1)"), presenter: .helper) }
        #expect(cues(core).count == ConnectionCue.perSecond)
        clock.advance(1)
        _ = core.decide(F.flow(), presenter: .helper)
        #expect(cues(core).count == 1, "the next second, cues come again")
    }

    @Test("notification and sound rules read as what they do")
    func sentences() {
        #expect(Self.telling(.playSound, scope: .denied, sound: "drip").sentence == "Play “Drip” when any process connects to any server, if it’s denied")
        #expect(Self.telling(.notify).sentence == "Show a notification when any process connects to any server")
        var rule = F.rule(.any, .any, action: .deny)
        rule.owner = .system
        #expect(rule.sentence == "Deny any process to connect to any server, when macOS runs it")
    }

    // MARK: Owners

    @Test("an owner limits a rule to one person's programs, or macOS's, and outranks the same rule for everyone: catches one person's rule deciding for another")
    func owners() {
        var mine = F.rule(.any, .hosts(["www.example.com"]), action: .allow)
        mine.owner = .user(501)
        var system = F.rule(.any, .hosts(["www.example.com"]), action: .deny)
        system.owner = .system
        let everyone = F.rule(.any, .hosts(["www.example.com"]), action: .deny)
        #expect(mine.matchScore(F.flow(user: 501)) != nil)
        #expect(mine.matchScore(F.flow(user: 502)) == nil && mine.matchScore(F.flow(user: nil)) == nil)
        #expect(system.matchScore(F.flow(user: 0)) != nil && system.matchScore(F.flow(user: 200)) != nil)
        #expect(system.matchScore(F.flow(user: 501)) == nil && system.matchScore(F.flow(user: nil)) == nil)

        // Deny would outrank Allow, but the owner is compared first.
        let core = core([everyone, mine])
        #expect(core.decide(F.flow(user: 501), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: mine.id)))
        #expect(core.decide(F.flow(user: 502), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: everyone.id)))

        #expect(RuleOwner(userID: nil) == .anyone && RuleOwner(userID: 0) == .system && RuleOwner(userID: 499) == .system)
        #expect(RuleOwner(userID: 501) == .user(501))
        #expect(RuleOwner.anyone.isGlobal && RuleOwner.system.isGlobal && !RuleOwner.user(501).isGlobal)
        #expect(RuleOwner.accountName(4_000_000) == "user 4000000", "an account this Mac doesn't have")
    }

    @Test("answers and silent decisions make rules for the program's owner: catches a person's answer deciding for everyone")
    func ownedRules() throws {
        let asking = core(mode: .ask)
        let id = try #require(alertID(asking.decide(F.flow(user: 501), presenter: .helper)))
        try asking.answer(AlertAnswer(alertID: id, action: .allow, remote: .any, lifetime: .forever))
        let answered = try #require(asking.currentRules.first { $0.origin == .alert })
        #expect(answered.owner == .user(501) && !answered.needsReview)

        let silent = core(mode: .denySilently)
        _ = silent.decide(F.flow(app: F.softwareUpdate, user: 0), presenter: .helper)
        #expect(silent.currentRules.first { $0.origin == .silentMode }?.owner == .system)
    }

    @Test("rules from before owners read as everyone's, sounds and scopes as their defaults; new ones keep them")
    func decoding() throws {
        var rule = Self.telling(.playSound, scope: .denied, sound: "system:Glass")
        rule.owner = .user(501)
        let data = try JSONEncoder().encode(rule)
        #expect(try JSONDecoder().decode(Rule.self, from: data) == rule)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["owner"] = nil
        object["noticeScope"] = nil
        object["sound"] = nil
        let older = try JSONDecoder().decode(Rule.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.owner == .anyone && older.noticeScope == .both && older.sound == nil)
    }

    @Test("a rule for everyone covers the same rule for one person, not the other way round; two people's rules never overlap")
    func maintenance() {
        var mine = F.rule(.any, .hosts(["www.example.com"]), action: .allow)
        mine.owner = .user(501)
        let everyone = F.rule(.any, .hosts(["www.example.com"]), action: .allow)
        var theirs = mine
        theirs.id = UUID()
        theirs.owner = .user(502)
        #expect(RuleMaintenance.covers(everyone, mine) && !RuleMaintenance.covers(mine, everyone))
        #expect(!RuleMaintenance.overlaps(mine, theirs) && RuleMaintenance.overlaps(mine, everyone))
        #expect(RuleMaintenance.redundant([everyone, mine])[mine.id] == everyone.id)
        #expect(RuleMaintenance.redundant([Self.telling(.playSound), Self.telling(.playSound)]).isEmpty, "sound rules aren't deciding rules")
    }

    // MARK: Where cues go

    @Test("a cue goes to the person's helper, or their app while the helper isn't running, and to no one else: catches a sound played twice")
    func routing() {
        let cue = { (user: UInt32?) in ConnectionCue(ruleID: UUID(), kind: .notification, facts: F.flow(user: user), allowed: true) }
        let helper = CueRouting.Listener(role: .helper, userID: 501)
        let app = CueRouting.Listener(role: .app, userID: 501)
        let other = CueRouting.Listener(role: .app, userID: 502)
        let command = CueRouting.Listener(role: .commandLine, userID: 501)
        let everyone: Set = [helper, app, other, command]
        #expect(CueRouting.isFor(cue(501), listener: helper, among: everyone, console: 501))
        #expect(!CueRouting.isFor(cue(501), listener: app, among: everyone, console: 501), "the helper plays it, not the app as well")
        #expect(CueRouting.isFor(cue(501), listener: app, among: [app, other], console: 501), "the app plays it while the helper isn't running")
        #expect(!CueRouting.isFor(cue(501), listener: other, among: everyone, console: 502), "never another person's")
        #expect(!CueRouting.isFor(cue(501), listener: command, among: everyone, console: 501))
        #expect(CueRouting.isFor(cue(0), listener: other, among: [other], console: 502), "macOS's own go to the person at the screen")
        #expect(!CueRouting.isFor(cue(nil), listener: helper, among: everyone, console: nil), "no one at the screen")
    }

    // MARK: Tones

    @Test("every tone of GuardDog's own is made, audible, within full scale, short, and ends without a click")
    func tones() throws {
        for sound in RuleSound.tones {
            for level in sound.followsTraffic ? [0, ToneSynth.levels - 1] : [0] {
                let samples = try #require(ToneSynth.samples(sound.id, level: level))
                #expect(!samples.isEmpty && samples.count <= ToneSynth.sampleRate * 2, "\(sound.id) is short")
                #expect(samples.allSatisfy { $0.isFinite && abs($0) <= 1 }, "\(sound.id) stays within full scale")
                #expect(samples.contains { abs($0) > 0.1 }, "\(sound.id) can be heard")
                #expect(abs(samples.last ?? 1) < 0.01, "\(sound.id) ends without a click")
            }
        }
        #expect(ToneSynth.samples("drip", level: 0) != ToneSynth.samples("drip", level: 7), "a tone that follows traffic changes with it")
        #expect(ToneSynth.samples("not-a-tone") == nil)
        #expect(ToneSynth.samples("woof") == ToneSynth.samples("woof"), "the same every time")
    }

    @Test("a tone as WAV: a RIFF header for 16-bit mono at the sample rate, then the samples")
    func wav() throws {
        let samples = try #require(ToneSynth.samples("blip"))
        let wav = try #require(ToneSynth.wav("blip"))
        #expect(wav.count == 44 + samples.count * 2)
        #expect(wav.prefix(4) == Data("RIFF".utf8) && wav[8..<12] == Data("WAVE".utf8) && wav[36..<40] == Data("data".utf8))
        let rate = wav[24..<28].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
        #expect(rate == UInt32(ToneSynth.sampleRate))
        #expect(wav[22] == 1 && wav[34] == 16, "one channel, 16 bits")
    }

    @Test("data moved picks a tone's level, one step for every four times as much")
    func levels() {
        #expect(ToneSynth.level(bytes: 0) == 0 && ToneSynth.level(bytes: 4_095) == 0 && ToneSynth.level(bytes: 4_096) == 1)
        #expect(ToneSynth.level(bytes: 16_384) == 2 && ToneSynth.level(bytes: 1 << 40) == ToneSynth.levels - 1)
        #expect(ToneSynth.level(bytes: (16 << 20) - 1) == 6 && ToneSynth.level(bytes: 16 << 20) == 7)
    }

    @Test("a rule's sound by its id: GuardDog's, macOS's, or the standard one when it names none or one this version lacks")
    func soundNames() {
        #expect(RuleSound.named(nil) == RuleSound.standard)
        #expect(RuleSound.named("gone") == RuleSound.standard)
        #expect(RuleSound.named("system:Glass").systemName == "Glass")
        #expect(RuleSound.named("drip").followsTraffic && RuleSound.named("drip").systemName == nil)
        #expect(Set(RuleSound.all.map(\.id)).count == RuleSound.all.count, "ids are unique")
    }

    // MARK: Settings ▸ Advanced

    @Test("rules made by answering alerts wait for review when Settings ▸ Advanced says so")
    func reviewAnswers() throws {
        var settings = FilterSettings(mode: .ask, hasChosenMode: true)
        settings.advanced.marksNewRulesForReview = true
        let core = core(settings: settings)
        let id = try #require(alertID(core.decide(F.flow(), presenter: .helper)))
        try core.answer(AlertAnswer(alertID: id, action: .allow, remote: .any, lifetime: .forever))
        #expect(core.currentRules.first { $0.origin == .alert }?.needsReview == true)
    }

    @Test("rules a subscribed group adds in an update wait for review when asked; the first download's don't; an approval sticks: catches every rule marked on each update")
    func reviewSubscriptions() throws {
        var settings = FilterSettings(mode: .ask, hasChosenMode: true)
        settings.advanced.marksSubscribedRulesForReview = true
        let core = core(settings: settings)
        let group = RuleGroup(name: "Team", kind: .remote, subscription: Subscription(url: URL(string: "https://rules.example.com/team.lsrules")!))
        try core.saveGroup(group)
        let first = RuleFile(rules: [F.rule(.any, .hosts(["a.example.com"]), action: .deny)])
        core.subscriptionUpdated(group.id, content: .group(first), at: clock.now)
        #expect(core.currentRules.filter { $0.groupID == group.id }.allSatisfy { !$0.needsReview })
        let second = RuleFile(rules: first.rules + [F.rule(.any, .hosts(["b.example.com"]), action: .deny)])
        core.subscriptionUpdated(group.id, content: .group(second), at: clock.now)
        let added = try #require(core.currentRules.first { $0.groupID == group.id && $0.remote == .hosts(["b.example.com"]) })
        #expect(added.needsReview)
        #expect(core.currentRules.first { $0.groupID == group.id && $0.remote == .hosts(["a.example.com"]) }?.needsReview == false)
        var approved = added
        approved.needsReview = false
        try core.updateRules([approved])
        core.subscriptionUpdated(group.id, content: .group(second), at: clock.now)
        #expect(core.currentRules.first { $0.id == added.id }?.needsReview == false, "approved stays approved through the next update")
        #expect(core.currentLibrary.group(group.id)?.rulesToReview == nil)
    }

    @Test("networks added in Settings ▸ Advanced count as the local network, and stop counting once removed")
    func extraLocalNetworks() throws {
        // 198.18.0.0/15 is set aside for testing; no other test relies on how it's judged.
        let address = "198.18.0.7"
        #expect(IPAddress(address)?.scope == .internet)
        var settings = FilterSettings(mode: .ask, hasChosenMode: true)
        let local = F.rule(.any, .localNetwork, action: .deny)
        let core = core([local], settings: settings)
        #expect(alertID(core.decide(F.flow(host: nil, address: address), presenter: .helper)) != nil, "not the local network yet")
        settings.advanced.extraLocalNetworks = ["198.18.0.0/15"]
        core.setSettings(settings)
        defer {
            settings.advanced.extraLocalNetworks = []
            core.setSettings(settings)
        }
        #expect(IPAddress(address)?.scope == .localNetwork)
        #expect(core.decide(F.flow(host: nil, address: "198.19.1.1"), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: local.id)))
        settings.advanced.extraLocalNetworks = []
        core.setSettings(settings)
        #expect(IPAddress(address)?.scope == .internet)
    }
}

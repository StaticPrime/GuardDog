import Darwin
import Foundation
import Testing
@testable import GuardDogKit

/// A program whose signature couldn't be read (it had quit, or macOS keeps it where GuardDog can't read) is named by
/// where it is, trusted no more than unsigned code, and never mistaken for the program it may be.
struct UncheckedIdentityTests {
    typealias F = RuleFixtures

    /// Homebrew's Python, as the filter knows it when it can't read its signature.
    static let python = ProcessIdentity(signingID: nil, teamID: nil, signer: .unchecked,
                                        path: "/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python",
                                        cdhash: nil)

    static func unchecked(_ path: String) -> ProcessIdentity {
        ProcessIdentity(signingID: nil, teamID: nil, signer: .unchecked, path: path, cdhash: nil)
    }

    func core(_ rules: [Rule] = []) -> FilterCore {
        let clock = TestClock()
        return FilterCore(rules: rules, settings: FilterSettings(mode: .ask, fallback: .allow, hasChosenMode: true),
                          environment: FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")]),
                          clock: { clock.now })
    }

    func alertID(_ decision: CoreDecision) -> UUID? {
        if case let .pause(id, _) = decision { id } else { nil }
    }

    @Test("named by where it is, or by the identifier macOS passed on: catches a program that couldn't be checked listed as Unknown")
    func named() {
        #expect(Self.python.displayName == "Python")
        #expect(!Self.python.isUnknown)
        #expect(Self.unchecked("/usr/libexec/timed").displayName == "timed")
        let lookup = ProcessIdentity.unchecked(signingIdentifier: "org.python.python")
        #expect(lookup?.displayName == "python")
        #expect(lookup?.signer == .unchecked && lookup?.isUnknown == false)
        #expect(ProcessIdentity.unchecked(signingIdentifier: "") == nil && ProcessIdentity.unchecked(signingIdentifier: nil) == nil)
        let built = ProcessIdentity(signingID: "cargo-d0f0605cbc91c393", teamID: nil, signer: .unchecked, path: "", cdhash: nil)
        #expect(built.displayName == "cargo", "the linker's hash is left off")
        #expect(ProcessIdentity.withoutLinkerHash("git-remote-http-55554944dc9cabcf6a8a3548ac1c19f8f3fc6683") == "git-remote-http")
        #expect(ProcessIdentity.withoutLinkerHash("sshd-session") == "sshd-session")
        #expect(ProcessIdentity.withoutLinkerHash("tool-cafe") == "tool-cafe", "too short for the linker's hash")
        #expect(SignerKind.unchecked.title == "Couldn’t be checked")
    }

    @Test("trusted no more than unsigned code, not macOS's, and keyed apart from the program it may be")
    func keyedApart() {
        #expect(!SignerKind.unchecked.isTrusted)
        #expect(Self.python.key
                == "unchecked:/opt/homebrew/opt/python@3.13/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python",
                "known by the path that survives Homebrew's updates")
        let checked = ProcessIdentity(signingID: "org.python.python", teamID: nil, signer: .adHoc, path: Self.python.path, cdhash: "aa")
        #expect(checked.key != Self.python.key)
        let lookup = ProcessIdentity(signingID: "org.python.python", teamID: nil, signer: .unchecked, path: "", cdhash: nil)
        #expect(lookup.key == "unchecked:id:org.python.python")
        #expect(Self.python.codeID == Self.python.path)
        let timed = Self.unchecked("/usr/libexec/timed")
        #expect(!timed.isMacOSComponent, "only Apple's signature makes a program macOS's")
        #expect(!timed.isMacOSService)
    }

    @Test("a program's rules don't apply while it can't be checked, which isn't taken for changed code; its own rules do")
    func rules() throws {
        let allow = F.rule(.program(ProgramMatch(identity: F.syncTool)), action: .allow)
        let signed = F.rule(.anySigned, action: .allow)
        let core = core([allow, signed])
        let unchecked = Self.unchecked(F.syncTool.path)
        let id = try #require(alertID(core.decide(F.flow(app: unchecked), presenter: .helper)), "asked: no rule decides")
        let alert = try #require(core.currentAlerts.first { $0.id == id })
        #expect(alert.previousIdentity == nil, "not taken for changed code")
        #expect(alert.warnings.contains(.signature(.unchecked)))
        #expect(!alert.warnings.contains { if case .codeChanged = $0 { true } else { false } })
        try core.answer(AlertAnswer(alertID: id, action: .deny, remote: .any))
        let deny = try #require(core.currentRules.first { $0.action == .deny })
        #expect(core.decide(F.flow(app: unchecked), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: deny.id)))
        #expect(core.decide(F.flow(app: F.syncTool), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: allow.id)),
                "the program checked is still the program its rules are for")
    }

    @Test("a rule made while a program couldn't be checked doesn't make the program checked later look changed")
    func checkedLater() throws {
        let core = core()
        let unchecked = Self.unchecked(F.syncTool.path)
        let id = try #require(alertID(core.decide(F.flow(app: unchecked), presenter: .helper)))
        try core.answer(AlertAnswer(alertID: id, action: .allow, remote: .any))
        let next = try #require(alertID(core.decide(F.flow(app: F.syncTool), presenter: .helper)), "its rule doesn't apply to it")
        let alert = try #require(core.currentAlerts.first { $0.id == next })
        #expect(alert.previousIdentity == nil)
        #expect(!alert.warnings.contains { if case .codeChanged = $0 { true } else { false } })
    }

    @Test("Clean Up doesn't take a program that couldn't be checked for code that changed, either way")
    func cleanUp() {
        let unchecked = Self.unchecked(F.syncTool.path)
        let rule = F.rule(.program(ProgramMatch(identity: F.syncTool)))
        #expect(RuleMaintenance.identityMismatches([rule], seen: [unchecked]).isEmpty)
        let made = F.rule(.program(ProgramMatch(identity: unchecked)))
        #expect(RuleMaintenance.identityMismatches([made], seen: [F.syncTool]).isEmpty)
    }

    @Test("the kernel names a running process from its audit token, and nothing once the token is stale")
    func pathFromToken() throws {
        let data = CodeIdentityResolverTests.ownAuditToken()
        let token = try #require(AuditToken(data))
        let found = try #require(CodeIdentityResolver.unchecked(auditToken: token))
        #expect(found.identity.signer == .unchecked && found.pid == getpid())
        var own = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        #expect(proc_pidpath(getpid(), &own, UInt32(own.count)) > 0)
        #expect(found.identity.path == own.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        var words = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        words[7] &+= 1
        let stale = try #require(AuditToken(Data(bytes: &words, count: 32)))
        #expect(CodeIdentityResolver.unchecked(auditToken: stale) == nil, "another process that had this ID once")
    }
}

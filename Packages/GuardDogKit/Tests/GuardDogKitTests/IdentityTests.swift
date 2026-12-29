import Darwin
import Foundation
import Security
import Testing
@testable import GuardDogKit

/// Programs are named after the app people know them by, and keyed in rules by who signed them.
struct ProcessIdentityTests {
    @Test("a program belongs to the outermost app it sits in")
    func outermostApp() {
        #expect(ProcessIdentity.outermostApp(forExecutable: "/Applications/Safari.app/Contents/MacOS/Safari") == "/Applications/Safari.app")
        let helper = "/Applications/Browser.app/Contents/Frameworks/Browser Framework.framework/Helpers/Browser Helper.app/Contents/MacOS/Browser Helper"
        #expect(ProcessIdentity.outermostApp(forExecutable: helper) == "/Applications/Browser.app")
        #expect(ProcessIdentity.outermostApp(forExecutable: "/usr/bin/curl") == nil)
        #expect(ProcessIdentity.outermostApp(forExecutable: "/Users/Shared/.app/tool") == nil)
    }

    @Test("names: the app's, else the program's own, read from a reverse-domain name: catches com.apple.WebKit.Networking shown raw")
    func names() {
        #expect(SampleTraffic.safari.displayName == "Safari")
        #expect(SampleTraffic.curl.displayName == "curl")
        #expect(SampleTraffic.webKitNetworking.displayName == "WebKit Networking")
        #expect(ProcessIdentity.readableName("com.apple.Safari.SafeBrowsing.Service") == "Safari SafeBrowsing Service")
        #expect(ProcessIdentity.readableName("sshd-session") == "sshd-session")
        #expect(ProcessIdentity.readableName("python3.12") == "python3.12")
        #expect(ProcessIdentity.readableName("libexec.so.1") == "libexec.so.1")
        // A last word naming only the platform: the company's name says more ("macos" would read as macOS).
        #expect(ProcessIdentity.readableName("com.example.macos") == "Example")
        #expect(ProcessIdentity.readableName("us.example.xos") == "Example")
        #expect(ProcessIdentity.readableName("com.example.notes.macos") == "notes")
        #expect(ProcessIdentity.readableName("com..x") == "com..x")
        #expect(SampleTraffic.webKitNetworking.executableName == "com.apple.WebKit.Networking")
        #expect(ProcessIdentity.unknown.isUnknown)
        #expect(ProcessIdentity.unknown.executableName == "Unknown")
    }

    @Test("a file named after its version goes by its signed name: catches a tool listed as 2.1.346")
    func versionNames() {
        func tool(_ file: String, _ signingID: String? = "com.example.example-tool", signer: SignerKind = .developerID) -> String {
            ProcessIdentity(signingID: signingID, teamID: signer == .developerID ? "ABCDE12345" : nil, signer: signer,
                            path: "/Users/me/.local/share/example-tool/versions/" + file, cdhash: "01").displayName
        }
        #expect(tool("2.1.346") == "example-tool")
        #expect(tool("v2.1.346-beta.1") == "example-tool")
        #expect(tool("2.1.346", "example") == "example")
        #expect(tool("example") == "example", "a file with a name of its own keeps it")
        // A signature that proves nothing can claim any identifier, and one that's a version too says no more.
        #expect(tool("2.1.346", signer: .adHoc) == "2.1.346")
        #expect(tool("2.1.346", signer: .invalid) == "2.1.346")
        #expect(tool("2.1.346", nil) == "2.1.346")
        #expect(tool("2.1.346", "2.1") == "2.1.346")
        for version in ["2.1.346", "v20.11.0", "1.4.0-beta.2", "1.0+5", "346"] {
            #expect(ProcessIdentity.isVersionNumber(version), "\(version)")
        }
        for name in ["python3.12", "7zz", "7-zip", "2to3", "v8", "v", "1.2.x", "2.", ""] {
            #expect(!ProcessIdentity.isVersionNumber(name), "\(name)")
        }
    }

    @Test("signed programs keep their key through updates; unproven ones are known by path and exact code")
    func keys() {
        var app = ProcessIdentity(signingID: "com.example.app", teamID: "ABCDE12345", signer: .developerID,
                                  path: "/Applications/Example.app/Contents/MacOS/Example", cdhash: "aa")
        #expect(app.key == "ABCDE12345:com.example.app")
        app.cdhash = "bb"
        app.path = "/Users/me/Applications/Example.app/Contents/MacOS/Example"
        #expect(app.key == "ABCDE12345:com.example.app", "an update, or the app moved, keeps its rules")
        #expect(SampleTraffic.curl.key == "apple:com.apple.curl")
        var tool = ProcessIdentity(signingID: "tool", teamID: nil, signer: .adHoc, path: "/tmp/tool", cdhash: "01")
        let before = tool.key
        tool.cdhash = "02"
        #expect(tool.key != before, "changed ad-hoc code is a different program")
        let unsigned = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "/tmp/tool", cdhash: nil)
        #expect(unsigned.key == "path:/tmp/tool#")
    }

    @Test("macOS components are Apple's programs on the system's volumes, not Apple's apps elsewhere")
    func macOSComponents() {
        #expect(SampleTraffic.curl.isMacOSComponent)
        #expect(SampleTraffic.mDNSResponder.isMacOSComponent)
        #expect(!SampleTraffic.safari.isMacOSComponent, "Safari is in /Applications")
        #expect(!SampleTraffic.guardDog.isMacOSComponent)
    }

    @Test("menus tell apart programs of one name, and leave the rest plain: catches a helper, an ad hoc copy or one project's copy among others shown as its app")
    func menuTitles() {
        func program(_ id: String, _ signer: SignerKind, _ path: String, cdhash: String? = nil) -> ProcessIdentity {
            ProcessIdentity(signingID: id, teamID: signer == .developerID ? "TEAM123456" : nil, signer: signer, path: path, cdhash: cdhash)
        }
        let browser = program("com.example.browser", .developerID, "/Applications/Browser.app/Contents/MacOS/Browser")
        let helper = program("com.example.browser.helper", .developerID,
                             "/Applications/Browser.app/Contents/Frameworks/Browser Framework.framework/Helpers/Browser Helper (Renderer).app/Contents/MacOS/Browser Helper (Renderer)")
        let tool = program("tool-runtime", .developerID, "/Applications/Browser.app/Contents/Resources/bin/tool-runtime")
        let signedCLI = program("com.example.cli", .developerID, "/Users/a/.tools/cli-2.0/bin/cli")
        let adHocCLI = program("com.example.cli", .adHoc, "/Users/b/.tools/cli-2.0/bin/cli", cdhash: "aa11")
        let projects = ["api", "web"].map { program("a.out", .adHoc, "/Users/a/Code/infra/\($0)/.cache/providers/aws/bin/provider", cdhash: "bb22") }
        let builds = ["0123456789ab", "fedcba987654"].map { program("tool", .adHoc, "/Users/a/bin/tool", cdhash: $0) }
        let titles = ProcessIdentity.menuTitles([browser, helper, tool, signedCLI, adHocCLI] + projects + builds + [SampleTraffic.safari, SampleTraffic.safari])
        #expect(titles[browser.key] == "Browser")
        #expect(titles[helper.key] == "Browser — Browser Helper (Renderer)")
        #expect(titles[tool.key] == "Browser — tool-runtime")
        #expect(titles[signedCLI.key] == "cli" && titles[adHocCLI.key] == "cli — ad hoc")
        #expect(projects.map { titles[$0.key] } == ["provider — …/api/…", "provider — …/web/…"])
        #expect(builds.map { titles[$0.key] } == ["tool — build 01234567", "tool — build fedcba98"])
        #expect(titles[SampleTraffic.safari.key] == "Safari" && titles.count == 10)
        #expect(ProcessIdentity.places(["/Applications", "/Users/a/Downloads"]) == ["/Applications", "…/Downloads"])
        #expect(ProcessIdentity.places(["/a/x/t/m/p", "/b/y/t/m/p", "/a/z/p"]) == ["…/x/t/m/…", "…/y/t/m/…", "…/z/…"])
    }
}

/// Who signed a program, from what checking its signature found.
struct SignatureFactsTests {
    @Test("a signature that proves nothing says so first")
    func unprovenFirst() {
        #expect(SignatureFacts(validity: .unsigned).signer == .unsigned)
        #expect(SignatureFacts(validity: .invalid, satisfies: [.apple]).signer == .invalid)
        #expect(SignatureFacts(validity: .valid, isAdHoc: true).signer == .adHoc)
        #expect(SignatureFacts(validity: .valid).signer == .adHoc, "a certificate from anyone but Apple proves no more")
    }

    @Test("Apple before the App Store, a Developer ID before development certificates")
    func order() {
        #expect(SignatureFacts(validity: .valid, satisfies: [.apple, .appStore]).signer == .apple)
        #expect(SignatureFacts(validity: .valid, satisfies: [.appStore]).signer == .appStore)
        #expect(SignatureFacts(validity: .valid, satisfies: [.developerID, .development]).signer == .developerID)
        #expect(SignatureFacts(validity: .valid, satisfies: [.development]).signer == .development)
        #expect(SignerKind.apple.isTrusted && SignerKind.developerID.isTrusted && !SignerKind.development.isTrusted)
    }

    @Test("every signer requirement is one the Security framework accepts")
    func requirementsParse() {
        for kind in SignerRequirement.allCases {
            var requirement: SecRequirement?
            #expect(SecRequirementCreateWithString(kind.text as CFString, [], &requirement) == errSecSuccess, "\(kind)")
        }
    }
}

/// Real programs on this Mac, checked with the Security framework.
struct CodeIdentityResolverTests {
    @Test("macOS's own programs are Apple's")
    func applePrograms() {
        for path in ["/bin/ls", "/usr/bin/curl"] {
            let identity = CodeIdentityResolver.resolve(path: path)
            #expect(identity.signer == .apple, "\(path)")
            #expect(identity.signingID?.isEmpty == false)
            #expect(identity.cdhash?.count == 40)
            #expect(identity.teamID == nil)
            #expect(identity.path == path)
        }
    }

    @Test("an app's bundle identifier comes from its signature")
    func bundleIdentifier() throws {
        let path = "/System/Applications/Calculator.app/Contents/MacOS/Calculator"
        try #require(FileManager.default.fileExists(atPath: path))
        let identity = CodeIdentityResolver.resolve(path: path)
        #expect(identity.bundleID == "com.apple.calculator")
        #expect(identity.displayName == "Calculator")
    }

    @Test("a file that isn't signed code is unsigned")
    func unsignedFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("guarddog-unsigned-\(UUID().uuidString)")
        try Data("#!/bin/sh\necho hello\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(CodeIdentityResolver.resolve(path: url.path).signer == .unsigned)
    }

    @Test("a running process is found from its audit token")
    func ownProcess() throws {
        let token = try #require(AuditToken(Self.ownAuditToken()))
        #expect(token.pid == getpid())
        #expect(token.effectiveUserID == geteuid())
        let resolved = try #require(CodeIdentityResolver.resolve(auditToken: token))
        #expect(resolved.pid == getpid())
        #expect(!resolved.identity.path.isEmpty)
    }

    @Test("an audit token's fields are where libbsm reads them")
    func auditTokenFields() throws {
        var words: [UInt32] = [0, 501, 20, 501, 20, 4242, 100_007, 77]
        let data = Data(bytes: &words, count: 32)
        let token = try #require(AuditToken(data))
        #expect(token.pid == 4242)
        #expect(token.pidVersion == 77)
        #expect(token.effectiveUserID == 501)
        #expect(AuditToken(Data(count: 16)) == nil)
    }

    static func ownAuditToken() -> Data {
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
    }
}

/// Each process's signature is checked once.
struct IdentityCacheTests {
    static func token(_ pid: UInt32, version: UInt32 = 1) -> AuditToken {
        var words: [UInt32] = [0, 501, 20, 501, 20, pid, 100_000, version]
        return AuditToken(Data(bytes: &words, count: 32))!
    }

    @Test("finds what it was given, and counts hits and misses")
    func hitsAndMisses() {
        let cache = IdentityCache(capacity: 10)
        #expect(cache.lookup(Self.token(1)) == nil)
        cache.store(ResolvedProcess(identity: SampleTraffic.curl, pid: 1), for: Self.token(1))
        #expect(cache.lookup(Self.token(1))?.identity == SampleTraffic.curl)
        #expect(cache.statistics.hits == 1 && cache.statistics.misses == 1)
    }

    @Test("a new process reusing an old one's ID is a new process")
    func pidReuse() {
        let cache = IdentityCache()
        cache.store(ResolvedProcess(identity: SampleTraffic.curl, pid: 7), for: Self.token(7, version: 1))
        #expect(cache.lookup(Self.token(7, version: 2)) == nil)
    }

    @Test("when full, the entries used longest ago go first")
    func eviction() {
        let cache = IdentityCache(capacity: 8)
        for pid in 1...8 { cache.store(ResolvedProcess(identity: SampleTraffic.curl, pid: Int32(pid)), for: Self.token(UInt32(pid))) }
        _ = cache.lookup(Self.token(1))
        cache.store(ResolvedProcess(identity: SampleTraffic.curl, pid: 9), for: Self.token(9))
        #expect(cache.count <= 8)
        #expect(cache.lookup(Self.token(1)) != nil, "used lately, so kept")
        #expect(cache.lookup(Self.token(9)) != nil)
        #expect(cache.lookup(Self.token(2)) == nil, "used longest ago, so gone")
    }
}

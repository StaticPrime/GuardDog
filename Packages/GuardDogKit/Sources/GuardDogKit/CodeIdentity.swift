import Foundation
import Security

/// A process's audit token, as the network filter is given it: the kernel's record of which process it is (its ID, and
/// a version that changes when an ID is reused) and whose it is.
public struct AuditToken: Hashable, Sendable {
    /// The `audit_token_t`'s 32 bytes.
    public let data: Data

    public init?(_ data: Data) {
        guard data.count == MemoryLayout<audit_token_t>.size else { return nil }
        self.data = data
    }

    /// The fields as libbsm's `audit_token_to_pid`, `audit_token_to_pidversion` and `audit_token_to_euid` read them.
    private func word(_ index: Int) -> UInt32 {
        data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self) }
    }

    public var pid: Int32 { Int32(bitPattern: word(5)) }
    public var pidVersion: Int32 { Int32(bitPattern: word(7)) }
    public var effectiveUserID: UInt32 { word(1) }
}

/// The code-signing requirements that say who signed a program.
public enum SignerRequirement: String, CaseIterable, Sendable {
    case apple, appStore, developerID, development

    /// The requirement in the code-signing requirement language. Certificates are told apart by the fields Apple puts in
    /// them, never by their names, which Apple changes.
    public var text: String {
        switch self {
        case .apple:
            "anchor apple"
        case .appStore:
            "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists"
        case .developerID:
            "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        case .development:
            "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
        }
    }
}

/// What checking a program's signature found, before it's put into words.
public struct SignatureFacts: Sendable, Equatable {
    public enum Validity: Sendable, Equatable { case valid, unsigned, invalid }

    public var validity: Validity
    /// Signed without an identity.
    public var isAdHoc: Bool
    /// The requirements the signature satisfies.
    public var satisfies: Set<SignerRequirement>

    public init(validity: Validity, isAdHoc: Bool = false, satisfies: Set<SignerRequirement> = []) {
        self.validity = validity
        self.isAdHoc = isAdHoc
        self.satisfies = satisfies
    }

    /// Who signed it. A signature that's broken or proves nothing says so before anything else; Apple's own programs
    /// come before App Store apps (Apple's apps from the App Store are Apple's), and a Developer ID before the
    /// development certificates the same authority issues. A certificate from anyone else proves no more than an
    /// ad-hoc signature.
    public var signer: SignerKind {
        switch validity {
        case .unsigned: return .unsigned
        case .invalid: return .invalid
        case .valid: break
        }
        if isAdHoc { return .adHoc }
        if satisfies.contains(.apple) { return .apple }
        if satisfies.contains(.appStore) { return .appStore }
        if satisfies.contains(.developerID) { return .developerID }
        if satisfies.contains(.development) { return .development }
        return .adHoc
    }
}

/// A process the filter has identified: its code signature, and which process it is.
public struct ResolvedProcess: Sendable, Equatable {
    public var identity: ProcessIdentity
    public var pid: Int32

    public init(identity: ProcessIdentity, pid: Int32) {
        self.identity = identity
        self.pid = pid
    }
}

/// Reads code signatures with the Security framework.
public enum CodeIdentityResolver {
    /// Made once. A requirement is never changed after it's made, so it may be used from any thread.
    nonisolated(unsafe) private static let requirements: [(SignerRequirement, SecRequirement)] = SignerRequirement.allCases.compactMap { kind in
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(kind.text as CFString, [], &requirement) == errSecSuccess, let requirement else { return nil }
        return (kind, requirement)
    }

    /// The running process an audit token names, checked as it runs. Nil when the process has already gone.
    public static func resolve(auditToken token: AuditToken) -> ResolvedProcess? {
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: token.data] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        let status = SecCodeCheckValidity(code, [], nil)
        let facts = facts(status: status, signingInfo: signingInformation(staticCode)) { requirement in
            SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
        return ResolvedProcess(identity: identity(staticCode, facts: facts), pid: token.pid)
    }

    /// What's known of a running process whose signature couldn't be read (`resolve(auditToken:)` gave nil): where its
    /// program is, as the kernel says, so it's named and its rules can know it by its path. The kernel checks the audit
    /// token's version, so a process that has gone, or another that has its ID now, gives nil.
    public static func unchecked(auditToken token: AuditToken) -> ResolvedProcess? {
        var audit = token.data.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath_audittoken(&audit, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        guard path.hasPrefix("/") else { return nil }
        return ResolvedProcess(identity: ProcessIdentity(signingID: nil, teamID: nil, signer: .unchecked, path: path, cdhash: nil), pid: token.pid)
    }

    /// A program on disk, checked there: for tests, and for programs that aren't running. `quick` checks the signature
    /// without reading the whole program and its resources (an app's size can take seconds): enough to tell who signed
    /// it, as when listing the apps on the Mac; the filter checks the running code again whenever it connects.
    public static func resolve(path: String, quick: Bool = false) -> ProcessIdentity {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: path, cdhash: nil)
        }
        let flags: SecCSFlags = quick ? SecCSFlags(rawValue: UInt32(kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)) : []
        let status = SecStaticCodeCheckValidity(staticCode, flags, nil)
        let facts = facts(status: status, signingInfo: signingInformation(staticCode)) { requirement in
            SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
        }
        return identity(staticCode, facts: facts)
    }

    /// The team that signed this process (GuardDog's own), or nil when it isn't signed by a team.
    public static var ownTeamID: String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return signingInformation(staticCode)[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func signingInformation(_ code: SecStaticCode) -> [String: Any] {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { return [:] }
        return information as? [String: Any] ?? [:]
    }

    private static func facts(status: OSStatus, signingInfo: [String: Any], satisfies: (SecRequirement) -> Bool) -> SignatureFacts {
        let validity: SignatureFacts.Validity = switch status {
        case errSecSuccess: .valid
        case errSecCSUnsigned: .unsigned
        default: .invalid
        }
        let flags = (signingInfo[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        guard validity == .valid, !isAdHoc else { return SignatureFacts(validity: validity, isAdHoc: isAdHoc) }
        var met = Set<SignerRequirement>()
        for (kind, requirement) in requirements where satisfies(requirement) {
            met.insert(kind)
            // The first that holds is the one that counts (see `SignatureFacts.signer`).
            break
        }
        return SignatureFacts(validity: validity, isAdHoc: isAdHoc, satisfies: met)
    }

    private static func identity(_ code: SecStaticCode, facts: SignatureFacts) -> ProcessIdentity {
        let information = signingInformation(code)
        var url: CFURL?
        let path = SecCodeCopyPath(code, [], &url) == errSecSuccess ? (url as URL?)?.path ?? "" : ""
        let executable = (information[kSecCodeInfoMainExecutable as String] as? URL)?.path ?? path
        let cdhash = (information[kSecCodeInfoUnique as String] as? Data).map { $0.map { String(format: "%02x", $0) }.joined() }
        let plist = information[kSecCodeInfoPList as String] as? [String: Any]
        return ProcessIdentity(signingID: information[kSecCodeInfoIdentifier as String] as? String,
                               teamID: information[kSecCodeInfoTeamIdentifier as String] as? String,
                               signer: facts.signer, path: executable, cdhash: cdhash,
                               bundleID: plist?["CFBundleIdentifier"] as? String)
    }
}

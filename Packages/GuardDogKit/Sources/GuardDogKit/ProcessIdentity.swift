import Foundation

/// Who signed a program, which is what says whether it's the program it claims to be.
public enum SignerKind: String, Codable, Sendable, CaseIterable {
    /// Part of macOS, signed by Apple.
    case apple
    /// From the Mac App Store.
    case appStore
    /// Signed by a developer Apple has identified, for apps shared outside the App Store.
    case developerID
    /// Signed with a development certificate: a developer's own build, not meant to be shared.
    case development
    /// Signed without an identity ("ad hoc"): it could be anyone's.
    case adHoc
    /// Not signed at all.
    case unsigned
    /// Signed, but the signature doesn't match the program any more: it was changed after signing, or is damaged.
    case invalid

    public var title: String {
        switch self {
        case .apple: "Apple"
        case .appStore: "Mac App Store"
        case .developerID: "Identified developer"
        case .development: "Development build"
        case .adHoc: "Ad hoc signature"
        case .unsigned: "Not signed"
        case .invalid: "Signature broken"
        }
    }

    /// Whether the signature proves who made the program: Apple, the App Store, or a developer Apple identified.
    public var isTrusted: Bool {
        switch self {
        case .apple, .appStore, .developerID: true
        case .development, .adHoc, .unsigned, .invalid: false
        }
    }
}

/// A program that makes connections, as GuardDog knows it: its code signature (which rules are keyed by), where it is,
/// and what to call it.
public struct ProcessIdentity: Codable, Hashable, Sendable {
    /// The signing identifier the developer gave the code ("com.apple.Safari", "curl").
    public var signingID: String?
    /// The developer's team identifier; nil for Apple's own programs, ad-hoc and unsigned code.
    public var teamID: String?
    public var signer: SignerKind
    /// The executable's path.
    public var path: String
    /// The code directory hash (hex), which changes whenever the code does.
    public var cdhash: String?
    /// The bundle identifier of the app the executable belongs to, when GuardDog could read it.
    public var bundleID: String?

    public init(signingID: String?, teamID: String?, signer: SignerKind, path: String, cdhash: String?, bundleID: String? = nil) {
        self.signingID = signingID
        self.teamID = teamID
        self.signer = signer
        self.path = path
        self.cdhash = cdhash
        self.bundleID = bundleID
    }

    /// The program's key in rules: who signed it and what they called it, so an update signed the same way keeps its
    /// rules. Code whose signature proves nothing (ad-hoc, unsigned, broken) is known by its path and exact code
    /// instead, so changing it loses its rules.
    public var key: String {
        switch signer {
        case .apple:
            return "apple:" + (signingID ?? path)
        case .appStore, .developerID, .development:
            if let teamID, let signingID { return teamID + ":" + signingID }
            return "path:" + path + "#" + (cdhash ?? "")
        case .adHoc, .unsigned, .invalid:
            return "path:" + path + "#" + (cdhash ?? "")
        }
    }

    /// The app people know the program as: the outermost `.app` it sits in, else the program itself.
    public var appPath: String? { Self.outermostApp(forExecutable: path) }

    /// "Safari", or the program's own name when it isn't inside an app ("curl"). A program named the reverse-domain way,
    /// as macOS's helper processes are, is called by the part after its developer's domain ("WebKit Networking" for
    /// com.apple.WebKit.Networking).
    public var displayName: String {
        if let appPath {
            let name = (appPath as NSString).lastPathComponent
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        return Self.readableName(executableName)
    }

    /// "com.apple.WebKit.Networking" → "WebKit Networking"; any other name stays as it is.
    static func readableName(_ name: String) -> String {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let domain = parts.first, (2...4).contains(domain.count),
              domain.allSatisfy({ $0.isASCII && $0.isLowercase }),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } })
        else { return name }
        return parts.dropFirst(2).joined(separator: " ")
    }

    /// The executable's own name, as it is on disk ("com.apple.WebKit.Networking").
    public var executableName: String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? (signingID ?? "Unknown") : name
    }

    /// Whether the program is part of macOS: signed by Apple and kept on the system volume.
    public var isMacOSComponent: Bool {
        signer == .apple && (path.hasPrefix("/System/") || path.hasPrefix("/usr/") || path.hasPrefix("/bin/")
                             || path.hasPrefix("/sbin/") || path.hasPrefix("/Library/Apple/"))
    }

    /// The path of the outermost `.app` an executable sits in: a helper app inside a browser belongs to the browser's app,
    /// Safari belongs to Safari.app. Nil for programs outside any app.
    public static func outermostApp(forExecutable path: String) -> String? {
        let components = (path as NSString).pathComponents
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else { return nil }
        return NSString.path(withComponents: Array(components[...index]))
    }

    /// The kernel and the rare connection the system hands over without saying which program made it.
    public static let unknown = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "", cdhash: nil)

    public var isUnknown: Bool { path.isEmpty && signingID == nil }
}

import Foundation

/// Code macOS runs apart from an app, on its behalf: what the Monitor marks with a badge.
public enum ExtensionKind: String, Sendable, CaseIterable {
    /// An app extension (`.appex`): a widget, a share sheet, a VPN or content filter provider…
    case appExtension
    /// A system extension (`.systemextension`): a network filter, a VPN, a driver… that runs for every user.
    case systemExtension

    public var title: String {
        switch self {
        case .appExtension: "App Extension"
        case .systemExtension: "System Extension"
        }
    }

    var bundleExtension: String {
        switch self {
        case .appExtension: "appex"
        case .systemExtension: "systemextension"
        }
    }
}

extension ProcessIdentity {
    /// The extension bundle the program is, when it is one: the innermost bundle its executable sits in, if that's an
    /// app extension or a system extension. (A helper inside an extension is a helper, not the extension.)
    public var extensionBundle: (kind: ExtensionKind, path: String)? {
        let components = (path as NSString).pathComponents
        guard let index = components.lastIndex(where: { Self.bundleExtensions.contains(($0 as NSString).pathExtension.lowercased()) }),
              let kind = ExtensionKind.allCases.first(where: { $0.bundleExtension == (components[index] as NSString).pathExtension.lowercased() })
        else { return nil }
        return (kind, NSString.path(withComponents: Array(components[...index])))
    }

    /// Whether the program is an app extension or a system extension, and which.
    public var extensionKind: ExtensionKind? { extensionBundle?.kind }

    /// What code signing calls the program, as people quote it: "TEAMID/identifier" for a developer's code (the Mac App
    /// Store's included), "APPLE/identifier" for Apple's, and its path when no one is named by its signature.
    public var codeID: String {
        switch signer {
        case .apple:
            if let signingID { return "APPLE/" + signingID }
        case .appStore, .developerID, .development:
            if let teamID, let signingID { return teamID + "/" + signingID }
        case .adHoc, .unsigned, .invalid, .unchecked:
            break
        }
        return path
    }

    /// The kinds of bundle an executable can sit in; only the innermost one says what it is.
    private static let bundleExtensions: Set<String> = ["app", "appex", "systemextension", "xpc", "framework", "bundle", "plugin", "kext"]
}

/// Which programs are network extensions: VPN, proxy, DNS and content filter providers. Their connections mostly carry
/// other apps' traffic again (a VPN's tunnel), which the Monitor can leave out.
public enum NetworkExtensions {
    /// The start of every network extension point and provider kind ("com.apple.networkextension.packet-tunnel").
    static let prefix = "com.apple.networkextension."

    /// Whether an extension's Info.plist says it provides a network extension: an app extension's extension point, or a
    /// system extension's provider classes.
    public static func isProvider(info: [String: Any]) -> Bool {
        if let point = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
           point.lowercased().hasPrefix(prefix) {
            return true
        }
        if let providers = (info["NetworkExtension"] as? [String: Any])?["NEProviderClasses"] as? [String: Any],
           providers.keys.contains(where: { $0.lowercased().hasPrefix(prefix) }) {
            return true
        }
        return false
    }

    /// Whether a program is a network extension, from its extension bundle's Info.plist (`info`: nil when it couldn't be
    /// read). A system extension whose Info.plist can't be read (one since updated or removed) counts as one, as most
    /// system extensions that connect anywhere are; an app extension then doesn't.
    public static func isNetworkExtension(_ identity: ProcessIdentity, info: [String: Any]?) -> Bool {
        guard let kind = identity.extensionKind else { return false }
        guard let info else { return kind == .systemExtension }
        return isProvider(info: info)
    }
}

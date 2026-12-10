import Foundation

/// The parts GuardDog is made of, and how they find and trust each other.
public enum GuardDogBundles {
    public static let appIdentifier = "com.pugglesoft.GuardDog"
    public static let filterIdentifier = "com.pugglesoft.GuardDog.Filter"
    public static let helperIdentifier = "com.pugglesoft.GuardDog.Helper"
    public static let commandLineIdentifier = "com.pugglesoft.GuardDog.cli"
    /// GuardDog's widgets: an app extension inside the app (`Contents/PlugIns/GuardDogWidgets.appex`).
    public static let widgetsIdentifier = "com.pugglesoft.GuardDog.Widgets"

    /// GuardDog Helper's launch agent. GuardDog's installer puts it in /Library/LaunchAgents, so launchd opens the helper
    /// for everyone who logs in to the Mac and opens it again whenever it quits. Only uninstalling GuardDog removes it.
    public static let helperAgentLabel = "com.pugglesoft.GuardDog.HelperAgent"
    public static let helperAgentPath = "/Library/LaunchAgents/com.pugglesoft.GuardDog.HelperAgent.plist"
    /// The launch agent that versions before 1.0.2 registered from inside the app (`Contents/Library/LaunchAgents`),
    /// which could be turned off. GuardDog takes that registration back, and a helper launched under this label quits at
    /// once, leaving the installed agent's helper to run.
    public static let legacyHelperAgentLabel = "com.pugglesoft.GuardDog.Helper"

    /// The key in the filter's Info.plist (in its `NetworkExtension` dictionary) that names its XPC service.
    public static let machServiceKey = "NEMachServiceName"

    /// The filter inside an app bundle: `Contents/Library/SystemExtensions/<identifier>.systemextension`.
    public static func filterBundleURL(inApp app: URL) -> URL {
        app.appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
            .appendingPathComponent(filterIdentifier + ".systemextension", isDirectory: true)
    }

    /// The name of the filter's XPC service, read from the Info.plist of the filter inside `app`: the clients always ask
    /// for the name the filter they came with registers, which changes with every version so an old filter that
    /// hasn't quit yet is never reached by mistake.
    public static func machServiceName(inApp app: URL) -> String? {
        let info = filterBundleURL(inApp: app).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let extensionInfo = plist["NetworkExtension"] as? [String: Any],
              let name = extensionInfo[machServiceKey] as? String, !name.isEmpty else { return nil }
        return name
    }

    /// The filter's version, from the same Info.plist ("1.0.0 (3)").
    public static func filterVersion(inApp app: URL) -> (short: String, build: String)? {
        let info = filterBundleURL(inApp: app).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let short = plist["CFBundleShortVersionString"] as? String, let build = plist["CFBundleVersion"] as? String else { return nil }
        return (short, build)
    }

    /// The code-signing requirement the filter holds its clients to: GuardDog's app, helper, widgets or command-line tool,
    /// signed by Apple-issued certificates of `team`, the team that signed the filter itself.
    public static func clientRequirement(team: String) -> String {
        let identifiers = [appIdentifier, helperIdentifier, widgetsIdentifier, commandLineIdentifier].map { "identifier \"\($0)\"" }
            .joined(separator: " or ")
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and (\(identifiers))"
    }

    /// The requirement a client holds the filter to: GuardDog's filter, signed by the same team.
    public static func filterRequirement(team: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(filterIdentifier)\""
    }

    /// A team identifier: ten capital letters and digits. Anything else can't be put into a requirement.
    public static func isTeamID(_ text: String) -> Bool {
        text.count == 10 && text.allSatisfy { ($0.isASCII && $0.isUppercase) || $0.isNumber }
    }
}

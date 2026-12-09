import Foundation

/// The apps already on the Mac, for the two groups setup can start with: Apple Apps, whose rules let Apple's apps
/// connect anywhere, and Third Party Apps, the same for the other apps installed so far, so the first days don't bring
/// an alert for every app. Either can be brought up to date later, for apps installed since.
public enum InstalledApps {
    public enum Kind: String, CaseIterable, Sendable {
        case apple
        case thirdParty

        public var groupID: UUID {
            switch self {
            case .apple: UUID(uuidString: "6775A7D0-0200-4000-8000-000000000200")!
            case .thirdParty: UUID(uuidString: "6775A7D0-0201-4000-8000-000000000201")!
            }
        }

        public var groupName: String {
            switch self {
            case .apple: "Apple Apps"
            case .thirdParty: "Third Party Apps"
            }
        }

        public var notes: String {
            switch self {
            case .apple: "Lets the apps that come from Apple connect anywhere: Safari, Mail, Music, the App Store and the others."
            case .thirdParty: "Lets the apps that were on the Mac when GuardDog was set up connect anywhere. Apps installed since still ask."
            }
        }

        /// Whether an app belongs in the group: signed by Apple (or Apple's own apps from the App Store), or signed by
        /// the App Store or an identified developer. Apps whose signature proves nothing get no rule.
        public func contains(_ app: ProcessIdentity) -> Bool {
            let isApple = app.signer == .apple || (app.signer == .appStore && app.bundleID?.hasPrefix("com.apple.") == true)
            switch self {
            case .apple: return isApple
            case .thirdParty: return !isApple && app.signer.isTrusted
            }
        }
    }

    /// Where apps are looked for: the Applications folders, and the folders in them (Utilities, a developer's own).
    public static let folders = ["/Applications", "/System/Applications"]

    /// The apps in `folders` and the folders directly inside them (not the apps inside apps), each checked quickly on
    /// disk; one per program, in name order.
    public static func scan(_ folders: [String] = folders) -> [ProcessIdentity] {
        var seen = Set<String>()
        var apps: [ProcessIdentity] = []
        for path in folders.flatMap({ bundles(in: $0, depth: 1) }) {
            let identity = CodeIdentityResolver.resolve(path: path, quick: true)
            guard !identity.path.isEmpty, identity.path != path, seen.insert(identity.key).inserted else { continue }
            apps.append(identity)
        }
        return apps.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static func bundles(in folder: String, depth: Int) -> [String] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder) else { return [] }
        var found: [String] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let path = (folder as NSString).appendingPathComponent(name)
            if name.hasSuffix(".app") {
                found.append(path)
            } else if depth > 0 {
                var isFolder: ObjCBool = false
                if manager.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
                    found += bundles(in: path, depth: depth - 1)
                }
            }
        }
        return found
    }

    /// The group of a kind, with a rule for each app it contains that it has no rule for yet: everything to add, or
    /// nothing when every app has one. Each rule lets the app connect anywhere, for as long as its code is signed the
    /// same way.
    public static func changes(_ kind: Kind, apps: [ProcessIdentity], existing: [Rule], library: RuleLibrary,
                               now: Date = Date()) -> RuleChanges {
        let covered = Set(existing.filter { $0.groupID == kind.groupID }.compactMap { $0.process.program?.identity.key })
        var keys = Set<String>()
        let rules = apps.filter { kind.contains($0) && !covered.contains($0.key) && keys.insert($0.key).inserted }.map { app in
            Rule(process: .program(ProgramMatch(identity: app)), direction: .outgoing, action: .allow, origin: .installedApps,
                 name: app.displayName, created: now, groupID: kind.groupID)
        }
        guard !rules.isEmpty else { return RuleChanges() }
        let groups = library.group(kind.groupID) == nil
            ? [RuleGroup(id: kind.groupID, name: kind.groupName, kind: .local, notes: kind.notes, created: now)] : []
        return RuleChanges(groups: groups, add: rules)
    }
}

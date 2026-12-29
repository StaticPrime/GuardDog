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
    /// Running, but its signature couldn't be read: it had already quit, or it's kept where macOS doesn't let GuardDog
    /// read. Known by where it is, and trusted no more than unsigned code.
    case unchecked

    public var title: String {
        switch self {
        case .apple: "Apple"
        case .appStore: "Mac App Store"
        case .developerID: "Identified developer"
        case .development: "Development build"
        case .adHoc: "Ad hoc signature"
        case .unsigned: "Not signed"
        case .invalid: "Signature broken"
        case .unchecked: "Couldn’t be checked"
        }
    }

    /// Whether the signature proves who made the program: Apple, the App Store, or a developer Apple identified.
    public var isTrusted: Bool {
        switch self {
        case .apple, .appStore, .developerID: true
        case .development, .adHoc, .unsigned, .invalid, .unchecked: false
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
    /// instead, so changing it loses its rules, except where a package manager or the Simulator keeps it (`stablePath`):
    /// there it's known by the path that stays the same, so an update keeps its rules. A broken signature always counts.
    public var key: String {
        // A program in the Simulator is never the Mac's own program of the same name.
        isSimulator ? signedKey + "/simulator" : signedKey
    }

    private var signedKey: String {
        switch signer {
        case .apple:
            return "apple:" + (signingID ?? path)
        case .appStore, .developerID, .development:
            if let teamID, let signingID { return teamID + ":" + signingID }
            return pathKey
        case .adHoc, .unsigned:
            return pathKey
        case .invalid:
            return "path:" + path + "#" + (cdhash ?? "")
        case .unchecked:
            // Never the key of the program it may be: its rules apply only while it can't be checked.
            return "unchecked:" + (path.isEmpty ? "id:" + (signingID ?? "") : location)
        }
    }

    private var pathKey: String {
        if let stablePath { return "path:" + stablePath }
        return "path:" + path + "#" + (cdhash ?? "")
    }

    /// Where the program is, as rules that go by path compare it: the path that survives updates when there is one.
    public var location: String { stablePath ?? path }

    /// The path that stays the same across versions, for a program a package manager or the Simulator keeps where each
    /// version or install has a folder of its own; nil elsewhere.
    ///
    /// - Homebrew: `/opt/homebrew/Cellar/wget/1.24.5/bin/wget` → `/opt/homebrew/opt/wget/bin/wget`, the link Homebrew
    ///   keeps to the version installed (`/usr/local` on Intel Macs alike); a cask's version folder becomes `*`.
    /// - Nix: `/nix/store/<hash>-curl-8.9.1-bin/bin/curl` → `/nix/store/*-curl/bin/curl`.
    /// - Apps in the Simulator: the device's and the install's folders become `*`.
    public var stablePath: String? { Self.stablePath(for: path) }

    public static func stablePath(for path: String) -> String? {
        for root in ["/opt/homebrew/", "/usr/local/", "/home/linuxbrew/.linuxbrew/"] {
            if path.hasPrefix(root + "Cellar/") {
                let parts = path.dropFirst((root + "Cellar/").count).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
                return root + "opt/" + parts[0] + "/" + parts[2]
            }
            if path.hasPrefix(root + "Caskroom/") {
                let parts = path.dropFirst((root + "Caskroom/").count).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
                return root + "Caskroom/" + parts[0] + "/*/" + parts[2]
            }
        }
        if path.hasPrefix("/nix/store/") {
            let parts = path.dropFirst("/nix/store/".count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty else { return nil }
            let entry = parts[0]
            // "<32-character hash>-<name>-<version>": the name ends where a dash is followed by a digit.
            guard entry.count > 33, entry.dropFirst(32).first == "-" else { return nil }
            let nameAndVersion = Array(entry.dropFirst(33))
            var end = nameAndVersion.count
            for index in nameAndVersion.indices.dropLast() where nameAndVersion[index] == "-" && nameAndVersion[index + 1].isNumber {
                end = index
                break
            }
            guard end > 0 else { return nil }
            return "/nix/store/*-" + String(nameAndVersion[..<end]) + "/" + parts[1]
        }
        if let devices = path.range(of: "/Library/Developer/CoreSimulator/Devices/") {
            // …/Devices/<device>/data/Containers/Bundle/Application/<install>/Example.app/Example
            let parts = path[devices.upperBound...].split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count > 7, parts[1] == "data", parts[2] == "Containers", parts[3] == "Bundle", parts[4] == "Application"
            else { return nil }
            return String(path[..<devices.upperBound]) + "*/data/Containers/Bundle/Application/*/" + parts[6...].joined(separator: "/")
        }
        return nil
    }

    /// Whether the program runs in the Simulator: an app installed there, or part of a simulated device's system.
    public var isSimulator: Bool {
        // Byte by byte, with the C library's search: asked of every connection, and twice for each side of every rule
        // compared (`key`, `appKey`). A search that compares characters as Unicode does costs many times as much, and
        // so does the standard library's `utf8.firstRange(of:)`, which isn't specialized and looks up type metadata at
        // every step (about 6 µs a path against 30 ns: with many rules, enough to keep the Map view's list busy).
        var path = path
        return path.withUTF8 { bytes in
            bytes.count >= Self.simulatorFolder.count && Self.simulatorFolder.withUnsafeBufferPointer { folder in
                memmem(bytes.baseAddress, bytes.count, folder.baseAddress, folder.count) != nil
            }
        }
    }

    private static let simulatorFolder = Array("/Library/Developer/CoreSimulator/".utf8)

    /// The app people know the program as: the outermost `.app` it sits in, else the program itself.
    public var appPath: String? { Self.outermostApp(forExecutable: path) }

    /// The app as a whole, as rules know it: its developer and where it is. A rule about one program of an app covers the
    /// app's other programs its developer signed, since GuardDog names them all by the app: a browser's connections often
    /// come from a helper app inside it. Only for a signature that names the developer (an identified developer
    /// or the App Store); nil for Apple's own (Xcode keeps general-purpose tools inside it) and for code whose signature
    /// proves nothing.
    public var appKey: String? {
        guard signer == .developerID || signer == .appStore, let teamID, !teamID.isEmpty, !isSimulator,
              let length = Self.outermostAppLength(path) else { return nil }
        return teamID + "@" + String(decoding: path.utf8.prefix(length), as: UTF8.self)
    }

    /// How many bytes of `path` its outermost app's path is (`outermostApp`), found by scanning them: the filter works
    /// it out for every connection it decides, and splitting the path into its parts takes a hundred times as long.
    static func outermostAppLength(_ path: String) -> Int? {
        var path = path
        return path.withUTF8 { bytes -> Int? in
            // The first ".app" that ends a part of the path, and isn't all of it.
            let (dot, a, p, slash): (UInt8, UInt8, UInt8, UInt8) = (0x2E, 0x61, 0x70, 0x2F)
            var index = 1
            while index + 3 < bytes.count {
                if bytes[index] == dot, bytes[index + 1] == a, bytes[index + 2] == p, bytes[index + 3] == p, bytes[index - 1] != slash,
                   index + 4 == bytes.count || bytes[index + 4] == slash {
                    return index + 4
                }
                index += 1
            }
            return nil
        }
    }

    /// "Safari", or the program's own name when it isn't inside an app ("curl"). A program named the reverse-domain way,
    /// as macOS's helper processes are, is called by the part after its developer's domain ("WebKit Networking" for
    /// com.apple.WebKit.Networking). A file named only after its version, as some tools' installers name them
    /// ("…/example-tool/versions/2.1.346"), says nothing about the program: it goes by its signing identifier ("example-tool"
    /// for com.example.example-tool) when the signature proves who gave it that.
    public var displayName: String {
        if let appPath {
            let name = (appPath as NSString).lastPathComponent
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        if path.isEmpty, let signingID { return Self.readableName(Self.withoutLinkerHash(signingID)) }
        let name = executableName
        if signer.isTrusted, let signingID, !signingID.isEmpty, Self.isVersionNumber(name), !Self.isVersionNumber(signingID) {
            return Self.readableName(signingID)
        }
        return Self.readableName(name)
    }

    /// Whether a file's name is only a version number ("2.1.346", "v20.11.0", "1.4.0-beta.2", "346"), not a name with
    /// a number in it ("python3.12", "7zz", "7-zip", "v8").
    static func isVersionNumber(_ name: String) -> Bool {
        var rest = name.utf8[...]
        let hasV = rest.first == UInt8(ascii: "v") || rest.first == UInt8(ascii: "V")
        if hasV { rest = rest.dropFirst() }
        var numbers = 0
        while true {
            let digits = rest.prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
            guard !digits.isEmpty else { return false }
            numbers += 1
            rest = rest[digits.endIndex...]
            guard rest.first == UInt8(ascii: ".") else { break }
            rest = rest.dropFirst()
        }
        guard let next = rest.first else { return numbers > 1 || !hasV }
        return numbers > 1 && "-+_".utf8.contains(next)
    }

    /// A program known only by the signing identifier macOS passed on with its connection, unchecked; nil without one.
    public static func unchecked(signingIdentifier: String?) -> ProcessIdentity? {
        guard let signingIdentifier, !signingIdentifier.isEmpty else { return nil }
        return ProcessIdentity(signingID: signingIdentifier, teamID: nil, signer: .unchecked, path: "", cdhash: nil)
    }

    /// A signing identifier without the hash the linker adds when it signs a program it builds ad hoc
    /// ("cargo-d0f0605cbc91c393" → "cargo").
    static func withoutLinkerHash(_ identifier: String) -> String {
        guard let dash = identifier.lastIndex(of: "-"), dash > identifier.startIndex else { return identifier }
        let hash = identifier[identifier.index(after: dash)...]
        guard hash.count >= 16, hash.allSatisfy(\.isHexDigit) else { return identifier }
        return String(identifier[..<dash])
    }

    /// "com.apple.WebKit.Networking" → "WebKit Networking"; a last word that only names the platform is left off, and
    /// with nothing else left, the company's name says more ("com.example.macos" → "Example", not "macos", which would
    /// read as macOS). Any other name stays as it is.
    static func readableName(_ name: String) -> String {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let domain = parts.first, (2...4).contains(domain.count),
              domain.allSatisfy({ $0.isASCII && $0.isLowercase }),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } })
        else { return name }
        var rest = Array(parts.dropFirst(2))
        if let last = rest.last, platformWords.contains(last.lowercased()) { rest.removeLast() }
        guard !rest.isEmpty else { return parts[1].prefix(1).uppercased() + parts[1].dropFirst() }
        return rest.joined(separator: " ")
    }

    /// Last words of a bundle identifier that name only the platform or the kind of program.
    private static let platformWords: Set<String> = ["mac", "macos", "macosx", "osx", "xos", "desktop", "app", "client"]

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

    /// Whether the program is one of macOS's own background programs (timed, apsd, Control Center): part of macOS, and
    /// not one of the apps that come with it, which people open themselves (Safari, Music, Stocks, Terminal). The Monitor
    /// lists these together, under macOS.
    public var isMacOSService: Bool {
        guard isMacOSComponent, !isSimulator else { return false }
        guard let appPath else { return true }
        return !Self.appFolders.contains { appPath.hasPrefix($0) }
    }

    /// Where the apps that come with macOS are kept: Safari lives on a volume of its own that macOS updates apart.
    private static let appFolders = ["/Applications/", "/System/Applications/", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/"]

    /// The path of the outermost `.app` an executable sits in: a helper app inside a browser belongs to the browser's app,
    /// Safari belongs to Safari.app. Nil for programs outside any app.
    public static func outermostApp(forExecutable path: String) -> String? {
        let components = (path as NSString).pathComponents
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else { return nil }
        return NSString.path(withComponents: Array(components[...index]))
    }

    /// What menus call programs, by key: each one's `displayName`, and where programs share one, what tells them apart.
    /// That's what varies among them: the helper or tool inside the app it's named after ("Brave Browser — Brave
    /// Browser Helper", the app itself staying plain), and a signature that proves nothing ("example-tool — ad hoc"). Copies
    /// still alike add the folders where they part ways ("…/zeus-cdc/…"), and builds at one path the start of their
    /// code's hash.
    public static func menuTitles(_ programs: [ProcessIdentity]) -> [String: String] {
        var unique: [ProcessIdentity] = []
        var seen = Set<String>()
        for program in programs where seen.insert(program.key).inserted { unique.append(program) }
        var titles: [String: String] = [:]
        for (name, group) in Dictionary(grouping: unique, by: \.displayName) {
            guard group.count > 1 else {
                titles[group[0].key] = name
                continue
            }
            let parts = group.map(\.partName), notes = group.map(\.signatureNote)
            let showsParts = Set(parts).count > 1, showsNotes = Set(notes).count > 1
            var details = group.map { _ in [String]() }
            for index in group.indices {
                if showsParts, let part = parts[index] { details[index].append(part) }
                if showsNotes, let note = notes[index] { details[index].append(note) }
            }
            // Those still alike: where they are, then which build.
            for alike in Dictionary(grouping: group.indices, by: { details[$0] }).values where alike.count > 1 {
                let places = Self.places(alike.map { (group[$0].path as NSString).deletingLastPathComponent })
                for (index, place) in zip(alike, places) where !place.isEmpty { details[index].append(place) }
            }
            for alike in Dictionary(grouping: group.indices, by: { details[$0] }).values where alike.count > 1 {
                for index in alike { if let hash = group[index].cdhash?.prefix(8), !hash.isEmpty { details[index].append("build " + hash) } }
            }
            for (index, program) in group.enumerated() {
                titles[program.key] = details[index].isEmpty ? name : name + " — " + details[index].joined(separator: ", ")
            }
        }
        return titles
    }

    /// The part of the app the program is, when it isn't the app's own program: the helper app, extension or XPC
    /// service it is ("Brave Browser Helper"), or the tool's own name ("copilot-runtime"). Nil outside an app.
    var partName: String? {
        guard let appPath else { return nil }
        let components = (path as NSString).pathComponents
        let outer = (appPath as NSString).pathComponents.count - 1
        let bundles = [".app", ".appex", ".xpc", ".systemextension"]
        if let inner = components.dropLast().lastIndex(where: { part in bundles.contains { part.hasSuffix($0) } }), inner > outer {
            return (components[inner] as NSString).deletingPathExtension
        }
        return (path as NSString).deletingLastPathComponent == appPath + "/Contents/MacOS" ? nil : executableName
    }

    /// What a signature that proves nothing says, in a word or two; nil for a signature that does.
    var signatureNote: String? {
        if isSimulator { return "Simulator" }
        switch signer {
        case .apple, .appStore, .developerID: return nil
        case .development: return "development build"
        case .adHoc: return "ad hoc"
        case .unsigned: return "not signed"
        case .invalid: return "signature broken"
        case .unchecked: return "not checked"
        }
    }

    /// Folders told apart, each by the fewest of its last parts that no other ends with, leaving out the parts at the
    /// end all of them have ("…/zeus-cdc/…", "…/wt-49ee293/terraform/atc-mssql/…"). One folder for all, nothing.
    static func places(_ folders: [String]) -> [String] {
        guard Set(folders).count > 1 else { return folders.map { _ in "" } }
        let parts = folders.map { ($0 as NSString).pathComponents }
        let shortest = parts.map(\.count).min() ?? 0
        var trail = 0
        while trail < shortest - 1, parts.allSatisfy({ $0[$0.count - 1 - trail] == parts[0][parts[0].count - 1 - trail] }) { trail += 1 }
        let heads = parts.map { Array($0.dropLast(trail)) }
        return heads.indices.map { index in
            let head = heads[index]
            var count = 1
            while count < head.count, heads.indices.contains(where: { $0 != index && heads[$0].suffix(count).elementsEqual(head.suffix(count)) }) {
                count += 1
            }
            // All but the root: the whole folder, rather than "…/" for a lone "/".
            if count == head.count - 1, head.first == "/" { count = head.count }
            let shown = head.suffix(count)
            let text = shown.first == "/" ? "/" + shown.dropFirst().joined(separator: "/") : (count < head.count ? "…/" : "") + shown.joined(separator: "/")
            return text + (trail > 0 ? "/…" : "")
        }
    }

    /// The kernel and the rare connection the system hands over without saying which program made it.
    public static let unknown = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "", cdhash: nil)

    public var isUnknown: Bool { path.isEmpty && signingID == nil }
}

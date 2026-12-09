import Foundation

/// The Public Suffix List (publicsuffix.org): the parts of names under which anyone can register a name of their own,
/// such as "com", "co.uk" or "github.io". It says which part of a host name someone registered: its domain.
///
/// The list's rules are names, `*.` wildcards (every label under the name is a suffix) and `!` exceptions (that name
/// isn't one, though a wildcard would make it so). A name no rule covers has its last label as its suffix.
public struct PublicSuffixList: Sendable {
    private var rules: Set<String> = []
    private var wildcards: Set<String> = []
    private var exceptions: Set<String> = []

    /// Reads the list as publicsuffix.org publishes it: a rule a line, `//` comments, blank lines.
    public init(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let rule = line.split(separator: " ").first.map(String.init)?.lowercased() ?? ""
            guard !rule.isEmpty, !rule.hasPrefix("//") else { continue }
            let ascii = Self.ascii(rule)
            if ascii.hasPrefix("!") {
                exceptions.insert(String(ascii.dropFirst()))
            } else if ascii.hasPrefix("*.") {
                wildcards.insert(String(ascii.dropFirst(2)))
            } else {
                rules.insert(ascii)
            }
        }
    }

    public var ruleCount: Int { rules.count + wildcards.count + exceptions.count }

    /// The list GuardDog loaded at launch, if it has one (see `load(from:)`).
    public static var current: PublicSuffixList? {
        lock.withLock { loaded }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: PublicSuffixList?

    /// Loads the list from a file (shipped beside the app), for `DomainName.registrable`.
    @discardableResult
    public static func load(from url: URL) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let list = PublicSuffixList(text)
        guard list.ruleCount > 0 else { return false }
        lock.withLock { loaded = list }
        return true
    }

    /// Loads the list from `public_suffix_list.dat` in a bundle's resources, if it's there.
    @discardableResult
    public static func load(from bundle: Bundle) -> Bool {
        guard let url = bundle.url(forResource: "public_suffix_list", withExtension: "dat") else { return false }
        return load(from: url)
    }

    /// The public suffix a host name ends in: "co.uk" for "news.bbc.co.uk".
    public func suffix(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard !labels.isEmpty else { return host }
        // The longest rule that matches wins; an exception means its parent is the suffix.
        for count in stride(from: labels.count, through: 1, by: -1) {
            let candidate = labels.suffix(count).joined(separator: ".")
            if exceptions.contains(candidate) { return labels.suffix(count - 1).joined(separator: ".") }
            if rules.contains(candidate) { return candidate }
            if count >= 2, wildcards.contains(labels.suffix(count - 1).joined(separator: ".")) { return candidate }
        }
        return labels.last ?? host
    }

    /// The domain someone registered: the public suffix and one label more. A name that is itself a suffix is its own
    /// domain.
    public func registrable(_ host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        let suffixLabels = suffix(of: host).split(separator: ".").count
        guard labels.count > suffixLabels else { return host.lowercased() }
        return labels.suffix(suffixLabels + 1).joined(separator: ".")
    }

    /// The list writes international suffixes in Unicode; names on the wire are in Punycode.
    private static func ascii(_ rule: String) -> String {
        guard rule.unicodeScalars.contains(where: { !$0.isASCII }) else { return rule }
        return rule.split(separator: ".", omittingEmptySubsequences: false).map { label -> String in
            let text = String(label)
            guard text.unicodeScalars.contains(where: { !$0.isASCII }), let encoded = Punycode.encode(text) else { return text }
            return "xn--" + encoded
        }.joined(separator: ".")
    }
}

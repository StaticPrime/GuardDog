import Foundation

/// What a host name says about itself: the domain it belongs to, and how an international name is written.
public enum DomainName {
    /// The domain a name belongs to, the part someone registered: "www.example.com" → "example.com",
    /// "news.bbc.co.uk" → "bbc.co.uk". A name with no dot, or one that is itself a public suffix, is its own domain.
    ///
    /// The suffixes come from the Public Suffix List when it's been loaded (`PublicSuffixList.current`), else from a
    /// short built-in list of the common ones under which names are registered at the third level.
    public static func registrable(_ host: String) -> String {
        if let list = PublicSuffixList.current { return list.registrable(host) }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if multiLabelSuffixes.contains(lastTwo) { return labels.suffix(3).joined(separator: ".") }
        return lastTwo
    }

    /// Public suffixes of two labels that names are commonly registered under.
    static let multiLabelSuffixes: Set<String> = {
        let countryForms = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "nic", "mil"]
        let countries = ["uk", "au", "nz", "jp", "kr", "za", "in", "br", "mx", "ar", "cn", "hk", "tw", "sg", "my", "id", "th", "ph",
                         "tr", "il", "eg", "ng", "ke", "pk", "sa", "ae", "ua", "pe", "co", "ve", "ec", "uy", "vn", "bd", "np", "lk"]
        var suffixes = Set(countries.flatMap { country in countryForms.map { "\($0).\(country)" } })
        // Hosting services that give every customer a name of their own.
        suffixes.formUnion(["github.io", "gitlab.io", "pages.dev", "workers.dev", "netlify.app", "vercel.app", "herokuapp.com",
                            "azurewebsites.net", "cloudfront.net", "blogspot.com", "fly.dev", "web.app", "firebaseapp.com"])
        return suffixes
    }()

    /// Whether any label of a name is written in Punycode ("xn--…"): an international name, which can look like
    /// another name.
    public static func isInternational(_ host: String) -> Bool {
        host.split(separator: ".").contains { $0.lowercased().hasPrefix("xn--") }
    }

    /// An international name as people read it: "xn--bcher-kva.example" → "bücher.example". Labels that aren't
    /// Punycode, or can't be read, stay as they are.
    public static func unicode(_ host: String) -> String {
        host.split(separator: ".", omittingEmptySubsequences: false).map { label -> String in
            guard label.lowercased().hasPrefix("xn--"), let decoded = Punycode.decode(String(label.dropFirst(4))) else { return String(label) }
            return decoded
        }.joined(separator: ".")
    }
}

/// Punycode (RFC 3492), the way international names are written in ASCII.
enum Punycode {
    private static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    static func decode(_ input: String) -> String? {
        var output: [UnicodeScalar] = []
        let scalars = Array(input.unicodeScalars)
        var position = 0
        if let delimiter = scalars.lastIndex(of: "-") {
            for scalar in scalars[..<delimiter] {
                guard scalar.isASCII else { return nil }
                output.append(scalar)
            }
            position = delimiter + 1
        }
        var n = initialN, i = 0, bias = initialBias
        while position < scalars.count {
            let oldI = i
            var weight = 1
            var k = base
            while true {
                guard position < scalars.count, let digit = Self.digit(scalars[position]) else { return nil }
                position += 1
                let (product, overflow) = digit.multipliedReportingOverflow(by: weight)
                guard !overflow, i <= Int(Int32.max) - product else { return nil }
                i += product
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if digit < t { break }
                weight *= base - t
                k += base
            }
            bias = adapt(i - oldI, output.count + 1, oldI == 0)
            n += i / (output.count + 1)
            i %= output.count + 1
            guard let scalar = UnicodeScalar(n) else { return nil }
            output.insert(scalar, at: i)
            i += 1
        }
        var result = ""
        result.unicodeScalars.append(contentsOf: output)
        return result
    }

    /// Writes one label in Punycode, without the "xn--" prefix.
    static func encode(_ input: String) -> String? {
        let scalars = input.unicodeScalars.map { Int($0.value) }
        var output = scalars.filter { $0 < 0x80 }.compactMap(UnicodeScalar.init).map(Character.init).map(String.init).joined()
        let basicCount = output.count
        var handled = basicCount
        if basicCount > 0 { output += "-" }
        var n = initialN, delta = 0, bias = initialBias
        while handled < scalars.count {
            guard let m = scalars.filter({ $0 >= n }).min() else { return nil }
            let (step, overflow) = (m - n).multipliedReportingOverflow(by: handled + 1)
            guard !overflow else { return nil }
            delta += step
            n = m
            for scalar in scalars {
                if scalar < n { delta += 1 }
                guard scalar == n else { continue }
                var q = delta
                var k = base
                while true {
                    let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                    if q < t { break }
                    output.append(character(t + (q - t) % (base - t)))
                    q = (q - t) / (base - t)
                    k += base
                }
                output.append(character(q))
                bias = adapt(delta, handled + 1, handled == basicCount)
                delta = 0
                handled += 1
            }
            delta += 1
            n += 1
        }
        return output
    }

    private static func character(_ digit: Int) -> Character {
        Character(UnicodeScalar(UInt8(digit < 26 ? digit + 0x61 : digit - 26 + 0x30)))
    }

    private static func digit(_ scalar: UnicodeScalar) -> Int? {
        switch scalar.value {
        case 0x30...0x39: Int(scalar.value) - 0x30 + 26
        case 0x41...0x5A: Int(scalar.value) - 0x41
        case 0x61...0x7A: Int(scalar.value) - 0x61
        default: nil
        }
    }

    private static func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
        var delta = first ? delta / damp : delta / 2
        delta += delta / points
        var k = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }
}

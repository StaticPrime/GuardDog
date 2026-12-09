import CryptoKit
import Foundation
import Security

/// Pinning a DNS server's key: the SHA-256 of a certificate's SubjectPublicKeyInfo, in base64, as a server's own
/// settings give it ("SPKI pins", RFC 7469's form, which DNS over TLS's key-pinned profile, RFC 7858, uses too).
///
/// How a server with pins is checked, during its TLS handshake, for DNS over HTTPS, TLS and QUIC alike:
///
/// - **A certificate macOS trusts for the server's name** must also carry a pinned key, anywhere in its chain (the
///   server's own, an intermediate's or the root's). Trust alone isn't enough: that's what pinning is for, should an
///   authority ever issue a certificate for the name to someone else.
/// - **A certificate macOS doesn't trust** (one the server made itself, one from a private authority, one for another
///   name) is accepted when the server's own key is pinned. That's enough by itself: the handshake only completes if
///   the server holds that key's private half, so the pin says which server it is better than any authority could, and
///   self-hosted resolvers often have no publicly trusted certificate. Neither the name nor the dates are checked then:
///   the pin names the key, whatever the certificate around it says.
/// - **A pinned key further up an untrusted chain** (a private authority's) counts only if the chain really leads to
///   it: the server's certificate is checked as macOS checks any, with that certificate as the one root trusted, for
///   the server's name and today's date. The other certificates in a chain are only what the server sent, so a pin
///   for one of them proves nothing unless their signatures do.
public enum DNSPins {
    /// A pin as people paste it, made plain: spaces trimmed, a leading "sha256/" (or "pin-sha256=" and its quotes) taken
    /// off. Nil for anything that isn't the base64 of a SHA-256.
    public static func normalized(_ text: String) -> String? {
        var pin = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["pin-sha256=", "sha256/", "sha256:"] where pin.lowercased().hasPrefix(prefix) {
            pin.removeFirst(prefix.count)
        }
        pin = pin.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        guard let data = Data(base64Encoded: pin), data.count == SHA256.byteCount else { return nil }
        return data.base64EncodedString()
    }

    /// The pins in what someone typed: one or more, on separate lines or between commas. Nil if any isn't a pin.
    public static func parse(_ text: String) -> [String]? {
        var pins: [String] = []
        for piece in text.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == "\r" }) {
            let piece = piece.trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else { continue }
            guard let pin = normalized(piece) else { return nil }
            if !pins.contains(pin) { pins.append(pin) }
        }
        return pins
    }

    /// The pin for a certificate's key: the SHA-256 of its SubjectPublicKeyInfo, in base64. Nil if its bytes can't be
    /// read as a certificate.
    public static func pin(ofCertificate der: Data) -> String? {
        subjectPublicKeyInfo(ofCertificate: der).map { Data(SHA256.hash(data: $0)).base64EncodedString() }
    }

    public static func pin(of certificate: SecCertificate) -> String? {
        pin(ofCertificate: SecCertificateCopyData(certificate) as Data)
    }

    /// The SubjectPublicKeyInfo in a certificate's DER bytes, whole (its tag and length included), as RFC 5280 has it:
    /// the seventh field of the to-be-signed certificate, or the sixth when there's no version.
    public static func subjectPublicKeyInfo(ofCertificate der: Data) -> Data? {
        let bytes = [UInt8](der)
        guard let certificate = DER.element(bytes, at: 0), certificate.tag == 0x30,
              let signed = DER.element(bytes, at: certificate.content.lowerBound), signed.tag == 0x30 else { return nil }
        var offset = signed.content.lowerBound
        // The version: [0], only there for version 2 and 3 certificates.
        if let version = DER.element(bytes, at: offset), version.tag == 0xA0 { offset = version.end }
        // The serial number, the signature's algorithm, the issuer, the validity, the subject.
        for tag: UInt8 in [0x02, 0x30, 0x30, 0x30, 0x30] {
            guard let field = DER.element(bytes, at: offset), field.tag == tag, field.end <= signed.content.upperBound else { return nil }
            offset = field.end
        }
        guard let key = DER.element(bytes, at: offset), key.tag == 0x30, key.end <= signed.content.upperBound else { return nil }
        return Data(bytes[offset..<key.end])
    }

    /// What checking a server's certificates against its pins found.
    public enum Verdict: Equatable, Sendable {
        /// No pins: macOS trusts the certificate for the server's name, as it would anyway.
        case trusted
        /// A certificate macOS trusts, with a pinned key in its chain.
        case pinnedTrusted
        /// The server's own key is pinned (its certificate needn't be trusted).
        case pinnedKey
        /// The chain leads to a pinned authority's key, for the server's name.
        case pinnedAuthority
        /// Turned down, and why, in words for the DNS page.
        case rejected(String)

        public var isAccepted: Bool {
            if case .rejected = self { return false }
            return true
        }
    }

    /// The decision, apart from the Security framework: whether macOS trusts the chain (and why not), each certificate's
    /// pin from the server's own up, the pins set, and a check that the chain leads to the certificate at an index when
    /// that certificate is the one root trusted.
    public static func decide(trusted: Bool, problem: String?, chainPins: [String?], pins: Set<String>,
                              leadsTo: (Int) -> Bool) -> Verdict {
        guard !pins.isEmpty else {
            return trusted ? .trusted : .rejected(problem ?? "The server’s certificate isn’t trusted.")
        }
        if trusted {
            return chainPins.contains { $0.map(pins.contains) ?? false } ? .pinnedTrusted
                : .rejected("The server’s certificate is trusted, but none of its keys is pinned.")
        }
        if let own = chainPins.first ?? nil, pins.contains(own) { return .pinnedKey }
        var pinnedAbove = false
        for (index, pin) in chainPins.enumerated().dropFirst() where pin.map(pins.contains) ?? false {
            if leadsTo(index) { return .pinnedAuthority }
            pinnedAbove = true
        }
        return .rejected(pinnedAbove ? "The server’s certificate doesn’t lead to its pinned key, for its name and today’s date."
                                     : "The server’s key isn’t pinned, and its certificate isn’t trusted.")
    }

    /// Checks the certificates a server showed, as its TLS handshake hands them over, against its pins. `serverName` is
    /// the name its certificate must have, where a name counts.
    public static func check(_ trust: SecTrust, pins: [String], serverName: String?) -> Verdict {
        if let serverName { SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, serverName as CFString)) }
        var error: CFError?
        let trusted = SecTrustEvaluateWithError(trust, &error)
        let problem = error.map { CFErrorCopyDescription($0) as String }
        let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
        return decide(trusted: trusted, problem: problem, chainPins: chain.map { pin(of: $0) },
                      pins: Set(pins.compactMap(normalized))) { index in
            SecTrustSetAnchorCertificates(trust, [chain[index]] as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
            return SecTrustEvaluateWithError(trust, nil)
        }
    }
}

/// Reading DER, as much as finding a certificate's key needs.
private enum DER {
    /// The element at `offset`: its tag, where its content is, and where it ends. Nil if it runs past the bytes or isn't
    /// written as DER has it (a length in more than four bytes, or the indefinite form).
    static func element(_ bytes: [UInt8], at offset: Int) -> (tag: UInt8, content: Range<Int>, end: Int)? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var index = offset + 1
        var length = Int(bytes[index])
        index += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count), index + count <= bytes.count else { return nil }
            length = 0
            for _ in 0..<count {
                length = length << 8 | Int(bytes[index])
                index += 1
            }
        }
        guard length <= bytes.count - index else { return nil }
        return (tag, index..<index + length, index + length)
    }
}

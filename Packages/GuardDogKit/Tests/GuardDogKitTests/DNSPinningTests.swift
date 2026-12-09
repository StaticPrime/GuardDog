import Foundation
import Security
import Testing
@testable import GuardDogKit

/// Certificates made for these tests (with OpenSSL), and their keys' pins as `openssl x509 -pubkey | openssl pkey -pubin
/// -outform der | openssl dgst -sha256 -binary | base64` prints them. All are for dns.example.net, valid during 2026.
enum TestCertificates {
    /// Made by the server itself (P-256), for dns.example.net.
    static let selfSigned = der("""
        MIIBpTCCAUygAwIBAgIUaaW9u6+3jIdrj7BjzKfPLBVe4TswCgYIKoZIzj0EAwIwGjEYMBYGA1UEAwwPZG5zLmV4YW1wbGUubmV0MB4XDTI2MDEwMTAwMDAw
        MFoXDTI2MTIzMTAwMDAwMFowGjEYMBYGA1UEAwwPZG5zLmV4YW1wbGUubmV0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEUJwcMI0uiT599M1NW59MDnyu
        QPAj8hLtLvMe4+TexrAgHtmnqdOUw3CTyF1ENMpyzMO7rPrbQ94ScG/FDXIoV6NwMG4wDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAww
        CgYIKwYBBQUHAwEwGgYDVR0RBBMwEYIPZG5zLmV4YW1wbGUubmV0MB0GA1UdDgQWBBTQjuLOYHpV8rR4XPepG/G4S9i2/zAKBggqhkjOPQQDAgNHADBEAiAb
        cH8xLPibxJ0TSPSbHGBNdBxdQAYUoIXZzGtdViSqIQIgJ4R048fKPPQPdrmpVCA24aPa7ih0SopkfPjlL4KRhb4=
        """)
    static let selfSignedPin = "uApfxU+om+philGZaqh3nHpI7L8X09hsAUpE8gxmsZc="

    /// A private authority, "GuardDog Test Resolver CA" (P-256), valid 2025 to 2030.
    static let authority = der("""
        MIIBjDCCATKgAwIBAgIUGSDx0GVGX6n0wCm4IPVlYMnYRpEwCgYIKoZIzj0EAwIwJDEiMCAGA1UEAwwZR3VhcmREb2cgVGVzdCBSZXNvbHZlciBDQTAeFw0y
        NTAxMDEwMDAwMDBaFw0zMDAxMDEwMDAwMDBaMCQxIjAgBgNVBAMMGUd1YXJkRG9nIFRlc3QgUmVzb2x2ZXIgQ0EwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNC
        AASexwHV3jqDgaZXcblWnj2ajtFOUf8sYG1cptmMKNbt+qe06yYDWO/krbOqIwKFetNTrPDpgBsa02mWzFGICz6mo0IwQDAPBgNVHRMBAf8EBTADAQH/MA4G
        A1UdDwEB/wQEAwIBBjAdBgNVHQ4EFgQUXYGqJm+mCI1as8OeDzW1mhKJ/2QwCgYIKoZIzj0EAwIDSAAwRQIgHhnL3hKDuIzGzW5WulYojCRM2vJWJMnd6RhE
        XFweRpICIQDXYczOlF0GBE87MNc5dZPHAoIGv1RyZkZT3P6tUZ0wng==
        """)
    static let authorityPin = "/OSO4RUxWf64YGW+hp3kNh/++l3AYVrZbhw4jWg1r/4="

    /// The authority's certificate for dns.example.net (P-256).
    static let issued = der("""
        MIIBwDCCAWegAwIBAgICEJIwCgYIKoZIzj0EAwIwJDEiMCAGA1UEAwwZR3VhcmREb2cgVGVzdCBSZXNvbHZlciBDQTAeFw0yNjAxMDEwMDAwMDBaFw0yNjEy
        MzEwMDAwMDBaMBoxGDAWBgNVBAMMD2Rucy5leGFtcGxlLm5ldDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABBLu1G3SWy+KBACNyiJGYqg5aeFQ0DSyEUh0
        btRleP8ICBOnTLKs6akRZw1uxFVEKC2YP3oj6N64f33HYeeH9XmjgZIwgY8wDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAwwCgYIKwYB
        BQUHAwEwGgYDVR0RBBMwEYIPZG5zLmV4YW1wbGUubmV0MB0GA1UdDgQWBBRhoTkqOpHYVw5JF9gbXChDsMbELzAfBgNVHSMEGDAWgBRdgaomb6YIjVqzw54P
        NbWaEon/ZDAKBggqhkjOPQQDAgNHADBEAiBxrkdXYkho5FKm1L270cmLOoQzScwbZULclCuA27JRzAIgZPfV0tRgNZ08mHY1yVgIR9U8GgnXHBFiikkZSd0g
        gmU=
        """)
    static let issuedPin = "WcCMiUGYF91uq24MYKnsKxLFUWDoN9fDhMP5xl3mSfA="

    /// Made by the server itself, with an RSA key (2048 bits): a longer key, its lengths in two bytes.
    static let rsa = der("""
        MIIDMjCCAhqgAwIBAgIUYqH387AbUBt+2QlkyglMvdgD+cYwDQYJKoZIhvcNAQELBQAwGjEYMBYGA1UEAwwPZG5zLmV4YW1wbGUubmV0MB4XDTI2MDEwMTAw
        MDAwMFoXDTI2MTIzMTAwMDAwMFowGjEYMBYGA1UEAwwPZG5zLmV4YW1wbGUubmV0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAoa1IqwSjIJU/
        5f1avv96QivzOJeQxoOKcXNtErsJUo7E/GOuygndS8m5YYyLCthpSanDn+AyCGe902NyHxhNx1ku5H6ylSYLbKo+viEja68NGA0c1Wm2rEPZqDj7RCHZ/sJb
        lpFL3YxlbWfZlgvnT4YtI7z3qGPRPURP2Zvij/TfHR28RT/hOqCrR46TngTmdJNyY5/jVLxpszYOzcLxUk6AGN9CBuEUmZ1ccy/ySqaTl/snXsQfMHAj1hqa
        9TdZmhcGrsmtiHWo9W/1PiMlMnvZaLgDE367mzY0PyppKmldeCUjLIPmY1QVlg9KVrBlkToevqmx+QtTS9dof33cWQIDAQABo3AwbjAMBgNVHRMBAf8EAjAA
        MA4GA1UdDwEB/wQEAwIFoDATBgNVHSUEDDAKBggrBgEFBQcDATAaBgNVHREEEzARgg9kbnMuZXhhbXBsZS5uZXQwHQYDVR0OBBYEFGRBmY/iQv3pPYhX//wi
        HhAgZO33MA0GCSqGSIb3DQEBCwUAA4IBAQBcTLydOTBTH+zDcgIFLmsf5pWq0Z2Mma8VKQ1nBa76489e8pUKF2yofKvmW3+eQKyhuhiqz7sn1MYM4emSIIS2
        SmXgnZK/ELeZu5TUbz2n97iZWxb8MrVxYsPMeF9Wv+6QSoU2Kr33k48jkkdZHiTs9q9BTAvsYAOWeR5J6ZZnjHNQKZoWITn/SCvdZB4nGWWdV7TD5WK1xSsQ
        PtKj/Gk4XZch8xEFcGRGY/bYlwiegR7aENueSvw/pzy1yAV470WeENgiNUwniVUb29FA/MIw2v3joALph0StUTXKZab0MYLGLPUGu5jke1WvrmS0OPTTGJA4
        krzQSYXVPlz6RXnl
        """)
    static let rsaPin = "srkfM2NX98FWfJCGRuOq/1igQSzgZEl1cXAjMN5aO3Y="

    static func der(_ base64: String) -> Data {
        Data(base64Encoded: base64.filter { !$0.isWhitespace })!
    }

    static func certificate(_ der: Data) -> SecCertificate {
        SecCertificateCreateWithData(nil, der as CFData)!
    }

    /// The handshake's certificates as a server would show them, checked as on `date` (mid-2026 unless said), without
    /// reaching out for anything.
    static func trust(_ chain: [Data], date: String = "2026-06-01T00:00:00Z") -> SecTrust {
        var trust: SecTrust?
        SecTrustCreateWithCertificates(chain.map(certificate) as CFArray, SecPolicyCreateSSL(true, "dns.example.net" as CFString), &trust)
        SecTrustSetVerifyDate(trust!, ISO8601DateFormatter().date(from: date)! as CFDate)
        SecTrustSetNetworkFetchAllowed(trust!, false)
        return trust!
    }
}

/// Key pins: read as people paste them, worked out from certificates, and checked against a server's certificates.
struct DNSPinningTests {
    typealias C = TestCertificates

    @Test("a pin is read however it's pasted: bare, with sha256/ or pin-sha256=\"…\", with spaces; anything not a SHA-256 in base64 is refused")
    func normalizing() {
        let pin = C.selfSignedPin
        for text in [pin, "  \(pin)\n", "sha256/\(pin)", "SHA256/\(pin)", "pin-sha256=\"\(pin)\"", "pin-sha256='\(pin)'", "sha256:\(pin)"] {
            #expect(DNSPins.normalized(text) == pin, "\(text)")
        }
        let short = Data(repeating: 7, count: 20).base64EncodedString()
        for text in ["", "pin", String(pin.dropLast()), short, "sha256/", pin + pin, "uApfxU+om+philGZaqh3nHpI7L8X09hsAUpE8gxmsZc"] {
            #expect(DNSPins.normalized(text) == nil, "\(text)")
        }
    }

    @Test("several pins, on lines or between commas, each once; one that isn't a pin spoils the lot")
    func parsing() {
        let text = "\(C.selfSignedPin)\n sha256/\(C.authorityPin) ,\(C.selfSignedPin)\r\n\n"
        #expect(DNSPins.parse(text) == [C.selfSignedPin, C.authorityPin])
        #expect(DNSPins.parse("") == [] && DNSPins.parse(" \n , ") == [])
        #expect(DNSPins.parse("\(C.selfSignedPin)\nnot a pin") == nil)
    }

    @Test("a certificate's pin is the SHA-256 of its SubjectPublicKeyInfo, as OpenSSL works it out: elliptic-curve and RSA keys, a self-made and an issued certificate")
    func pinsOfCertificates() throws {
        #expect(DNSPins.pin(ofCertificate: C.selfSigned) == C.selfSignedPin)
        #expect(DNSPins.pin(ofCertificate: C.authority) == C.authorityPin)
        #expect(DNSPins.pin(ofCertificate: C.issued) == C.issuedPin)
        #expect(DNSPins.pin(ofCertificate: C.rsa) == C.rsaPin)
        #expect(DNSPins.pin(of: C.certificate(C.rsa)) == C.rsaPin)
        // The key's own bytes: an EC key's info is 91 bytes, starting with its algorithm.
        let info = try #require(DNSPins.subjectPublicKeyInfo(ofCertificate: C.selfSigned))
        #expect(info.count == 91 && info.prefix(4) == Data([0x30, 0x59, 0x30, 0x13]))
        #expect(try #require(DNSPins.subjectPublicKeyInfo(ofCertificate: C.rsa)).count == 294)
    }

    @Test("bytes that aren't a certificate have no pin: cut short anywhere, empty, or something else: catches reading past the end")
    func notCertificates() {
        #expect(DNSPins.pin(ofCertificate: Data()) == nil)
        #expect(DNSPins.pin(ofCertificate: Data("not a certificate".utf8)) == nil)
        for length in 0..<C.selfSigned.count {
            if let pin = DNSPins.pin(ofCertificate: C.selfSigned.prefix(length)) { Issue.record("a pin from \(length) bytes: \(pin)") }
        }
        // An indefinite length, and one in more bytes than there are.
        #expect(DNSPins.pin(ofCertificate: Data([0x30, 0x80, 0x30, 0x80, 0x00, 0x00])) == nil)
        #expect(DNSPins.pin(ofCertificate: Data([0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF])) == nil)
    }

    @Test("the decision: trusted servers need a pinned key somewhere in their chain; untrusted ones their own key pinned, or a chain that leads to a pinned authority")
    func deciding() {
        let pins: Set = ["own", "authority"]
        let never: (Int) -> Bool = { _ in Issue.record("no chain to check"); return false }
        #expect(DNSPins.decide(trusted: true, problem: nil, chainPins: ["x"], pins: [], leadsTo: never) == .trusted)
        #expect(DNSPins.decide(trusted: false, problem: "expired", chainPins: ["x"], pins: [], leadsTo: never) == .rejected("expired"))
        #expect(DNSPins.decide(trusted: true, problem: nil, chainPins: ["x", "authority"], pins: pins, leadsTo: never) == .pinnedTrusted)
        #expect(DNSPins.decide(trusted: true, problem: nil, chainPins: ["x", "y"], pins: pins, leadsTo: never)
            == .rejected("The server’s certificate is trusted, but none of its keys is pinned."))
        #expect(DNSPins.decide(trusted: false, problem: "untrusted", chainPins: ["own", "y"], pins: pins, leadsTo: never) == .pinnedKey)
        #expect(DNSPins.decide(trusted: false, problem: nil, chainPins: ["x", "y", "authority"], pins: pins) { $0 == 2 } == .pinnedAuthority)
        #expect(DNSPins.decide(trusted: false, problem: nil, chainPins: ["x", "authority"], pins: pins) { _ in false }
            == .rejected("The server’s certificate doesn’t lead to its pinned key, for its name and today’s date."))
        #expect(DNSPins.decide(trusted: false, problem: nil, chainPins: ["x", nil], pins: pins, leadsTo: never)
            == .rejected("The server’s key isn’t pinned, and its certificate isn’t trusted."))
        #expect(DNSPins.decide(trusted: false, problem: nil, chainPins: [], pins: pins, leadsTo: never).isAccepted == false)
        #expect(DNSPins.Verdict.pinnedKey.isAccepted && !DNSPins.Verdict.rejected("x").isAccepted)
    }

    @Test("a certificate the server made itself is accepted with its key pinned, and only then")
    func selfMade() {
        #expect(DNSPins.check(C.trust([C.selfSigned]), pins: [C.selfSignedPin], serverName: "dns.example.net") == .pinnedKey)
        #expect(DNSPins.check(C.trust([C.rsa]), pins: ["sha256/" + C.rsaPin], serverName: "dns.example.net") == .pinnedKey)
        #expect(!DNSPins.check(C.trust([C.selfSigned]), pins: [C.authorityPin], serverName: "dns.example.net").isAccepted)
        #expect(!DNSPins.check(C.trust([C.selfSigned]), pins: [], serverName: "dns.example.net").isAccepted, "no pins: as macOS checks it")
        // The pin names the key, whatever the certificate says: its name and dates aren't what's trusted.
        #expect(DNSPins.check(C.trust([C.selfSigned]), pins: [C.selfSignedPin], serverName: "other.example.net") == .pinnedKey)
        #expect(DNSPins.check(C.trust([C.selfSigned], date: "2027-06-01T00:00:00Z"), pins: [C.selfSignedPin], serverName: "dns.example.net") == .pinnedKey)
    }

    @Test("a private authority's pin: accepted when the chain leads to it, for the server's name and date; refused for another name, after the certificate expires, or a chain it didn't sign")
    func privateAuthority() {
        #expect(DNSPins.check(C.trust([C.issued, C.authority]), pins: [C.authorityPin], serverName: "dns.example.net") == .pinnedAuthority)
        #expect(DNSPins.check(C.trust([C.issued, C.authority]), pins: [C.issuedPin], serverName: "dns.example.net") == .pinnedKey)
        #expect(DNSPins.check(C.trust([C.issued, C.authority]), pins: [C.authorityPin], serverName: "other.example.net")
            == .rejected("The server’s certificate doesn’t lead to its pinned key, for its name and today’s date."))
        #expect(!DNSPins.check(C.trust([C.issued, C.authority], date: "2027-06-01T00:00:00Z"), pins: [C.authorityPin],
                               serverName: "dns.example.net").isAccepted, "expired")
        // A certificate of its own, shown with the authority's: the authority never signed it.
        #expect(!DNSPins.check(C.trust([C.selfSigned, C.authority]), pins: [C.authorityPin], serverName: "dns.example.net").isAccepted)
        #expect(!DNSPins.check(C.trust([C.issued, C.authority]), pins: [C.rsaPin], serverName: "dns.example.net").isAccepted)
    }

    @Test("a server's pins: on encrypted servers only, each a SHA-256 in base64, kept and read back")
    func serverPins() throws {
        var server = DNSServer(name: "Home", transport: .tls, host: "dns.example.net", addresses: ["192.0.2.53"], pins: [C.selfSignedPin])
        #expect(server.problem == nil)
        server.pins.append("abc")
        #expect(server.problem == "“abc” isn’t a key pin: a pin is a SHA-256 in base64, 44 characters ending in “=”.")
        let plain = DNSServer(name: "Router", transport: .plain, addresses: ["192.0.2.53"], pins: [C.selfSignedPin])
        #expect(plain.problem == "An unencrypted server has no key to pin.")
        let kept = DNSServer(name: "Home", transport: .quic, host: "dns.example.net", pins: [C.selfSignedPin, C.authorityPin])
        #expect(try JSONDecoder().decode(DNSServer.self, from: JSONEncoder().encode(kept)) == kept)
        let json = try #require(String(data: JSONEncoder().encode(DNSServer(name: "A", transport: .tls, host: "dns.example.net")), encoding: .utf8))
        #expect(!json.contains("pins") && !json.contains("password"), "nothing written for what isn't set")
    }
}

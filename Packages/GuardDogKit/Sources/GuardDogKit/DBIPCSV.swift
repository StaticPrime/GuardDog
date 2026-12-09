import Foundation

/// Reads the CSV files DB-IP publishes: "IP to City Lite" (first address, last address, continent, country, region,
/// city, latitude, longitude) and "IP to Country Lite" (first address, last address, country). A field is quoted when it
/// holds a comma, a space or a quote (a quote inside is written twice); names are UTF-8. The city list is large (about
/// 650 MB and 7.5 million rows), so the bytes are read where they are, and a field becomes text only when asked for.
enum DBIPCSV {
    /// Where one field's bytes are, without its quotes.
    struct Field {
        var start: Int
        var end: Int
        /// Whether it holds a quote written twice, to be made one.
        var escaped: Bool
    }

    /// One row's fields. Valid only inside the call that hands it over: it points into the file's bytes.
    struct Row {
        let bytes: UnsafePointer<UInt8>
        var fields: [Field]

        var count: Int { fields.count }

        /// The field as text, its quotes undone and the spaces around it left out.
        func text(_ index: Int) -> String {
            var field = fields[index]
            func space(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
            while field.start < field.end, space(bytes[field.start]) { field.start += 1 }
            while field.end > field.start, space(bytes[field.end - 1]) { field.end -= 1 }
            let text = String(decoding: UnsafeBufferPointer(start: bytes + field.start, count: field.end - field.start), as: UTF8.self)
            return field.escaped ? text.replacingOccurrences(of: "\"\"", with: "\"") : text
        }

        /// The address in the field as location tables key it, IPv4 by its 32 bits and IPv6 by its first 64; nil if
        /// it isn't one. An IPv4 address carried in IPv6 (`::ffff:192.0.2.1`) counts as IPv4, as `IPAddress` reads it.
        func address(_ index: Int) -> (isIPv4: Bool, key: UInt64)? {
            let field = fields[index]
            let length = field.end - field.start
            guard length > 0, length < 64 else { return nil }
            return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 64) { text -> (Bool, UInt64)? in
                var colon = false
                for offset in 0..<length {
                    let byte = bytes[field.start + offset]
                    if byte == UInt8(ascii: ":") { colon = true }
                    text[offset] = CChar(bitPattern: byte)
                }
                text[length] = 0
                if !colon {
                    var v4 = in_addr()
                    guard inet_pton(AF_INET, text.baseAddress!, &v4) == 1 else { return nil }
                    return (true, UInt64(UInt32(bigEndian: v4.s_addr)))
                }
                var v6 = in6_addr()
                guard inet_pton(AF_INET6, text.baseAddress!, &v6) == 1 else { return nil }
                return withUnsafeBytes(of: &v6) { all -> (Bool, UInt64) in
                    if all[0..<10].allSatisfy({ $0 == 0 }), all[10] == 0xFF, all[11] == 0xFF {
                        return (true, all[12..<16].reduce(0) { $0 << 8 | UInt64($1) })
                    }
                    return (false, all[0..<8].reduce(0) { $0 << 8 | UInt64($1) })
                }
            }
        }

        /// The two-letter country code in the field as its two ASCII bytes ("FR" is 0x4652), uppercased; 0 for "ZZ"
        /// (DB-IP's "not known") and anything that isn't two letters.
        func country(_ index: Int) -> UInt16 {
            let field = fields[index]
            guard field.end - field.start == 2 else { return 0 }
            let first = bytes[field.start] & 0xDF, second = bytes[field.start + 1] & 0xDF
            guard (65...90).contains(first), (65...90).contains(second), !(first == 90 && second == 90) else { return 0 }
            return UInt16(first) << 8 | UInt16(second)
        }

        /// The decimal number in the field in ten-thousandths, rounded: -274767 for "-27.4767", 65400 for "6.53995".
        /// Nil for anything else (an exponent, say), or a number past ±100,000.
        func tenThousandths(_ index: Int) -> Int32? {
            let field = fields[index]
            var offset = field.start
            var negative = false
            if offset < field.end, bytes[offset] == UInt8(ascii: "-") || bytes[offset] == UInt8(ascii: "+") {
                negative = bytes[offset] == UInt8(ascii: "-")
                offset += 1
            }
            var whole: Int64 = 0, fraction: Int64 = 0, fractionDigits = 0, digits = 0
            var point = false, roundUp = false
            while offset < field.end {
                let byte = bytes[offset]
                offset += 1
                if byte == UInt8(ascii: ".") {
                    guard !point else { return nil }
                    point = true
                    continue
                }
                guard (48...57).contains(byte) else { return nil }
                let digit = Int64(byte - 48)
                digits += 1
                if !point {
                    whole = whole * 10 + digit
                    guard whole <= 100_000 else { return nil }
                } else if fractionDigits < 4 {
                    fraction = fraction * 10 + digit
                    fractionDigits += 1
                } else if fractionDigits == 4 {
                    roundUp = digit >= 5
                    fractionDigits += 1
                }
            }
            guard digits > 0 else { return nil }
            while fractionDigits < 4 {
                fraction *= 10
                fractionDigits += 1
            }
            let value = whole * 10_000 + fraction + (roundUp ? 1 : 0)
            return Int32(negative ? -value : value)
        }
    }

    /// Calls `body` with each row of the file, in order. Blank lines are passed over; a row's fields are as many as
    /// it has, so the caller decides what a row it can't use is.
    static func forEachRow(in data: Data, _ body: (Row) -> Void) {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress, buffer.count > 0 else { return }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let end = buffer.count
            let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ","), newline = UInt8(ascii: "\n"), ret = UInt8(ascii: "\r")
            var row = Row(bytes: bytes, fields: [])
            row.fields.reserveCapacity(10)
            // A byte order mark, if the file starts with one.
            var at = end >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF ? 3 : 0
            while at < end {
                if bytes[at] == newline || bytes[at] == ret {
                    at += 1
                    continue
                }
                row.fields.removeAll(keepingCapacity: true)
                while true {
                    if at < end, bytes[at] == quote {
                        at += 1
                        let start = at
                        var escaped = false
                        while at < end {
                            if bytes[at] == quote {
                                guard at + 1 < end, bytes[at + 1] == quote else { break }
                                escaped = true
                                at += 2
                            } else {
                                at += 1
                            }
                        }
                        row.fields.append(Field(start: start, end: at, escaped: escaped))
                        if at < end { at += 1 }
                        // Anything between the closing quote and the next comma is left out.
                        while at < end, bytes[at] != comma, bytes[at] != newline, bytes[at] != ret { at += 1 }
                    } else {
                        let start = at
                        while at < end, bytes[at] != comma, bytes[at] != newline, bytes[at] != ret { at += 1 }
                        row.fields.append(Field(start: start, end: at, escaped: false))
                    }
                    guard at < end, bytes[at] == comma else { break }
                    at += 1
                }
                body(row)
            }
        }
    }
}

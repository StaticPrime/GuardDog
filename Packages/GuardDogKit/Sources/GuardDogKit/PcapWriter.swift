import Foundation

/// Writes captured traffic as a pcap file, the format Wireshark and tcpdump open. The network filter sees the bytes a
/// connection carries each way, not its packets, so the packets here are made up around them: IPv4 or IPv6 headers
/// (each IPv4 header with its checksum), then TCP or UDP headers with their checksums. A TCP connection starts with a
/// handshake and ends with FINs, both made up, and numbers its bytes each way, so Wireshark can follow the stream; a
/// chunk larger than a packet holds is split. A UDP chunk is one datagram.
///
/// The file is the classic pcap format, little-endian, with microsecond times and the raw IP link type (101), so IPv4
/// and IPv6 packets share one file.
public struct PcapWriter: Sendable {
    /// LINKTYPE_RAW: each packet starts with its IPv4 or IPv6 header.
    public static let linkType: UInt32 = 101
    /// The longest packet the file says it holds; every packet here is shorter.
    public static let snapLength: UInt32 = 262_144
    /// The most bytes one TCP packet carries: a larger chunk is split.
    public static let largestSegment = 65_000
    /// The window each end advertises (scaled by 2^14 after the handshake), so Wireshark never sees a full window.
    static let window: UInt16 = 0xFFFF
    static let windowScale: UInt8 = 14
    static let hopLimit: UInt8 = 64

    enum TCPFlag {
        static let fin: UInt8 = 0x01
        static let syn: UInt8 = 0x02
        static let psh: UInt8 = 0x08
        static let ack: UInt8 = 0x10
    }

    private struct Flow: Sendable {
        var transport: TransportProtocol
        /// The Mac opened it (outgoing), so the Mac sends the first SYN and the first FIN.
        var macOpened: Bool
        var local: [UInt8]
        var remote: [UInt8]
        var localPort: UInt16
        var remotePort: UInt16
        /// The sequence number of the next byte each end sends.
        var localNext: UInt32
        var remoteNext: UInt32
        /// The next IPv4 identification each end uses.
        var localID: UInt16
        var remoteID: UInt16
        var ended = false
    }

    private var flows: [UUID: Flow] = [:]
    /// Connections written.
    public private(set) var connectionCount = 0
    /// Bytes the connections carried, both ways (not counting the made-up headers).
    public private(set) var byteCount: UInt64 = 0
    /// Packets written.
    public private(set) var packetCount = 0
    /// Bytes the connections carried that the capture didn't keep (`CaptureChunk.skipped`).
    public private(set) var skippedCount: UInt64 = 0

    public init() {}

    /// What the file starts with.
    public static func header() -> Data {
        var data = Data()
        data.append(le32: 0xA1B2_C3D4)
        data.append(le16: 2)
        data.append(le16: 4)
        data.append(le32: 0) // the time zone: UTC
        data.append(le32: 0) // the times' accuracy
        data.append(le32: snapLength)
        data.append(le32: linkType)
        return data
    }

    /// The packets a chunk makes, to add to the file: a new connection's handshake first, then the bytes, then, when
    /// it closed, its FINs. A chunk for a connection whose first chunk never came is left out: there's no telling
    /// where it went.
    public mutating func write(_ chunk: CaptureChunk) -> Data {
        var out = Data()
        if flows[chunk.flowID] == nil {
            guard let info = chunk.flow, info.transport == .tcp || info.transport == .udp else { return out }
            var flow = Self.makeFlow(chunk.flowID, info)
            connectionCount += 1
            if flow.transport == .tcp { handshake(&flow, at: min(info.opened, chunk.time), into: &out) }
            flows[chunk.flowID] = flow
        }
        guard var flow = flows[chunk.flowID], !flow.ended else { return out }
        let fromMac = chunk.direction == .sent
        if chunk.skipped > 0 {
            // Numbered past, so Wireshark marks the gap.
            skippedCount += chunk.skipped
            if flow.transport == .tcp {
                let gap = UInt32(truncatingIfNeeded: chunk.skipped)
                if fromMac { flow.localNext &+= gap } else { flow.remoteNext &+= gap }
            }
        }
        if !chunk.bytes.isEmpty {
            byteCount += UInt64(chunk.bytes.count)
            let bytes = [UInt8](chunk.bytes)
            if flow.transport == .udp {
                packet(&flow, fromMac: fromMac, payload: bytes[...], at: chunk.time, into: &out)
            } else {
                var start = 0
                while start < bytes.count {
                    let end = min(start + Self.largestSegment, bytes.count)
                    packet(&flow, fromMac: fromMac, flags: TCPFlag.psh | TCPFlag.ack, payload: bytes[start..<end], at: chunk.time, into: &out)
                    start = end
                }
            }
        }
        if chunk.isEnd { end(&flow, at: chunk.time, into: &out) }
        flows[chunk.flowID] = flow
        return out
    }

    /// Ends every TCP connection still open, as the capture stops: the file then reads as complete conversations.
    public mutating func finish(at date: Date) -> Data {
        var out = Data()
        for id in flows.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard var flow = flows[id], !flow.ended else { continue }
            end(&flow, at: date, into: &out)
            flows[id] = flow
        }
        return out
    }

    // MARK: Connections

    private static func makeFlow(_ id: UUID, _ info: CapturedFlow) -> Flow {
        let remote = info.remote.flatMap { IPAddress($0.address) }
        let local = info.local.flatMap { IPAddress($0.address) }
        // Both ends in one family: the remote's, else the local's, else IPv4; an end that isn't known is all zeros.
        let width = remote?.bytes.count ?? local?.bytes.count ?? 4
        let localBytes = local?.bytes.count == width ? local!.bytes : [UInt8](repeating: 0, count: width)
        let remoteBytes = remote?.bytes.count == width ? remote!.bytes : [UInt8](repeating: 0, count: width)
        // Starting numbers taken from the connection's identifier, so the same capture always writes the same file.
        let seed = withUnsafeBytes(of: id.uuid) { [UInt8]($0) }
        func word(_ at: Int) -> UInt32 { UInt32(seed[at]) << 24 | UInt32(seed[at + 1]) << 16 | UInt32(seed[at + 2]) << 8 | UInt32(seed[at + 3]) }
        // A local port not known yet (macOS often hands a connection over before it has one) is made up from the
        // same place, in the range macOS picks from, so two such connections to one server aren't taken for one.
        let localPort = info.local?.port ?? 0
        let madeUpPort = 49_152 + (UInt16(seed[12]) << 8 | UInt16(seed[13])) % 16_384
        return Flow(transport: info.transport, macOpened: info.direction == .outgoing, local: localBytes, remote: remoteBytes,
                    localPort: localPort == 0 ? madeUpPort : localPort, remotePort: info.remote?.port ?? 0, localNext: word(0),
                    remoteNext: word(4), localID: UInt16(seed[8]) << 8 | UInt16(seed[9]), remoteID: UInt16(seed[10]) << 8 | UInt16(seed[11]))
    }

    /// SYN, SYN-ACK, ACK, from whoever opened the connection.
    private mutating func handshake(_ flow: inout Flow, at date: Date, into out: inout Data) {
        let opener = flow.macOpened
        // Window scaling, so the advertised window is never what limits the made-up conversation.
        let options: [UInt8] = [1, 3, 3, Self.windowScale]
        packet(&flow, fromMac: opener, flags: TCPFlag.syn, options: options, at: date, into: &out)
        packet(&flow, fromMac: !opener, flags: TCPFlag.syn | TCPFlag.ack, options: options, at: date, into: &out)
        packet(&flow, fromMac: opener, flags: TCPFlag.ack, at: date, into: &out)
    }

    /// The connection closed: for TCP, a FIN each way (the opener's first) and the last ACK.
    private mutating func end(_ flow: inout Flow, at date: Date, into out: inout Data) {
        guard !flow.ended else { return }
        flow.ended = true
        guard flow.transport == .tcp else { return }
        let opener = flow.macOpened
        packet(&flow, fromMac: opener, flags: TCPFlag.fin | TCPFlag.ack, at: date, into: &out)
        packet(&flow, fromMac: !opener, flags: TCPFlag.fin | TCPFlag.ack, at: date, into: &out)
        packet(&flow, fromMac: opener, flags: TCPFlag.ack, at: date, into: &out)
    }

    // MARK: Packets

    /// One packet, with its record header, from the Mac or to it. TCP's sequence numbers move on by the bytes sent, and
    /// by one for a SYN or a FIN.
    private mutating func packet(_ flow: inout Flow, fromMac: Bool, flags: UInt8 = 0, options: [UInt8] = [], payload: ArraySlice<UInt8> = [],
                                 at date: Date, into out: inout Data) {
        let source = fromMac ? flow.local : flow.remote
        let destination = fromMac ? flow.remote : flow.local
        let sourcePort = fromMac ? flow.localPort : flow.remotePort
        let destinationPort = fromMac ? flow.remotePort : flow.localPort
        let pseudo = Self.pseudoHeader(source: source, destination: destination, protocolNumber: flow.transport == .tcp ? 6 : 17,
                                       length: (flow.transport == .tcp ? 20 + options.count : 8) + payload.count)
        let segment: [UInt8]
        if flow.transport == .tcp {
            let sequence = fromMac ? flow.localNext : flow.remoteNext
            let acknowledgment = flags & TCPFlag.ack != 0 ? (fromMac ? flow.remoteNext : flow.localNext) : 0
            segment = Self.tcp(sourcePort: sourcePort, destinationPort: destinationPort, sequence: sequence, acknowledgment: acknowledgment,
                               flags: flags, options: options, payload: payload, pseudo: pseudo)
            let advance = UInt32(truncatingIfNeeded: payload.count) &+ (flags & (TCPFlag.syn | TCPFlag.fin) != 0 ? 1 : 0)
            if fromMac { flow.localNext &+= advance } else { flow.remoteNext &+= advance }
        } else {
            segment = Self.udp(sourcePort: sourcePort, destinationPort: destinationPort, payload: payload, pseudo: pseudo)
        }
        let packet: [UInt8]
        if source.count == 4 {
            let id = fromMac ? flow.localID : flow.remoteID
            if fromMac { flow.localID &+= 1 } else { flow.remoteID &+= 1 }
            packet = Self.ipv4(source: source, destination: destination, protocolNumber: flow.transport == .tcp ? 6 : 17, id: id,
                               payloadLength: segment.count) + segment
        } else {
            packet = Self.ipv6(source: source, destination: destination, nextHeader: flow.transport == .tcp ? 6 : 17,
                               payloadLength: segment.count) + segment
        }
        Self.record(packet, at: date, into: &out)
        packetCount += 1
    }

    static func record(_ packet: [UInt8], at date: Date, into out: inout Data) {
        let time = max(0, date.timeIntervalSince1970)
        var seconds = UInt32(clamping: Int64(time.rounded(.down)))
        var micros = UInt32((time - time.rounded(.down)) * 1_000_000 + 0.5)
        if micros >= 1_000_000 {
            seconds &+= 1
            micros -= 1_000_000
        }
        out.append(le32: seconds)
        out.append(le32: micros)
        out.append(le32: UInt32(packet.count))
        out.append(le32: UInt32(packet.count))
        out.append(contentsOf: packet)
    }

    static func ipv4(source: [UInt8], destination: [UInt8], protocolNumber: UInt8, id: UInt16, payloadLength: Int) -> [UInt8] {
        let total = 20 + payloadLength
        var header: [UInt8] = [0x45, 0, UInt8(total >> 8), UInt8(total & 0xFF), UInt8(id >> 8), UInt8(id & 0xFF), 0x40, 0, hopLimit,
                               protocolNumber, 0, 0]
        header += source
        header += destination
        let sum = checksum(header[...])
        header[10] = UInt8(sum >> 8)
        header[11] = UInt8(sum & 0xFF)
        return header
    }

    static func ipv6(source: [UInt8], destination: [UInt8], nextHeader: UInt8, payloadLength: Int) -> [UInt8] {
        [0x60, 0, 0, 0, UInt8(payloadLength >> 8), UInt8(payloadLength & 0xFF), nextHeader, hopLimit] + source + destination
    }

    /// What TCP's and UDP's checksums cover besides themselves.
    static func pseudoHeader(source: [UInt8], destination: [UInt8], protocolNumber: UInt8, length: Int) -> [UInt8] {
        if source.count == 4 { return source + destination + [0, protocolNumber, UInt8(length >> 8), UInt8(length & 0xFF)] }
        return source + destination + [UInt8(length >> 24 & 0xFF), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF),
                                       0, 0, 0, protocolNumber]
    }

    static func tcp(sourcePort: UInt16, destinationPort: UInt16, sequence: UInt32, acknowledgment: UInt32, flags: UInt8, options: [UInt8],
                    payload: ArraySlice<UInt8>, pseudo: [UInt8]) -> [UInt8] {
        let headerLength = 20 + options.count
        var segment: [UInt8] = [UInt8(sourcePort >> 8), UInt8(sourcePort & 0xFF), UInt8(destinationPort >> 8), UInt8(destinationPort & 0xFF)]
        segment += bigEndian(sequence) + bigEndian(acknowledgment)
        segment += [UInt8(headerLength / 4) << 4, flags, UInt8(window >> 8), UInt8(window & 0xFF), 0, 0, 0, 0]
        segment += options
        segment += payload
        let sum = checksum((pseudo + segment)[...])
        segment[16] = UInt8(sum >> 8)
        segment[17] = UInt8(sum & 0xFF)
        return segment
    }

    static func udp(sourcePort: UInt16, destinationPort: UInt16, payload: ArraySlice<UInt8>, pseudo: [UInt8]) -> [UInt8] {
        let length = 8 + payload.count
        var datagram: [UInt8] = [UInt8(sourcePort >> 8), UInt8(sourcePort & 0xFF), UInt8(destinationPort >> 8), UInt8(destinationPort & 0xFF),
                                 UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF), 0, 0]
        datagram += payload
        var sum = checksum((pseudo + datagram)[...])
        // A UDP checksum that comes to zero is sent as all ones: zero means none.
        if sum == 0 { sum = 0xFFFF }
        datagram[6] = UInt8(sum >> 8)
        datagram[7] = UInt8(sum & 0xFF)
        return datagram
    }

    /// The Internet checksum: the ones' complement of the ones' complement sum of 16-bit words.
    static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var sum: UInt32 = 0
        var index = bytes.startIndex
        while index + 1 < bytes.endIndex {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.endIndex { sum += UInt32(bytes[index]) << 8 }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }
}

// MARK: Reading a pcap file back

/// A packet read back from a pcap file: for checking what `PcapWriter` wrote.
public struct PcapPacket: Sendable, Equatable {
    public var time: Date
    public var isIPv6: Bool
    public var source: String
    public var destination: String
    public var transport: TransportProtocol
    public var sourcePort: UInt16
    public var destinationPort: UInt16
    /// TCP's sequence and acknowledgment numbers and flags; zero for UDP.
    public var sequence: UInt32
    public var acknowledgment: UInt32
    public var flags: UInt8
    public var payload: Data
    /// Whether the IPv4 header's checksum is right (IPv6 has none).
    public var hasValidIPChecksum: Bool
    /// Whether the TCP or UDP checksum is right.
    public var hasValidChecksum: Bool

    public var isSYN: Bool { flags & PcapWriter.TCPFlag.syn != 0 }
    public var isFIN: Bool { flags & PcapWriter.TCPFlag.fin != 0 }
    public var isACK: Bool { flags & PcapWriter.TCPFlag.ack != 0 }
}

public enum PcapFile {
    public enum ReadError: Error, Equatable {
        case notPcap
        case truncated
        case unreadablePacket(Int)
    }

    /// The link type and the packets of a pcap file as `PcapWriter` writes them (little-endian, microseconds, raw IP).
    public static func read(_ data: Data) throws -> (linkType: UInt32, packets: [PcapPacket]) {
        let bytes = [UInt8](data)
        guard bytes.count >= 24, le32(bytes, 0) == 0xA1B2_C3D4, le16(bytes, 4) == 2, le16(bytes, 6) == 4 else { throw ReadError.notPcap }
        let linkType = le32(bytes, 20)
        var packets: [PcapPacket] = []
        var offset = 24
        while offset < bytes.count {
            guard offset + 16 <= bytes.count else { throw ReadError.truncated }
            let seconds = le32(bytes, offset), micros = le32(bytes, offset + 4), length = Int(le32(bytes, offset + 8))
            offset += 16
            guard offset + length <= bytes.count else { throw ReadError.truncated }
            let time = Date(timeIntervalSince1970: Double(seconds) + Double(micros) / 1_000_000)
            guard let packet = packet(Array(bytes[offset..<offset + length]), time: time) else { throw ReadError.unreadablePacket(packets.count) }
            packets.append(packet)
            offset += length
        }
        return (linkType, packets)
    }

    private static func packet(_ bytes: [UInt8], time: Date) -> PcapPacket? {
        guard let first = bytes.first else { return nil }
        let isIPv6 = first >> 4 == 6
        let headerLength = isIPv6 ? 40 : Int(first & 0x0F) * 4
        guard bytes.count >= headerLength else { return nil }
        let protocolNumber = isIPv6 ? bytes[6] : bytes[9]
        let width = isIPv6 ? 16 : 4
        let source = Array(bytes[(isIPv6 ? 8 : 12)..<(isIPv6 ? 8 : 12) + width])
        let destination = Array(bytes[(isIPv6 ? 24 : 16)..<(isIPv6 ? 24 : 16) + width])
        let validIP = isIPv6 || PcapWriter.checksum(bytes[0..<headerLength]) == 0
        let segment = Array(bytes[headerLength...])
        let pseudo = PcapWriter.pseudoHeader(source: source, destination: destination, protocolNumber: protocolNumber, length: segment.count)
        let validTransport = PcapWriter.checksum((pseudo + segment)[...]) == 0
        func text(_ address: [UInt8]) -> String {
            (address.count == 4 ? IPAddress(address.map(String.init).joined(separator: ".")) : nil)?.description
                ?? ipv6Text(address)
        }
        switch protocolNumber {
        case 6:
            guard segment.count >= 20 else { return nil }
            let offset = Int(segment[12] >> 4) * 4
            guard segment.count >= offset else { return nil }
            return PcapPacket(time: time, isIPv6: isIPv6, source: text(source), destination: text(destination), transport: .tcp,
                              sourcePort: be16(segment, 0), destinationPort: be16(segment, 2), sequence: be32(segment, 4),
                              acknowledgment: be32(segment, 8), flags: segment[13], payload: Data(segment[offset...]),
                              hasValidIPChecksum: validIP, hasValidChecksum: validTransport)
        case 17:
            guard segment.count >= 8 else { return nil }
            return PcapPacket(time: time, isIPv6: isIPv6, source: text(source), destination: text(destination), transport: .udp,
                              sourcePort: be16(segment, 0), destinationPort: be16(segment, 2), sequence: 0, acknowledgment: 0, flags: 0,
                              payload: Data(segment[8...]), hasValidIPChecksum: validIP, hasValidChecksum: validTransport)
        default:
            return nil
        }
    }

    private static func ipv6Text(_ bytes: [UInt8]) -> String {
        var address = in6_addr()
        withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count))
        let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
        return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func le16(_ bytes: [UInt8], _ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
    private static func le32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }
    private static func be16(_ bytes: [UInt8], _ at: Int) -> UInt16 { UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1]) }
    private static func be32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
    }
}

extension Data {
    mutating func append(le16 value: UInt16) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    mutating func append(le32 value: UInt32) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24)])
    }
}

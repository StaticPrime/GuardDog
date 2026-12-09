import Foundation
import Testing
@testable import GuardDogKit

/// The pcap files captures are written as: made-up packets around the bytes a connection carried.
struct PcapWriterTests {
    static let t0 = Date(timeIntervalSince1970: 1_765_000_000)
    /// Its bytes give the starting numbers: 0x01020304 from the Mac, 0x05060708 to it, IPv4 identifications 0x090A and
    /// 0x0B0C, and a made-up local port of 49152 + 0x0D0E.
    static let flowID = UUID(uuidString: "01020304-0506-0708-090A-0B0C0D0E0F10")!

    static func flow(_ transport: TransportProtocol = .tcp, direction: FlowDirection = .outgoing, local: NetworkEndpoint? = NetworkEndpoint(address: "192.168.1.5", port: 50_000),
                     remote: NetworkEndpoint? = NetworkEndpoint(address: "192.0.2.10", port: 443)) -> CapturedFlow {
        CapturedFlow(transport: transport, direction: direction, local: local, remote: remote, opened: t0)
    }

    static func chunk(_ direction: CaptureDirection, _ text: String = "", at seconds: TimeInterval, flow: CapturedFlow? = nil, isEnd: Bool = false,
                      skipped: UInt64 = 0, id: UUID = flowID) -> CaptureChunk {
        CaptureChunk(flowID: id, direction: direction, bytes: Data(text.utf8), time: t0.addingTimeInterval(seconds), flow: flow, isEnd: isEnd,
                     skipped: skipped)
    }

    /// Writes the chunks, then reads the file back.
    static func roundTrip(_ chunks: [CaptureChunk], finishing: Bool = false) throws -> (writer: PcapWriter, packets: [PcapPacket], data: Data) {
        var writer = PcapWriter()
        var data = PcapWriter.header()
        for chunk in chunks { data += writer.write(chunk) }
        if finishing { data += writer.finish(at: t0.addingTimeInterval(10)) }
        let read = try PcapFile.read(data)
        #expect(read.linkType == 101)
        return (writer, read.packets, data)
    }

    @Test("the file header: classic pcap, little-endian, microsecond times, raw IP packets: catches a header Wireshark won't open")
    func header() {
        #expect([UInt8](PcapWriter.header()) == [0xD4, 0xC3, 0xB2, 0xA1, 2, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x00, 0x04, 0x00, 101, 0, 0, 0])
    }

    @Test("the Internet checksum, as RFC 1071 adds it: catches a wrong sum")
    func checksum() {
        // A well-known IPv4 header, whose checksum is B861.
        let header: [UInt8] = [0x45, 0x00, 0x00, 0x73, 0x00, 0x00, 0x40, 0x00, 0x40, 0x11, 0x00, 0x00, 0xC0, 0xA8, 0x00, 0x01, 0xC0, 0xA8, 0x00, 0xC7]
        #expect(PcapWriter.checksum(header[...]) == 0xB861)
        // An odd count pads with a zero byte.
        #expect(PcapWriter.checksum([0x01][...]) == ~UInt16(0x0100))
    }

    @Test("a small TCP exchange: handshake, the bytes each way numbered, FINs: catches sequence numbers Wireshark can't follow")
    func tcpExchange() throws {
        let request = "GET / HTTP/1.1\r\n\r\n"
        let answer = "HTTP/1.1 200 OK\r\n\r\n"
        let (writer, packets, data) = try Self.roundTrip([
            Self.chunk(.sent, request, at: 0.1, flow: Self.flow()),
            Self.chunk(.received, answer, at: 0.2),
            Self.chunk(.sent, at: 0.3, isEnd: true),
        ])
        #expect(writer.connectionCount == 1 && writer.byteCount == 37 && writer.packetCount == 8)
        #expect(packets.count == 8)
        let local: UInt32 = 0x0102_0304, remote: UInt32 = 0x0506_0708
        let sent = UInt32(request.utf8.count), received = UInt32(answer.utf8.count)
        let expected: [(fromMac: Bool, flags: UInt8, sequence: UInt32, acknowledgment: UInt32, payload: String)] = [
            (true, 0x02, local, 0, ""),
            (false, 0x12, remote, local + 1, ""),
            (true, 0x10, local + 1, remote + 1, ""),
            (true, 0x18, local + 1, remote + 1, request),
            (false, 0x18, remote + 1, local + 1 + sent, answer),
            (true, 0x11, local + 1 + sent, remote + 1 + received, ""),
            (false, 0x11, remote + 1 + received, local + 2 + sent, ""),
            (true, 0x10, local + 2 + sent, remote + 2 + received, ""),
        ]
        for (packet, wanted) in zip(packets, expected) {
            #expect(packet.transport == .tcp && !packet.isIPv6)
            #expect(packet.source == (wanted.fromMac ? "192.168.1.5" : "192.0.2.10"))
            #expect(packet.destination == (wanted.fromMac ? "192.0.2.10" : "192.168.1.5"))
            #expect(packet.sourcePort == (wanted.fromMac ? 50_000 : 443) && packet.destinationPort == (wanted.fromMac ? 443 : 50_000))
            #expect(packet.flags == wanted.flags)
            #expect(packet.sequence == wanted.sequence)
            #expect(packet.acknowledgment == wanted.acknowledgment)
            #expect(String(decoding: packet.payload, as: UTF8.self) == wanted.payload)
            #expect(packet.hasValidIPChecksum && packet.hasValidChecksum)
        }
        // The handshake when the connection opened, the rest when its bytes came.
        #expect(packets[0].time == Self.t0)
        #expect(abs(packets[3].time.timeIntervalSince(Self.t0) - 0.1) < 0.000_002)
        #expect(abs(packets[7].time.timeIntervalSince(Self.t0) - 0.3) < 0.000_002)

        // The first packet as it is in the file: its record, the IPv4 header (DF, a TTL of 64, TCP, the identification
        // from the flow) and the window scale option.
        let bytes = [UInt8](data)
        let record = Array(bytes[24..<40])
        #expect(record[8..<12] == [44, 0, 0, 0] && record[12..<16] == [44, 0, 0, 0])
        let ip = Array(bytes[40..<60])
        #expect(ip[0] == 0x45 && ip[2] == 0 && ip[3] == 44 && ip[4] == 0x09 && ip[5] == 0x0A && ip[6] == 0x40 && ip[8] == 64 && ip[9] == 6)
        let tcp = Array(bytes[60..<84])
        #expect(tcp[12] == 0x60 && tcp[14] == 0xFF && tcp[15] == 0xFF)
        #expect(Array(tcp[20..<24]) == [1, 3, 3, 14])
    }

    @Test("the same capture always writes the same file: catches starting numbers that change between runs")
    func deterministic() throws {
        let chunks = [Self.chunk(.sent, "hello", at: 0, flow: Self.flow()), Self.chunk(.received, "world", at: 1, isEnd: true)]
        #expect(try Self.roundTrip(chunks).data == Self.roundTrip(chunks).data)
    }

    @Test("a connection that came in: the other end sends the SYN and the first FIN: catches a handshake the wrong way round")
    func incoming() throws {
        let flow = Self.flow(direction: .incoming, local: NetworkEndpoint(address: "192.168.1.5", port: 22),
                             remote: NetworkEndpoint(address: "192.0.2.77", port: 51_000))
        let (_, packets, _) = try Self.roundTrip([Self.chunk(.received, "SSH-2.0-client\r\n", at: 0, flow: flow), Self.chunk(.sent, at: 1, isEnd: true)])
        #expect(packets.count == 7)
        #expect(packets[0].isSYN && !packets[0].isACK && packets[0].source == "192.0.2.77" && packets[0].destinationPort == 22)
        #expect(packets[1].isSYN && packets[1].isACK && packets[1].source == "192.168.1.5")
        #expect(packets[4].isFIN && packets[4].source == "192.0.2.77")
    }

    @Test("UDP: each chunk one datagram, IPv4 and IPv6, with checksums and no handshake: catches made-up TCP for UDP")
    func udp() throws {
        let v4 = Self.flow(.udp, local: NetworkEndpoint(address: "192.168.1.5", port: 53_000), remote: NetworkEndpoint(address: "192.0.2.53", port: 53))
        let (writer, packets, data) = try Self.roundTrip([Self.chunk(.sent, "query", at: 0, flow: v4), Self.chunk(.received, "answer!", at: 0.01),
                                                         Self.chunk(.sent, at: 1, isEnd: true)])
        #expect(packets.count == 2 && writer.connectionCount == 1)
        #expect(packets.allSatisfy { $0.transport == .udp && $0.hasValidIPChecksum && $0.hasValidChecksum && !$0.isIPv6 })
        #expect(packets[0].source == "192.168.1.5" && packets[0].sourcePort == 53_000 && packets[0].destinationPort == 53)
        #expect(String(decoding: packets[1].payload, as: UTF8.self) == "answer!" && packets[1].source == "192.0.2.53")
        // The UDP length: its header and the payload.
        let bytes = [UInt8](data)
        #expect(bytes[40 + 20 + 4] == 0 && bytes[40 + 20 + 5] == 8 + 5)

        // IPv6, the Mac's end not known: all zeros, and a port made up from the connection.
        let v6 = Self.flow(.udp, local: nil, remote: NetworkEndpoint(address: "2001:db8::20", port: 443))
        let six = try Self.roundTrip([Self.chunk(.sent, "hello", at: 0, flow: v6), Self.chunk(.received, "world", at: 0.5)]).packets
        #expect(six.count == 2 && six.allSatisfy { $0.isIPv6 && $0.hasValidChecksum })
        #expect(six[0].source == "::" && six[0].destination == "2001:db8::20" && six[0].destinationPort == 443)
        #expect(six[0].sourcePort == 49_152 + 0x0D0E % 16_384 && six[1].destinationPort == six[0].sourcePort)
    }

    @Test("a chunk larger than a packet is split, and bytes the capture missed leave a numbered gap: catches packets too large")
    func splittingAndGaps() throws {
        let big = String(repeating: "x", count: 150_000)
        let (writer, packets, _) = try Self.roundTrip([
            Self.chunk(.received, big, at: 0, flow: Self.flow()),
            Self.chunk(.received, "after", at: 1, skipped: 1_000),
        ])
        let data = packets.filter { !$0.payload.isEmpty }
        #expect(data.map(\.payload.count) == [65_000, 65_000, 20_000, 5])
        #expect(data[1].sequence == data[0].sequence + 65_000 && data[2].sequence == data[1].sequence + 65_000)
        // 1,000 bytes missed between the big chunk and the next.
        #expect(data[3].sequence == data[2].sequence + 20_000 + 1_000)
        #expect(writer.skippedCount == 1_000 && writer.byteCount == 150_005)
    }

    @Test("stopping closes the TCP connections still open, once; a connection's first chunk is needed: catches half conversations")
    func finishing() throws {
        let other = UUID()
        var writer = PcapWriter()
        // Bytes for a connection whose first chunk never came: no telling where they went.
        #expect(writer.write(Self.chunk(.sent, "lost", at: 0, id: other)).isEmpty)
        _ = writer.write(Self.chunk(.sent, "open", at: 0, flow: Self.flow()))
        _ = writer.write(Self.chunk(.sent, "datagram", at: 0, flow: Self.flow(.udp), id: other))
        let end = try PcapFile.read(PcapWriter.header() + writer.finish(at: Self.t0.addingTimeInterval(5))).packets
        #expect(end.count == 3 && end[0].isFIN && end[1].isFIN && end[2].isACK && !end[2].isFIN)
        #expect(writer.finish(at: Self.t0.addingTimeInterval(6)).isEmpty)
        #expect(writer.write(Self.chunk(.sent, "late", at: 7)).isEmpty)
        // ICMP isn't written.
        #expect(writer.write(Self.chunk(.sent, "ping", at: 0, flow: Self.flow(.icmp), id: UUID())).isEmpty)
    }

    @Test("reading back refuses what isn't a pcap file, or is cut short: catches a reader that trusts any bytes")
    func readErrors() {
        #expect(throws: PcapFile.ReadError.notPcap) { try PcapFile.read(Data([1, 2, 3])) }
        var data = PcapWriter.header()
        #expect(throws: PcapFile.ReadError.notPcap) { try PcapFile.read(Data(data.reversed())) }
        var writer = PcapWriter()
        data += writer.write(Self.chunk(.sent, "hello", at: 0, flow: Self.flow()))
        #expect(throws: PcapFile.ReadError.truncated) { try PcapFile.read(data.dropLast(3)) }
        #expect((try? PcapFile.read(PcapWriter.header()))?.packets.isEmpty == true)
    }
}

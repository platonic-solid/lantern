import Foundation

/// Parsing and validation of IPv4 ICMP echo replies, kept free of sockets so
/// the matching rules can be exercised without a network.
///
/// `Scanner.pingSync` uses an unprivileged `SOCK_DGRAM` / `IPPROTO_ICMP`
/// socket. On Darwin that is a "ping socket" served by the raw-IP receive path
/// (`rip_input`), so `recvfrom` hands back the whole IPv4 packet — IP header
/// plus ICMP message — just like `SOCK_RAW`. (Linux ping sockets return the
/// ICMP message only.) `SimplePing`'s `icmpHeaderOffsetInIPv4Packet:` does the
/// same skip. To stay correct either way, a leading IPv4 header is detected
/// and skipped when its fields agree, and an ICMP-only buffer is accepted too.
enum ICMPEchoReply {
    /// Byte range of the ICMP message inside a received datagram, or `nil`
    /// when the buffer is too short or its headers are inconsistent.
    static func messageRange(in packet: [UInt8]) -> Range<Int>? {
        guard packet.count >= 8 else { return nil }
        var start = packet.startIndex
        var end = packet.endIndex

        if packet[0] >> 4 == 4, packet.count >= 28 {
            // IPv4 header: version/IHL, total length, protocol. Only skip it
            // when it looks like a sane IPv4/ICMP header; an ICMP-only packet
            // starts with an ICMP type byte (0 for an echo reply).
            let headerLength = Int(packet[0] & 0x0F) * 4
            let totalLength = Int(packet[2]) << 8 | Int(packet[3])
            guard headerLength >= 20,
                  headerLength + 8 <= packet.count,
                  packet[9] == UInt8(IPPROTO_ICMP) else { return nil }
            start = headerLength
            // Darwin's ping socket fills in an IPv4 header, but its total-length
            // field is not the received length: a 36-byte datagram came back
            // with 0x1000 (4096) and a 43-byte one with 0x1700 (5888). Only
            // honour the field when it is plausible and fits the buffer;
            // otherwise the received size is the reliable bound.
            if totalLength >= headerLength + 8, totalLength <= packet.count {
                end = totalLength
            }
        }

        guard end - start >= 8 else { return nil }
        return start..<end
    }

    /// True only for an ICMPv4 echo reply (type 0, code 0) whose checksum is
    /// valid and whose sequence number and payload match the request.
    ///
    /// The identifier is not compared; each request carries a random sequence
    /// and an 8-byte random payload, and those identify our reply on their own.
    static func matches(_ packet: [UInt8], sequence: UInt16, payload: [UInt8]) -> Bool {
        guard let range = messageRange(in: packet) else { return false }
        let message = Array(packet[range])
        guard message[0] == 0, message[1] == 0 else { return false }
        let replySequence = UInt16(message[6]) << 8 | UInt16(message[7])
        guard replySequence == sequence, message.count >= 8 + payload.count else { return false }
        guard Array(message[8..<(8 + payload.count)]) == payload else { return false }
        // Summing the message including its checksum field yields 0 when valid.
        return checksum(message[...]) == 0
    }

    /// Standard Internet checksum (ones' complement of the ones' complement sum).
    static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var sum: UInt32 = 0
        var index = bytes.startIndex
        while index + 1 < bytes.endIndex {
            sum += (UInt32(bytes[index]) << 8) | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.endIndex {
            sum += UInt32(bytes[index]) << 8
        }
        while sum >> 16 != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return UInt16(~sum & 0xFFFF)
    }
}

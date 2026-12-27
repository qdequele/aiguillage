/// The first exchange of a TLS handshake, just enough to tell a real HTTPS server from a network
/// that accepts connections on its behalf.
public enum TLSProbe {
    /// A minimal TLS 1.2 ClientHello. `random` must be 32 bytes.
    public static func clientHello(random: [UInt8]) -> [UInt8] {
        precondition(random.count == 32)
        func sized(_ b: [UInt8]) -> [UInt8] { [UInt8(b.count >> 8), UInt8(b.count & 0xff)] + b }
        let ciphers: [UInt8] = [0xc0, 0x2b, 0xc0, 0x2f, 0xc0, 0x2c, 0xc0, 0x30] // ECDHE + AES-GCM
        let groups: [UInt8] = [0x00, 0x0a] + sized(sized([0x00, 0x1d, 0x00, 0x17])) // x25519, P-256
        let formats: [UInt8] = [0x00, 0x0b] + sized([0x01, 0x00])
        let signatures: [UInt8] = [0x00, 0x0d] + sized(sized([0x04, 0x03, 0x08, 0x04, 0x04, 0x01]))
        let body: [UInt8] = [0x03, 0x03] + random + [0x00] + sized(ciphers) + [0x01, 0x00]
            + sized(groups + formats + signatures)
        let handshake: [UInt8] = [0x01, 0x00] + sized(body)
        return [0x16, 0x03, 0x01] + sized(handshake)
    }

    /// A handshake or alert record: either way a TLS server is at the other end.
    public static func isAnswer(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 2 && (bytes[0] == 0x16 || bytes[0] == 0x15) && bytes[1] == 0x03
    }
}

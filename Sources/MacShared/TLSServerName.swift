import Foundation

// Server name (SNI) from the first bytes a client sends on a TLS connection.
// Browsers that resolve names themselves connect to bare IP addresses, so the
// filter sees no hostname; the ClientHello still names the site.
enum TLSServerName {
    static func parse(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        var i = 0
        func byte() -> Int? { guard i < bytes.count else { return nil }; defer { i += 1 }; return Int(bytes[i]) }
        func u16() -> Int? { guard let a = byte(), let b = byte() else { return nil }; return a << 8 | b }
        func u24() -> Int? { guard let a = byte(), let b = u16() else { return nil }; return a << 16 | b }
        func skip(_ n: Int) -> Bool { i += n; return i <= bytes.count }

        // TLS record: handshake (22), version, length.
        guard byte() == 22, skip(2), u16() != nil else { return nil }
        // Handshake: ClientHello (1), length, version, random.
        guard byte() == 1, u24() != nil, skip(2 + 32) else { return nil }
        guard let session = byte(), skip(session) else { return nil }
        guard let suites = u16(), skip(suites) else { return nil }
        guard let compression = byte(), skip(compression) else { return nil }
        guard let extensionsLength = u16() else { return nil }
        let end = min(bytes.count, i + extensionsLength)
        while i + 4 <= end {
            guard let type = u16(), let length = u16() else { return nil }
            if type == 0 {
                // server_name: list length, then (type 0, length, name).
                guard u16() != nil, byte() == 0, let nameLength = u16(), i + nameLength <= bytes.count else { return nil }
                return String(bytes: bytes[i..<i + nameLength], encoding: .ascii)?.lowercased()
            }
            guard skip(length) else { return nil }
        }
        return nil
    }
}

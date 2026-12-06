import Foundation

/// RFC 4506 External Data Representation: big-endian, every item padded to 4 bytes.
enum XDRError: Error { case underflow, tooLong }

struct XDRWriter {
    private(set) var data = Data()

    mutating func u32(_ value: UInt32) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }
    mutating func u64(_ value: UInt64) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }
    mutating func bool(_ value: Bool) { u32(value ? 1 : 0) }
    /// Fixed-length opaque: the length is implied by the protocol, only padding is written.
    mutating func fixed(_ bytes: Data) {
        data.append(bytes)
        pad(bytes.count)
    }
    mutating func opaque(_ bytes: Data) {
        u32(UInt32(bytes.count))
        fixed(bytes)
    }
    mutating func string(_ value: String) { opaque(Data(value.utf8)) }
    mutating func append(_ other: XDRWriter) { data.append(other.data) }
    private mutating func pad(_ count: Int) {
        let padding = (4 - count % 4) % 4
        if padding > 0 { data.append(contentsOf: [UInt8](repeating: 0, count: padding)) }
    }
}

struct XDRReader {
    private let data: Data
    private(set) var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var remaining: Int { data.endIndex - offset }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw XDRError.underflow }
        defer { offset += 4 }
        return data[offset..<offset + 4].reduce(0) { ($0 << 8) | UInt32($1) }
    }
    mutating func u64() throws -> UInt64 {
        guard remaining >= 8 else { throw XDRError.underflow }
        defer { offset += 8 }
        return data[offset..<offset + 8].reduce(0) { ($0 << 8) | UInt64($1) }
    }
    mutating func bool() throws -> Bool { try u32() != 0 }
    mutating func fixed(_ count: Int) throws -> Data {
        let padded = count + (4 - count % 4) % 4
        guard count >= 0, remaining >= padded else { throw XDRError.underflow }
        defer { offset += padded }
        return Data(data[offset..<offset + count])
    }
    mutating func opaque(maximum: Int) throws -> Data {
        let count = Int(try u32())
        guard count <= maximum else { throw XDRError.tooLong }
        return try fixed(count)
    }
    mutating func string(maximum: Int) throws -> String {
        String(decoding: try opaque(maximum: maximum), as: UTF8.self)
    }
}

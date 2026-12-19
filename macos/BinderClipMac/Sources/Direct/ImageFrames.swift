import Foundation
enum ClipboardFrameError: Error { case invalidMetadata, invalidChunk, queueFull, integrity, storage }
enum ImageFrames {
    static let capability = "chunkedTransfers"
    static let version = 1
    static let chunkBytes = 512 * 1024
    static let headerBytes = 48
    private static let magic = Data([0x42, 0x43, 0x54, 0x31])

    static func validID(_ id: String) -> Bool { UUID(uuidString: id)?.uuidString.lowercased() == id }
    static func isChunk(_ data: Data) -> Bool { data.prefix(4) == magic }
    static func packChunk(id: String, offset: Int64, data: Data) throws -> Data {
        guard validID(id), offset >= 0, (1...chunkBytes).contains(data.count) else { throw ClipboardFrameError.invalidChunk }
        var result = magic + Data(id.utf8)
        var bigEndian = UInt64(offset).bigEndian
        withUnsafeBytes(of: &bigEndian) { result.append(contentsOf: $0) }
        result.append(data)
        return result
    }
    static func unpackChunk(_ packet: Data) throws -> (String, Int64, Data) {
        guard isChunk(packet), ((headerBytes + 1)...(headerBytes + chunkBytes)).contains(packet.count) else { throw ClipboardFrameError.invalidChunk }
        let id = String(decoding: packet.dropFirst(4).prefix(36), as: UTF8.self)
        let offset = packet.dropFirst(40).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard validID(id), offset <= UInt64(Int64.max) else { throw ClipboardFrameError.invalidChunk }
        return (id, Int64(offset), Data(packet.dropFirst(headerBytes)))
    }
}

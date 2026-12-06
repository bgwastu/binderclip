import Foundation

/// Read-only browsing of a phone's shared storage over the encrypted WebSocket.
///
/// Mac → phone (secure text): `fs_list`, `fs_stat`, `fs_read`, `fs_volume`, `fs_cancel`, each with a
/// lowercase UUID `rid`. Phone → Mac: `fs_state {enabled}` whenever sharing changes, then per request
/// `fs_list_result {entries, more}` pages, `fs_stat_result`, `fs_volume_result`, `fs_error {code}`, or
/// for reads a run of `BCF2` binary frames closed by `fs_read_done {size, mtime}`.
/// Paths are relative to the storage root, NFC, "/"-separated, and validated by `PhonePath`.
enum PhoneFilesProtocol {
    static let capability = "phoneFiles"
    static let version = 1
    /// `BCF2` + request ID (16 bytes) + file offset (UInt64, big-endian) + data.
    static let magic = Data("BCF2".utf8)
    static let headerBytes = 4 + 16 + 8
    static let frameDataBytes = 256 * 1024
    static let maximumReadBytes = 4 * 1024 * 1024
    static let pageEntries = 500

    static let phoneMessageTypes: Set<String> = ["fs_state", "fs_list_result", "fs_stat_result", "fs_read_done", "fs_volume_result", "fs_error"]

    static func isFrame(_ data: Data) -> Bool {
        data.count >= headerBytes && data.prefix(4) == magic
    }

    static func frame(rid: UUID, offset: UInt64, payload: Data) -> Data {
        var data = magic
        withUnsafeBytes(of: rid.uuid) { data.append(contentsOf: $0) }
        var big = offset.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    static func parseFrame(_ data: Data) -> (rid: UUID, offset: UInt64, payload: Data)? {
        guard isFrame(data), data.count <= headerBytes + frameDataBytes else { return nil }
        let bytes = [UInt8](data.prefix(headerBytes))
        let rid = UUID(uuid: (bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11],
                              bytes[12], bytes[13], bytes[14], bytes[15], bytes[16], bytes[17], bytes[18], bytes[19]))
        let offset = bytes[20..<28].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return (rid, offset, Data(data.dropFirst(headerBytes)))
    }

    static func errorCode(_ error: PhoneFileError) -> String {
        switch error {
        case .notFound: return "notFound"
        case .notDirectory: return "notDirectory"
        case .isDirectory: return "isDirectory"
        case .denied: return "denied"
        case .disabled: return "disabled"
        case .unreachable: return "unreachable"
        case .busy: return "busy"
        case .io: return "io"
        case .invalid: return "invalid"
        }
    }

    static func error(code: String?) -> PhoneFileError {
        switch code {
        case "notFound": return .notFound
        case "notDirectory": return .notDirectory
        case "isDirectory": return .isDirectory
        case "denied": return .denied
        case "disabled": return .disabled
        case "busy": return .busy
        case "invalid": return .invalid
        default: return .io
        }
    }

    private static func number(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let int = number.int64Value
        return int >= 0 && NSNumber(value: int) == number ? int : nil
    }

    static func attributes(_ json: [String: Any]) -> PhoneFileAttributes? {
        guard let dir = json["dir"] as? Bool, let size = number(json["size"]), let mtime = number(json["mtime"]) else { return nil }
        return PhoneFileAttributes(isDirectory: dir, size: dir ? 0 : UInt64(size), modified: mtime)
    }

    /// Entries whose names cannot be represented (too long, "/" or NUL) are dropped, not fatal.
    static func entry(_ json: [String: Any]) -> PhoneDirectoryEntry? {
        guard let raw = json["name"] as? String, let name = PhonePath.normalizedName(raw),
              let attributes = attributes(json) else { return nil }
        return PhoneDirectoryEntry(name: name, attributes: attributes)
    }
}

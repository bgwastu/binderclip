import Foundation

/// Read-only view of a phone's shared storage. Paths are relative to the storage root, "" is the
/// root itself, and components are joined with "/". Every call completes exactly once, on any queue.
protocol PhoneFileSystem: AnyObject {
    func attributes(_ path: String, _ done: @escaping (Result<PhoneFileAttributes, PhoneFileError>) -> Void)
    func list(_ path: String, _ done: @escaping (Result<[PhoneDirectoryEntry], PhoneFileError>) -> Void)
    func read(_ path: String, offset: UInt64, count: Int, _ done: @escaping (Result<Data, PhoneFileError>) -> Void)
    func volume(_ done: @escaping (Result<PhoneVolumeStats, PhoneFileError>) -> Void)
    /// Like `read`, also returning the file's attributes as of the read, so a cache can tell whether
    /// the bytes belong to the version it already holds.
    func readWithAttributes(_ path: String, offset: UInt64, count: Int,
                            _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void)
    /// `readWithAttributes` for data nobody is waiting for yet (readahead): it may wait behind reads
    /// that someone is.
    func prefetch(_ path: String, offset: UInt64, count: Int,
                  _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void)
}

extension PhoneFileSystem {
    func readWithAttributes(_ path: String, offset: UInt64, count: Int,
                            _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void) {
        read(path, offset: offset, count: count) { result in
            switch result {
            case .failure(let error): done(.failure(error))
            case .success(let data):
                self.attributes(path) { attributes in done(attributes.map { (data, $0) }) }
            }
        }
    }

    func prefetch(_ path: String, offset: UInt64, count: Int,
                  _ done: @escaping (Result<(Data, PhoneFileAttributes), PhoneFileError>) -> Void) {
        readWithAttributes(path, offset: offset, count: count, done)
    }
}

enum PhoneFileError: Error, Equatable, Sendable {
    case notFound, notDirectory, isDirectory, denied, disabled, unreachable, busy, io, invalid
}

struct PhoneFileAttributes: Equatable, Sendable {
    var isDirectory: Bool
    var size: UInt64
    /// Milliseconds since 1970, as reported by the phone.
    var modified: Int64
}

struct PhoneDirectoryEntry: Equatable, Sendable {
    let name: String
    let attributes: PhoneFileAttributes
}

struct PhoneVolumeStats: Equatable, Sendable {
    let total: UInt64
    let free: UInt64
}

enum PhonePath {
    static let maximumBytes = 4096
    static let maximumNameBytes = 255

    /// Names come from Finder (often NFD) and from Android (NFC); the wire always carries NFC.
    static func normalizedName(_ raw: String) -> String? {
        let name = raw.precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= maximumNameBytes,
              !name.contains("/"), !name.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        return name
    }

    static func child(_ parent: String, _ rawName: String) -> String? {
        guard let name = normalizedName(rawName) else { return nil }
        let path = parent.isEmpty ? name : parent + "/" + name
        return path.utf8.count <= maximumBytes ? path : nil
    }

    static func isValid(_ path: String) -> Bool {
        if path.isEmpty { return true }
        guard path.utf8.count <= maximumBytes else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { normalizedName(String($0)) == String($0) }
    }

    static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    static func name(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }
}

import Foundation
import SQLite3

enum BrowserFavicons {
    /// Read Chromium's local cache without contacting the sites in the tab list.
    static func read(_ pages: [[String: String]]) -> [String: Data] {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let folders = ["Google/Chrome", "Google/Chrome Canary", "BraveSoftware/Brave-Browser"]
        let addresses = Set(pages.compactMap { $0["url"] })
        var icons = [String: Data]()
        for folder in folders {
            let root = base.appendingPathComponent(folder)
            let profiles = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            for profile in profiles where profile == "Default" || profile.hasPrefix("Profile ") {
                let path = root.appendingPathComponent(profile).appendingPathComponent("Favicons").path
                var database: OpaquePointer?
                let status = sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil)
                defer { sqlite3_close(database) }
                guard status == SQLITE_OK else { continue }
                var query: OpaquePointer?
                let sql = """
                    SELECT b.image_data FROM icon_mapping AS m
                    JOIN favicon_bitmaps AS b ON b.icon_id = m.icon_id
                    WHERE m.page_url = ? AND length(b.image_data) BETWEEN 1 AND 65536
                    ORDER BY abs(b.width - 32) LIMIT 1
                    """
                guard sqlite3_prepare_v2(database, sql, -1, &query, nil) == SQLITE_OK else { continue }
                defer { sqlite3_finalize(query) }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                for address in addresses where icons[address] == nil {
                    sqlite3_reset(query)
                    _ = address.withCString { sqlite3_bind_text(query, 1, $0, -1, transient) }
                    if sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0) {
                        icons[address] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0)))
                    }
                }
            }
        }
        return icons
    }
}

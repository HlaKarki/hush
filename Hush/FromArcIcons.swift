import Foundation
import HushCore
import SQLite3

extension FromArc {
    struct Unreadable: Error {
        let reason: String
    }

    // Arc's Favicons file is Chromium's, and Arc holds an exclusive lock on it while it runs, so Hush opens it immutable.
    enum Icons {
        struct Icon {
            let url: String
            let png: Data
        }

        // An Arc pin is often a later page of a site than the one Arc saw an icon on, so any page of the host will do.
        static func read(_ file: URL, pages: [String]) throws -> [String: Icon] {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(file.absoluteString + "?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
                throw Unreadable(reason: db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database")
            }
            let query = """
                SELECT f.url, b.image_data FROM icon_mapping m JOIN favicons f ON f.id = m.icon_id JOIN favicon_bitmaps b ON b.icon_id = f.id
                WHERE m.page_url >= ?1 AND m.page_url < ?2 AND length(b.image_data) > 0
                ORDER BY m.page_url = ?3 DESC, f.icon_type = 1 DESC, b.width = 32 DESC, b.width DESC LIMIT 1
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
                throw Unreadable(reason: String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            var found: [String: Icon] = [:]
            for page in pages {
                guard let origin = origin(of: page) else { continue }
                sqlite3_reset(statement)
                sqlite3_bind_text(statement, 1, origin, -1, transient)
                sqlite3_bind_text(statement, 2, origin.dropLast() + "0", -1, transient)
                sqlite3_bind_text(statement, 3, page, -1, transient)
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    guard let url = sqlite3_column_text(statement, 0), let bytes = sqlite3_column_blob(statement, 1) else { continue }
                    found[page] = Icon(url: String(cString: url), png: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1))))
                case SQLITE_DONE: continue
                default: throw Unreadable(reason: String(cString: sqlite3_errmsg(db)))
                }
            }
            return found
        }

        // Chromium keeps page URLs as strings, so the host's pages are the ones that sort between "origin/" and "origin0".
        private static func origin(of page: String) -> String? {
            guard let start = page.range(of: "://") else { return nil }
            let slash = page[start.upperBound...].firstIndex(of: "/") ?? page.endIndex
            return String(page[..<slash]) + "/"
        }
    }
}

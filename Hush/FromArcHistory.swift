import Foundation
import HushCore
import SQLite3

extension FromArc {
    // Arc's History file is Chromium's, and Arc locks it while it runs, so Hush opens it immutable.
    enum History {
        struct Visit: Sendable {
            let id: Int64
            let url: String
            let title: String
            let time: Date
            // Chromium's core transition type, so a typed visit stays typed.
            let transition: Int
        }

        // Only the visits Chromium's History page shows come over: the end of each redirect chain (bit 0x20000000),
        // and no subframe or keyword-generated visits (core types 3, 4 and 10). Visit times count microseconds from 1601.
        nonisolated static func read(_ file: URL, after: Int64, limit: Int) throws -> [Visit] {
            guard FileManager.default.fileExists(atPath: file.path) else { return [] }
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(file.absoluteString + "?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
                throw Unreadable(reason: db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database")
            }
            let query = """
                SELECT v.id, u.url, u.title, v.visit_time, v.transition & 255 FROM visits v JOIN urls u ON u.id = v.url
                WHERE v.id > ?1 AND NOT u.hidden AND (u.url LIKE 'http://%' OR u.url LIKE 'https://%')
                AND (v.transition & 536870912) != 0 AND (v.transition & 255) NOT IN (3, 4, 10)
                ORDER BY v.id LIMIT ?2
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
                throw Unreadable(reason: String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, after)
            sqlite3_bind_int64(statement, 2, Int64(limit))
            var visits: [Visit] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    guard let url = sqlite3_column_text(statement, 1) else { continue }
                    let title = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
                    let micros = sqlite3_column_int64(statement, 3)
                    visits.append(Visit(id: sqlite3_column_int64(statement, 0), url: String(cString: url), title: title,
                                        time: Date(timeIntervalSince1970: Double(micros) / 1_000_000 - 11_644_473_600),
                                        transition: Int(sqlite3_column_int64(statement, 4))))
                case SQLITE_DONE: return visits
                default: throw Unreadable(reason: String(cString: sqlite3_errmsg(db)))
                }
            }
        }
    }
}

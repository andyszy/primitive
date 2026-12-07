import Foundation
import SQLite3

/// One read-only query against another app's SQLite database. Opens, reads, closes: never
/// holds the file open between refreshes, never writes, never checkpoints. WAL changes are
/// seen because the database is opened normally (read-only), not as immutable.
enum SQLiteReader {
    typealias Row = [String: SQLiteValue]

    enum SQLiteValue: Equatable {
        case text(String), int(Int64), real(Double), null
        var string: String? { if case .text(let s) = self { return s } else { return nil } }
        var int: Int64? {
            switch self {
            case .int(let i): return i
            case .real(let d): return Int64(d)
            default: return nil
            }
        }
        var double: Double? {
            switch self {
            case .real(let d): return d
            case .int(let i): return Double(i)
            default: return nil
            }
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let code: Int32
        let message: String
        var description: String { "SQLite \(code): \(message)" }
    }

    static func query(_ path: String, _ sql: String) throws -> [Row] {
        let base = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)
        do {
            return try run(base + "?mode=ro", sql)
        } catch let failure as Failure where failure.code == SQLITE_CANTOPEN && !FileManager.default.fileExists(atPath: path + "-wal") {
            // A WAL-mode database whose app isn't running has no -wal/-shm, and a read-only
            // connection can't create them. With no writer the file is stable: read it as immutable.
            return try run(base + "?mode=ro&immutable=1", sql)
        }
    }

    private static func run(_ uri: String, _ sql: String) throws -> [Row] {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close_v2(db) }
        guard rc == SQLITE_OK, let db else {
            throw Failure(code: rc, message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed")
        }
        sqlite3_busy_timeout(db, 250)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw Failure(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var rows: [Row] = []
        let n = sqlite3_column_count(stmt)
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw Failure(code: step, message: String(cString: sqlite3_errmsg(db)))
            }
            var row: Row = [:]
            for i in 0..<n {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT: row[name] = .text(String(cString: sqlite3_column_text(stmt, i)))
                default: row[name] = .null
                }
            }
            rows.append(row)
        }
        return rows
    }

    /// ISO 8601 with or without fractional seconds.
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        if let d = try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) { return d }
        return try? Date(s, strategy: .iso8601)
    }
}

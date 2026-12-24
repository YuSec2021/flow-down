import Foundation
import SQLite3

/// SQLite WAL persistence store for DownloadJob records
actor JobStore {
    private var db: OpaquePointer?
    private let dbURL: URL

    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Flowdown", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dbURL = dir.appendingPathComponent("flowdown.db")
    }

    func open() {
        if db != nil { return }
        var handle: OpaquePointer?
        if sqlite3_open(dbURL.path, &handle) == SQLITE_OK {
            db = handle
            exec("PRAGMA journal_mode=WAL;")
            exec("PRAGMA synchronous=NORMAL;")
            exec("""
                CREATE TABLE IF NOT EXISTS jobs (
                    id TEXT PRIMARY KEY,
                    payload TEXT NOT NULL,
                    created_at REAL NOT NULL
                );
                """)
        } else {
            RedactedLog.error("Failed to open SQLite database at \(dbURL.path)")
        }
    }

    func loadAll() -> [DownloadJob] {
        open()
        guard let db else { return [] }
        let sql = "SELECT payload FROM jobs ORDER BY created_at DESC;"
        var stmt: OpaquePointer?
        var results: [DownloadJob] = []
        let decoder = JSONDecoder()

        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0) {
                    let json = String(cString: cStr)
                    if let data = json.data(using: .utf8),
                       let job = try? decoder.decode(DownloadJob.self, from: data) {
                        results.append(job)
                    }
                }
            }
        }
        sqlite3_finalize(stmt)
        return results
    }

    func save(_ job: DownloadJob) {
        open()
        guard let db else { return }
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(job),
              let json = String(data: data, encoding: .utf8) else { return }

        let sql = "INSERT OR REPLACE INTO jobs (id, payload, created_at) VALUES (?, ?, ?);"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, job.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, json, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 3, job.createdAt.timeIntervalSince1970)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func delete(id: UUID) {
        open()
        guard let db else { return }
        let sql = "DELETE FROM jobs WHERE id = ?;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }
}

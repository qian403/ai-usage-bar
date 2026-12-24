import Foundation
import SQLite3

/// 唯讀查詢，欄位一律以文字回傳。
func sqliteRows(_ path: String, _ sql: String) -> [[String]] {
    var db: OpaquePointer?
    // 工具沒在執行時 WAL 資料庫沒有 -wal/-shm，唯讀開不起來，要宣告 immutable。
    let idle = !FileManager.default.fileExists(atPath: path + "-wal")
    let uri = URL(filePath: path).absoluteString + (idle ? "?immutable=1" : "")
    guard FileManager.default.fileExists(atPath: path),
          sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { sqlite3_close(db); return [] }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 1000)
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(statement) }
    var rows: [[String]] = []
    while sqlite3_step(statement) == SQLITE_ROW {
        rows.append((0..<sqlite3_column_count(statement)).map {
            sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
        })
    }
    return rows
}

import Foundation
import SQLite3

/// Reads the thread table of T3 Code. A failure returns no threads, so an unknown schema removes nothing.
enum T3Threads {
    /// The user can restore a thread for a short time after a delete.
    static let undoWindow: TimeInterval = 600

    static func database(home: URL) -> String {
        home.appendingPathComponent(".t3/userdata/statev2.sqlite").path
    }

    static func isThreadID(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9:_-]{1,120}/) != nil
    }

    /// The given threads that T3 Code deleted before the undo window, with a deleted root thread.
    static func deleted(among ids: Set<String>, database: String) -> Set<String> {
        let ids = ids.filter(isThreadID)
        guard !ids.isEmpty else { return [] }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(database, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return []
        }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 500)
        let list = ids.map { "'\($0)'" }.joined(separator: ",")
        let query = """
        SELECT t.thread_id FROM orchestration_v2_projection_threads AS t
        LEFT JOIN orchestration_v2_projection_threads AS r
          ON r.thread_id = CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.lineage.rootThreadId') END
        WHERE t.thread_id IN (\(list))
          AND julianday(t.deleted_at) < julianday('now', '-\(Int(undoWindow)) seconds')
          AND (r.thread_id IS NULL OR r.deleted_at IS NOT NULL)
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: Set<String> = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                if let text = sqlite3_column_text(statement, 0) { result.insert(String(cString: text)) }
            case SQLITE_DONE:
                return result
            default:
                return []
            }
        }
    }
}

import Foundation
import SQLite3

struct AndroidMediaEntry: Codable, Identifiable, Sendable {
    let id: Int64
    let filename: String
    let title: String
    let artist: String?
    let album: String?
}

enum AndroidMediaStore {
    static func read(_ url: URL) throws -> [AndroidMediaEntry] {
        let info = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let bytes = info.fileSize, bytes > 0, bytes <= 512 * 1024 * 1024 else {
            throw DatabaseError.tooLarge
        }

        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        let uri = url.absoluteString + "?immutable=1"
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        guard sqlite3_open_v2(uri, &database, flags, nil) == SQLITE_OK, let database else {
            throw DatabaseError.unsupported
        }
        _ = sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 1_048_576)
        _ = sqlite3_exec(database, "PRAGMA trusted_schema = OFF", nil, nil, nil)

        let schema = "SELECT sql FROM sqlite_master WHERE name = 'files' AND type = 'table'"
        var shape: OpaquePointer?
        defer { sqlite3_finalize(shape) }
        guard sqlite3_prepare_v2(database, schema, -1, &shape, nil) == SQLITE_OK,
              sqlite3_step(shape) == SQLITE_ROW,
              let definition = text(shape, 0)?.uppercased(),
              definition.hasPrefix("CREATE TABLE") else { throw DatabaseError.unsupported }

        let sql = """
        SELECT _id, _data, title, artist, album FROM files
        WHERE media_type = 2 AND _data IS NOT NULL ORDER BY _id LIMIT 50001
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.unsupported
        }

        var entries: [AndroidMediaEntry] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return entries }
            guard result == SQLITE_ROW else { throw DatabaseError.unsupported }
            if Task.isCancelled { throw CancellationError() }
            guard entries.count < 50_000 else { throw DatabaseError.tooManyRows }
            guard let path = text(statement, 1), !path.isEmpty else { continue }
            let filename = URL(fileURLWithPath: path).lastPathComponent
            guard !filename.isEmpty else { continue }
            entries.append(AndroidMediaEntry(id: sqlite3_column_int64(statement, 0), filename: filename,
                                             title: text(statement, 2) ?? filename,
                                             artist: text(statement, 3), album: text(statement, 4)))
        }
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
        guard let chars = sqlite3_column_text(statement, column) else { return nil }
        let length = Int(sqlite3_column_bytes(statement, column))
        let buffer = UnsafeBufferPointer(start: chars, count: min(length, 4096))
        let value = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == "<unknown>" ? nil : value
    }

    private enum DatabaseError: LocalizedError {
        case unsupported, tooLarge, tooManyRows

        var errorDescription: String? {
            switch self {
            case .unsupported: return "Choose a self-contained Android MediaStore database with an audio files table."
            case .tooLarge: return "The Android media database must be under 512 MB."
            case .tooManyRows: return "The Android media database contains more than 50,000 audio rows."
            }
        }
    }
}

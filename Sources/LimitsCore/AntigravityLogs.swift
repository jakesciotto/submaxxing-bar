import Foundation
import SQLite3

/// Reads model calls from the agy CLI's conversation databases in ~/.gemini/antigravity-cli/conversations.
/// Each row of `gen_metadata` is a protobuf with the call in field 1: the model name (21, else the id in 19),
/// token usage (4: 2 input, 3 output, 5 cache reads) and labels (20) that name the call's `last_step_index`.
/// That step's metadata holds the time (1.1, in seconds). agy does not document this format, so a change in
/// agy makes the reader return no records instead of failing.
enum AntigravityLogs {
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".gemini/antigravity-cli/conversations")
    }

    static func records(in database: URL) -> [ModelBreakdown.Record] {
        guard let copy = snapshot(database) else { return [] }
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return [] }

        var times: [Int: Date] = [:]
        rows(db, "SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL") { statement in
            guard let metadata = Protobuf.bytes(blob(statement, 1), 1),
                  let seconds = Protobuf.varint(metadata, 1)
            else { return }
            times[Int(sqlite3_column_int64(statement, 0))] = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        var records: [ModelBreakdown.Record] = []
        rows(db, "SELECT data FROM gen_metadata") { statement in
            guard let call = Protobuf.bytes(blob(statement, 0), 1) else { return }
            let name = (Protobuf.bytes(call, 21) ?? Protobuf.bytes(call, 19)).flatMap { String(bytes: $0, encoding: .utf8) }
            let usage = Protobuf.bytes(call, 4) ?? []
            let weight = Double(Protobuf.varint(usage, 2) ?? 0) + Double(Protobuf.varint(usage, 3) ?? 0)
            guard let name, !name.isEmpty, weight > 0,
                  let step = lastStep(call), let time = times[step]
            else { return }
            records.append(ModelBreakdown.Record(time: time, model: name, weight: weight, key: nil))
        }
        return records
    }

    /// The step this call ended on, from the label pair ("last_step_index", "11").
    private static func lastStep(_ call: [UInt8]) -> Int? {
        for field in Protobuf.fields(call) where field.number == 20 {
            guard let pair = field.bytes,
                  let key = Protobuf.bytes(pair, 1), String(bytes: key, encoding: .utf8) == "last_step_index",
                  let value = Protobuf.bytes(pair, 2)
            else { continue }
            return String(bytes: value, encoding: .utf8).flatMap { Int($0) }
        }
        return nil
    }

    /// agy keeps these databases open in WAL mode, and a read-only open cannot see the WAL without its
    /// index file. So the reader copies the database and its WAL to a private folder, and SQLite merges them.
    private static func snapshot(_ database: URL) -> URL? {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(path: "submaxxing-agy-\(UUID().uuidString)")
        let copy = folder.appending(path: database.lastPathComponent)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try manager.copyItem(at: database, to: copy)
            let wal = URL(fileURLWithPath: database.path + "-wal")
            if manager.fileExists(atPath: wal.path) {
                try? manager.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal"))
            }
            return copy
        } catch {
            try? manager.removeItem(at: folder)
            return nil
        }
    }

    private static func rows(_ db: OpaquePointer?, _ sql: String, _ body: (OpaquePointer?) -> Void) {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        while sqlite3_step(statement) == SQLITE_ROW { body(statement) }
    }

    private static func blob(_ statement: OpaquePointer?, _ column: Int32) -> [UInt8] {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0, let pointer = sqlite3_column_blob(statement, column) else { return [] }
        return Array(UnsafeRawBufferPointer(start: pointer, count: count))
    }
}

/// This type reads just enough of the protobuf wire format to pick fields out of a message.
/// Malformed input ends the field list early.
enum Protobuf {
    struct Field {
        let number: Int
        let varint: UInt64?
        let bytes: [UInt8]?
    }

    static func fields(_ data: [UInt8]) -> [Field] {
        var fields: [Field] = []
        var index = 0
        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < data.count, shift < 64 {
                let byte = data[index]
                index += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
            return nil
        }
        while index < data.count {
            guard let key = readVarint(), key >> 3 > 0, key >> 3 <= UInt64(Int32.max) else { break }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = readVarint() else { return fields }
                fields.append(Field(number: number, varint: value, bytes: nil))
            case 1, 5:
                let size = key & 7 == 1 ? 8 : 4
                guard data.count - index >= size else { return fields }
                index += size
                fields.append(Field(number: number, varint: nil, bytes: nil))
            case 2:
                guard let length = readVarint(), let count = Int(exactly: length), count <= data.count - index else { return fields }
                fields.append(Field(number: number, varint: nil, bytes: Array(data[index ..< index + count])))
                index += count
            default:
                return fields
            }
        }
        return fields
    }

    static func bytes(_ data: [UInt8], _ number: Int) -> [UInt8]? {
        fields(data).first { $0.number == number && $0.bytes != nil }?.bytes
    }

    static func varint(_ data: [UInt8], _ number: Int) -> UInt64? {
        fields(data).first { $0.number == number && $0.varint != nil }?.varint
    }
}

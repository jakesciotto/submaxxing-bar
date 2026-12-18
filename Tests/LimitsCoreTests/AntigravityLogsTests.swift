import Foundation
import SQLite3
import Testing
@testable import LimitsCore

private func varint(_ value: UInt64) -> [UInt8] {
    var value = value
    var bytes: [UInt8] = []
    repeat {
        bytes.append(UInt8(value & 0x7f) | (value >= 0x80 ? 0x80 : 0))
        value >>= 7
    } while value > 0
    return bytes
}

private func field(_ number: Int, _ value: UInt64) -> [UInt8] { varint(UInt64(number << 3)) + varint(value) }
private func field(_ number: Int, _ bytes: [UInt8]) -> [UInt8] { varint(UInt64(number << 3 | 2)) + varint(UInt64(bytes.count)) + bytes }
private func field(_ number: Int, _ text: String) -> [UInt8] { field(number, Array(text.utf8)) }

private func call(name: String?, id: String, input: UInt64, output: UInt64, cacheRead: UInt64, step: Int) -> [UInt8] {
    let usage = field(2, input) + field(3, output) + field(5, cacheRead)
    let label = field(1, "last_step_index") + field(2, String(step))
    let body = field(4, usage) + field(19, id) + (name.map { field(21, $0) } ?? []) + field(20, field(1, "model_enum") + field(2, "M1")) + field(20, label)
    return field(1, body)
}

@Test func agyCallsGetTheirStepTimeAndModelWithoutEffortAndBadRowsAreSkipped() throws {
    let now = Date(timeIntervalSince1970: 1_794_000_000)
    let folder = FileManager.default.temporaryDirectory.appending(path: "agy-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appending(path: "conversation.db").path
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    sqlite3_exec(db, "CREATE TABLE steps (idx integer PRIMARY KEY, metadata blob); CREATE TABLE gen_metadata (idx integer PRIMARY KEY, data blob);", nil, nil, nil)
    func insert(_ table: String, _ index: Int, _ blob: [UInt8]) {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO \(table) VALUES (?, ?)", -1, &statement, nil)
        sqlite3_bind_int64(statement, 1, Int64(index))
        _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        sqlite3_step(statement)
        sqlite3_finalize(statement)
    }
    func stepTime(hoursAgo: Double) -> [UInt8] { field(1, field(1, UInt64(now.timeIntervalSince1970 - hoursAgo * 3600))) }
    insert("steps", 2, stepTime(hoursAgo: 1))
    insert("steps", 3, stepTime(hoursAgo: 48))
    insert("gen_metadata", 0, call(name: "Gemini 4 Hydrogen (XHigh)", id: "gemini-4-hydrogen", input: 250, output: 50, cacheRead: 90_000, step: 2))
    insert("gen_metadata", 1, call(name: "Gemini 4 Hydrogen (Low)", id: "gemini-4-hydrogen", input: 50, output: 50, cacheRead: 0, step: 3))
    insert("gen_metadata", 2, call(name: nil, id: "gemini-4-argon", input: 80, output: 20, cacheRead: 0, step: 3))
    insert("gen_metadata", 3, call(name: "Gemini 4 Argon", id: "gemini-4-argon", input: 999, output: 1, cacheRead: 0, step: 9))
    insert("gen_metadata", 4, [0xff, 0xff, 0xff])
    sqlite3_close(db)

    let records = AntigravityLogs.records(in: URL(fileURLWithPath: path))
    #expect(records.count == 3)
    let rows = ModelBreakdown.aggregate(records, now: now)
    #expect(rows.map(\.model) == ["Gemini 4 Hydrogen", "gemini-4-argon"])
    #expect(rows[0].recent == 1)
    #expect(rows[0].overall == 0.8)
    #expect(rows[1].overall == 0.2)
}

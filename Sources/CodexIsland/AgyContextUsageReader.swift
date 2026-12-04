import Foundation
import SQLite3

/// Reads the last model call's context budget from the local AGY conversation.
/// This is independent of cumulative transcript token counts and account quota.
struct AgyContextUsageReader {
    private struct FileStamp: Equatable {
        let inode: UInt64
        let size: UInt64
        let modifiedAt: Date

        init?(url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber,
                  let modifiedAt = attributes[.modificationDate] as? Date else { return nil }
            self.inode = inode.uint64Value
            self.size = size.uint64Value
            self.modifiedAt = modifiedAt
        }
    }

    private struct Reading {
        let usage: ThreadContextUsage?
    }

    private struct CachedReading {
        let database: FileStamp
        let wal: FileStamp?
        let reading: Reading
    }

    private static let maximumBlobBytes = 16 * 1024 * 1024
    private var cache: [URL: CachedReading] = [:]

    mutating func read(conversations ids: Set<UUID>, in directory: URL) -> [UUID: ThreadContextUsage] {
        let urls = ids.map { id in (id, directory.appendingPathComponent(id.uuidString.lowercased() + ".db")) }
        let retained = Set(urls.map(\.1))
        cache = cache.filter { retained.contains($0.key) }
        var windows: [UUID: ThreadContextUsage] = [:]
        for (id, url) in urls {
            if Task.isCancelled { break }
            windows[id] = read(at: url)
        }
        return windows
    }

    private mutating func read(at url: URL) -> ThreadContextUsage? {
        guard let database = FileStamp(url: url) else {
            cache[url] = nil
            return nil
        }
        let wal = FileStamp(url: URL(fileURLWithPath: url.path + "-wal"))
        let previous = cache[url]
        if let previous, previous.database == database, previous.wal == wal {
            return previous.reading.usage
        }
        // Read the WAL when present. Immutable mode can open closed databases
        // without creating a shared-memory sidecar, but cannot see live writes.
        let reading = query(path: url.path, flags: SQLITE_OPEN_READONLY)
            ?? ((wal?.size ?? 0) <= 32
                ? query(path: url.absoluteString + "?immutable=1", flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
                : nil)
        guard let reading else {
            return previous?.database.inode == database.inode ? previous?.reading.usage : nil
        }
        cache[url] = CachedReading(database: database, wal: wal, reading: reading)
        return reading.usage
    }

    private func query(path: String, flags: Int32) -> Reading? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 20)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT CASE WHEN length(data) <= ?1 THEN data END FROM gen_metadata ORDER BY idx DESC LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(statement, 1, Int64(Self.maximumBlobBytes))
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            guard let bytes = sqlite3_column_blob(statement, 0) else {
                return Reading(usage: nil)
            }
            let size = Int(sqlite3_column_bytes(statement, 0))
            guard size > 0, size <= Self.maximumBlobBytes else {
                return Reading(usage: nil)
            }
            return Reading(usage: Self.decode(UnsafeRawBufferPointer(start: bytes, count: size)))
        case SQLITE_DONE:
            return Reading(usage: nil)
        default:
            return nil
        }
    }

    private static func decode(_ bytes: UnsafeRawBufferPointer) -> ThreadContextUsage? {
        // AGY's gen_metadata row wraps GeneratorMetadata (1), its request
        // metadata (9), and ContextWindowMetadata (10). Decode only the two
        // numeric fields and leave prompts and other embedded data untouched.
        guard case .message(let generator)? = field(1, in: bytes),
              case .message(let request)? = field(9, in: generator),
              case .message(let context)? = field(10, in: request),
              case .integer(let estimatedTokensUsed)? = field(1, in: context),
              case .integer(let maxContextTokens)? = field(4, in: context),
              let used = Int64(exactly: estimatedTokensUsed),
              let capacity = Int64(exactly: maxContextTokens) else { return nil }
        return ThreadContextUsage(used: used, capacity: capacity)
    }

    private enum ProtobufValue {
        case integer(UInt64)
        case message(UnsafeRawBufferPointer)
        case fixedWidth
    }

    private static func field(_ number: UInt64, in bytes: UnsafeRawBufferPointer) -> ProtobufValue? {
        var cursor = 0
        while cursor < bytes.count {
            guard let tag = readVarint(bytes, cursor: &cursor), tag >> 3 > 0 else { return nil }
            let value: ProtobufValue
            switch tag & 7 {
            case 0:
                guard let integer = readVarint(bytes, cursor: &cursor) else { return nil }
                value = .integer(integer)
            case 2:
                guard let length = readVarint(bytes, cursor: &cursor),
                      length <= UInt64(bytes.count - cursor) else { return nil }
                let end = cursor + Int(length)
                value = .message(UnsafeRawBufferPointer(rebasing: bytes[cursor..<end]))
                cursor = end
            case 1, 5:
                let width = (tag & 7) == 1 ? 8 : 4
                guard width <= bytes.count - cursor else { return nil }
                cursor += width
                value = .fixedWidth
            default:
                return nil
            }
            if tag >> 3 == number { return value }
        }
        return nil
    }

    private static func readVarint(_ bytes: UnsafeRawBufferPointer, cursor: inout Int) -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: 0, to: 64, by: 7) {
            guard cursor < bytes.count else { return nil }
            let byte = bytes[cursor]
            cursor += 1
            guard shift < 63 || byte <= 1 else { return nil }
            value |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return value }
        }
        return nil
    }
}

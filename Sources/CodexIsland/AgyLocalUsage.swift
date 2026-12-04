import Foundation
import SQLite3

struct AgyUsageInterval<Key: Hashable & Sendable>: Equatable, Sendable {
    let start: Key
    let counts: AgyTokenCounts
}

struct AgyUsageHistory: Equatable, Sendable {
    let daily: [AgyUsageInterval<String>]
    let hourly: [AgyUsageInterval<Date>]
}

struct AgySessionDetails: Equatable, Sendable {
    let title: String?
    let model: String?
    let counts: AgyTokenCounts
    var updatedAt: Date? = nil
    var contextWindow: ThreadContextUsage? = nil
}

struct AgyModelDisplay {
    private static let effortNames: Set<Substring> = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    let fullName: String
    let shortName: String
    let effort: String?

    init(_ rawName: String?) {
        let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        fullName = name.isEmpty ? "—" : name
        let id = name.split(separator: "/").last ?? Substring(name)
        var parts = id.lowercased().split { $0.isWhitespace || $0 == "-" || $0 == "(" || $0 == ")" }
        guard parts.count >= 3, parts[0] == "gemini",
              parts[1].split(separator: ".", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else {
            shortName = fullName
            effort = nil
            return
        }

        if parts.count > 3, let suffix = parts.last, Self.effortNames.contains(suffix) {
            effort = CodexDisplayPolicy.reasoningEffortLabel(String(parts.removeLast()))
        } else {
            effort = nil
        }
        shortName = parts.dropFirst().map(\.capitalized).joined(separator: "-")
    }
}

struct AgyLocalUsage: Equatable, Sendable {
    var today: AgyUsageInterval<Date>?
    var history: AgyUsageHistory?
    var sessions: [String: AgySessionDetails] = [:]

    var todayTokens: Int64? { today?.counts.totalTokens }
}

struct DashboardUsageBucket: Identifiable {
    enum ID: Hashable {
        case day(String)
        case hour(Date)
    }

    let id: ID
    let codexTokens: Int64?
    let agyCounts: AgyTokenCounts?

    var totalTokens: Double {
        Double(max(0, codexTokens ?? 0)) + Double(max(0, agyCounts?.totalTokens ?? 0))
    }

    static func daily(codex: [DailyUsageBucket], agy: [AgyUsageInterval<String>]) -> [Self] {
        let agyByDay = Dictionary(agy.map { ($0.start, $0.counts) }, uniquingKeysWith: { _, last in last })
        return codex.map { day in
            Self(id: .day(day.startDate), codexTokens: day.tokens, agyCounts: agyByDay[day.startDate])
        }
    }

    static func hourly(
        codex: [HourlyUsageBucket],
        agy: [AgyUsageInterval<Date>],
        now: Date = .now,
        calendar: Calendar = CodexUsageTimeline.calendar()
    ) -> [Self] {
        let hours = CodexUsageTimeline.lastHoursIncludingCurrent(
            count: CodexDailyTokenUsageReader.recentHourCount, now: now, calendar: calendar
        )
        let codexByHour = Dictionary(codex.map { ($0.hourStart, $0.tokens) }, uniquingKeysWith: { _, last in last })
        let agyByHour = Dictionary(agy.map { ($0.start, $0.counts) }, uniquingKeysWith: { _, last in last })
        return hours.map { hour in
            Self(id: .hour(hour), codexTokens: codexByHour[hour], agyCounts: agyByHour[hour])
        }
    }
}

enum DashboardConversation: Identifiable {
    case codex(ThreadSummary)
    case agy(id: String, details: AgySessionDetails?, running: AgyActivity.Session?)

    var id: String {
        switch self {
        case .codex(let thread): return "codex-\(thread.id)"
        case .agy(let id, _, _): return "agy-\(id)"
        }
    }

    var codexThread: ThreadSummary? {
        guard case .codex(let thread) = self else { return nil }
        return thread
    }

    private var isActive: Bool {
        switch self {
        case .codex(let thread): return thread.executionState == .running || thread.executionState == .waitingForInput
        case .agy(_, _, let running): return running != nil
        }
    }

    private var updatedAt: Date {
        switch self {
        case .codex(let thread): return thread.updatedAt ?? .distantPast
        case .agy(_, let details, let running):
            return max(details?.updatedAt ?? .distantPast, running?.updatedAt ?? .distantPast)
        }
    }

    static func ordered(
        codex: [ThreadSummary], agy: [String: AgySessionDetails], runningAgy: [AgyActivity.Session]
    ) -> [Self] {
        let active = Dictionary(runningAgy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let agyIDs = Set(agy.keys).union(active.keys).sorted()
        let rows = codex.map(Self.codex) + agyIDs.map { Self.agy(id: $0, details: agy[$0], running: active[$0]) }
        return rows.sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            return lhs.updatedAt > rhs.updatedAt
        }
    }
}

actor AgyLocalUsageReader {
    enum Scope: Equatable, Sendable {
        case today, recentSessions, history
    }

    private struct ConversationSummary {
        let title: String?
        let updatedAt: Date?
    }

    private struct Log {
        let identity: String
        let size: UInt64
        let modifiedAt: Date
        let records: [AgyModelUsage]
    }

    private var logs: [URL: Log] = [:]
    private var contexts = AgyContextUsageReader()
    private var lastCachePruneDay: Date?

    func read(
        sessions: [AgyActivity.Session], scope: Scope,
        home: URL = FileManager.default.homeDirectoryForCurrentUser, now: Date = .now,
        calendar: Calendar = CodexUsageTimeline.calendar()
    ) -> AgyLocalUsage {
        let dataDirectory = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        let brain = dataDirectory.appendingPathComponent("brain", isDirectory: true)
        let directories = conversationDirectories(in: brain)
        let today = calendar.startOfDay(for: now)
        pruneOldLogs(today: today, calendar: calendar)
        var result = AgyLocalUsage()

        var historyRetained: Set<URL>?
        if let directories {
            let counts: AgyTokenCounts?
            if scope == .history {
                if let historyResult = history(in: directories, now: now, calendar: calendar) {
                    result.history = historyResult.history
                    historyRetained = historyResult.retained
                    counts = historyResult.history.daily.last?.counts
                } else {
                    counts = nil
                }
            } else {
                counts = todayCounts(in: directories, from: today, through: now)
            }
            result.today = counts.map { .init(start: today, counts: $0) }
        }

        guard scope != .today, !Task.isCancelled else { return result }
        let legacyIDs = legacyConversationIDs(for: sessions, directories: directories ?? [])
        var active: [UUID: AgyActivity.Session] = [:]
        for session in sessions {
            if let id = session.conversationID ?? legacyIDs[session.id] { active[id] = session }
        }
        let summaries = conversationSummaries(in: dataDirectory, activeIDs: Array(active.keys))
        var candidates = summaries.mapValues { $0.updatedAt ?? .distantPast }
        for directory in directories ?? [] {
            guard let id = UUID(uuidString: directory.lastPathComponent), candidates[id] == nil,
                  let values = try? transcript(in: directory).resourceValues(forKeys: [.contentModificationDateKey]),
                  let modifiedAt = values.contentModificationDate else { continue }
            candidates[id] = modifiedAt
        }
        let recentIDs = candidates.sorted { lhs, rhs in
            lhs.value == rhs.value ? lhs.key.uuidString < rhs.key.uuidString : lhs.value > rhs.value
        }.prefix(CodexDisplayPolicy.recentThreadFetchLimit).map(\.key)
        let ids = Set(recentIDs).union(active.keys)
        let windows = contexts.read(conversations: ids, in: dataDirectory.appendingPathComponent("conversations"))
        var retainedSessionLogs: Set<URL> = []
        for id in ids {
            if Task.isCancelled { break }
            let session = active[id]
            let summary = summaries[id]
            let folder = brain.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
            let logURL = transcript(in: folder)
            retainedSessionLogs.insert(logURL)
            let records = records(in: logURL).filter { $0.timestamp <= now }
            guard session != nil || summary != nil || !records.isEmpty else { continue }
            let counts = records.reduce(into: AgyTokenCounts()) { $0.add($1.counts) }
            let latest = [summary?.updatedAt, records.last?.timestamp, session?.updatedAt]
                .compactMap { $0 }.filter { $0 <= now }.max()
            let key = session?.id ?? AgyActivity.sessionID(for: id)
            result.sessions[key] = AgySessionDetails(
                title: summary?.title, model: session?.model ?? records.last?.model, counts: counts,
                updatedAt: latest, contextWindow: windows[id]
            )
        }
        if !Task.isCancelled, let historyRetained {
            let retained = historyRetained.union(retainedSessionLogs)
            logs = logs.filter { retained.contains($0.key) }
        }
        return result
    }

    private func todayCounts(in directories: [URL], from start: Date, through now: Date) -> AgyTokenCounts? {
        var counts = AgyTokenCounts()
        for directory in directories {
            if Task.isCancelled { return nil }
            for record in records(in: transcript(in: directory), modifiedSince: start)
                where record.timestamp >= start && record.timestamp <= now {
                counts.add(record.counts)
            }
        }
        return counts
    }

    private func pruneOldLogs(today: Date, calendar: Calendar) {
        guard lastCachePruneDay != today else { return }
        lastCachePruneDay = today
        let cutoff = calendar.date(byAdding: .day, value: 1 - CodexDailyTokenUsageReader.recentDayCount, to: today) ?? today
        logs = logs.filter { $0.value.modifiedAt >= cutoff }
    }

    private func history(in directories: [URL], now: Date, calendar: Calendar) -> (history: AgyUsageHistory, retained: Set<URL>)? {
        let today = calendar.startOfDay(for: now)
        let currentHour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let days = (0..<CodexDailyTokenUsageReader.recentDayCount).reversed().compactMap {
            calendar.date(byAdding: .day, value: -$0, to: today)
        }
        let hours = CodexUsageTimeline.lastHoursIncludingCurrent(
            count: CodexDailyTokenUsageReader.recentHourCount, now: now, calendar: calendar
        )
        let firstDay = days.first ?? today
        let firstHour = hours.first ?? currentHour
        var daily: [Date: AgyTokenCounts] = [:]
        var hourly: [Date: AgyTokenCounts] = [:]
        var retained = Set<URL>()
        for directory in directories {
            if Task.isCancelled { return nil }
            let log = transcript(in: directory)
            for record in records(in: log, modifiedSince: firstDay) {
                let time = record.timestamp
                guard time >= firstDay, time <= now else { continue }
                daily[calendar.startOfDay(for: time), default: AgyTokenCounts()].add(record.counts)
                if time >= firstHour, let hour = calendar.dateInterval(of: .hour, for: time)?.start {
                    hourly[hour, default: AgyTokenCounts()].add(record.counts)
                }
            }
            if let entry = logs[log], entry.modifiedAt >= firstDay { retained.insert(log) }
        }

        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyy-MM-dd"
        let usageHistory = AgyUsageHistory(
            daily: days.map { .init(start: format.string(from: $0), counts: daily[$0] ?? AgyTokenCounts()) },
            hourly: hours.map { .init(start: $0, counts: hourly[$0] ?? AgyTokenCounts()) }
        )
        return (usageHistory, retained)
    }

    private func records(in url: URL, modifiedSince cutoff: Date = .distantPast) -> [AgyModelUsage] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date, modified >= cutoff else { return [] }
        let identity = "\(attributes[.systemNumber] ?? 0):\(attributes[.systemFileNumber] ?? 0)"
        let previous = logs[url]
        if let previous, previous.identity == identity, previous.size == size, previous.modifiedAt == modified {
            return previous.records
        }
        // A transcript can be regenerated in place. Rebuild a changed file
        // so edited or removed model records do not survive in the totals.
        var records: [AgyModelUsage] = []
        do { try AgyUsageReader.scanModelUsage(in: url, to: size) { records.append($0) } }
        catch { return previous?.records ?? [] }
        logs[url] = Log(identity: identity, size: size, modifiedAt: modified, records: records)
        return records
    }

    private func conversationDirectories(in brain: URL) -> [URL]? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        return try? FileManager.default.contentsOfDirectory(at: brain, includingPropertiesForKeys: Array(keys),
                                                            options: .skipsHiddenFiles).filter { directory in
            guard let values = try? directory.resourceValues(forKeys: keys) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    private func legacyConversationIDs(for sessions: [AgyActivity.Session], directories: [URL]) -> [String: UUID] {
        let pending = Set(sessions.filter { $0.conversationID == nil }.map(\.id))
        guard !pending.isEmpty else { return [:] }
        var matches: [String: UUID] = [:]
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent) else { continue }
            let key = AgyActivity.sessionID(for: id)
            if pending.contains(key) { matches[key] = id }
        }
        return matches
    }

    private func transcript(in directory: URL) -> URL {
        directory.appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
    }

    private func conversationSummaries(in directory: URL, activeIDs: [UUID]) -> [UUID: ConversationSummary] {
        let url = directory.appendingPathComponent("conversation_summaries.db")
        return readSummaries(databasePath: url.path, flags: SQLITE_OPEN_READONLY, activeIDs: activeIDs)
            ?? readSummaries(databasePath: url.absoluteString + "?immutable=1",
                             flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, activeIDs: activeIDs) ?? [:]
    }

    private func readSummaries(databasePath: String, flags: Int32, activeIDs: [UUID]) -> [UUID: ConversationSummary]? {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(databasePath, &database, flags, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(database, 20)

        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let parameters = activeIDs.indices.map { "?\($0 + 2)" }.joined(separator: ",")
        let running = activeIDs.isEmpty ? "0 = 1" : "conversation_id IN (\(parameters))"
        let sql = """
        SELECT conversation_id, substr(coalesce(nullif(trim(title), ''), nullif(trim(preview), '')), 1, 160),
               last_modified_time
        FROM conversation_summaries
        WHERE (coalesce(nesting_depth, 0) = 0 AND last_user_input_time > '0001-01-01') OR \(running)
        ORDER BY (\(running)) DESC, last_modified_time DESC
        LIMIT ?1
        """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(statement, 1, Int64(CodexDisplayPolicy.recentThreadFetchLimit + activeIDs.count))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in activeIDs.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 2), id.uuidString.lowercased(), -1, transient)
        }

        var summaries: [UUID: ConversationSummary] = [:]
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            if let key = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: key)) {
                let title = sqlite3_column_text(statement, 1).map { String(cString: $0) }
                let updatedAt = sqlite3_column_text(statement, 2).flatMap {
                    agyDate(String(cString: $0).replacingOccurrences(of: " ", with: "T"))
                }
                summaries[id] = ConversationSummary(title: title, updatedAt: updatedAt)
            }
            status = sqlite3_step(statement)
        }
        return status == SQLITE_DONE ? summaries : nil
    }
}

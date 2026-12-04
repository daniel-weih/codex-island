import Darwin
import Foundation
import SQLite3

@main
@MainActor
struct RuntimeChecks {
    private static var failures = 0

    static func main() async {
        if CommandLine.arguments.contains("--shutdown-child-fixture") {
            // Exercise actual process exit; keeping this test process alive
            // would let the old delayed kill hide the orphan regression.
            atexit { CodexAppServerClient.shutdownAll() }
            do {
                let client = CodexAppServerClient()
                try await client.start()
                _ = try await client.request(method: "fixture/pause-for-shutdown")
                if CommandLine.arguments.contains("--stop-first") {
                    client.stop()
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                exit(EXIT_SUCCESS)
            } catch { exit(EXIT_FAILURE) }
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-island-runtime-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            setenv("ISLAND_RUNTIME_FIXTURE", directory.path, 1)
            // Local rollout discovery stays inside the disposable fixture too.
            setenv("CODEX_HOME", directory.path, 1)
            defer { try? FileManager.default.removeItem(at: directory) }
            try await checkServerRequestRejection(directory)
            try await checkOutputEOF(directory)
            try await checkStoppedRefresh(directory)
            try await checkStoppedActivity(directory)
            try await checkAccountChange(directory)
            try await checkExpansionRefresh(directory)
            await checkProfileDownloadLimits()
            try await checkApplicationShutdown(directory)
            try await checkLauncherTermination(directory)
            try checkAgyActivity(directory)
            try checkAgyPluginUpgrade(directory)
            try checkAgyUsage(directory)
            try await checkAgyUsageHistory(directory)
            checkAgyModelDisplay()
            checkMixedConversationOrder()
            checkCombinedActivityTimeline()
            checkActivityChartPreference()
        } catch {
            expect(false, "unexpected error: \(error)")
        }
        guard failures == 0 else {
            fputs("\(failures) runtime check(s) failed\n", stderr)
            exit(EXIT_FAILURE)
        }
        print("All runtime checks passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures += 1; fputs("FAIL: \(message)\n", stderr) }
    }

    private static func checkAgyModelDisplay() {
        let neon = AgyModelDisplay("gemini-4-neon-medium")
        expect(neon.shortName == "4-Neon" && neon.effort == "medium" && neon.fullName == "gemini-4-neon-medium",
               "shorten the Gemini identifier and preserve it for the model tooltip")
        let flash = AgyModelDisplay("models/gemini-3.5-flash-lite-high")
        expect(flash.shortName == "3.5-Flash-Lite" && flash.effort == "high",
               "keep Gemini version and multi-part model family intact")
        let argon = AgyModelDisplay("Gemini 4 Argon (Low)")
        expect(argon.shortName == "4-Argon" && argon.effort == "low", "handle an AGY display name as well as a slug")
        let preview = AgyModelDisplay("gemini-3.1-pro-preview")
        expect(preview.shortName == "3.1-Pro-Preview" && preview.effort == nil,
               "preserve a Gemini variant suffix that is not a known effort")
        let other = AgyModelDisplay("example-model-medium")
        expect(other.shortName == "example-model-medium" && other.effort == nil,
               "leave other model identifiers intact")
    }

    private static func checkMixedConversationOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func thread(_ id: String, age: TimeInterval, state: ThreadExecutionState) -> ThreadSummary {
            ThreadSummary(id: id, title: id, status: "", clientSource: .tui, model: nil,
                          reasoningEffort: nil, serviceTier: nil, serviceTierSource: nil, tokenUsage: nil,
                          executionState: state, cwd: nil, rolloutPath: nil, updatedAt: now.addingTimeInterval(-age))
        }
        let codex = [thread("older", age: 300, state: .idle),
                     thread("new", age: 5, state: .running),
                     thread("older-2", age: 500, state: .idle)]
        let agy = ["finished": AgySessionDetails(title: "Finished", model: nil, counts: AgyTokenCounts(),
                                                 updatedAt: now.addingTimeInterval(-30))]
        let running = AgyActivity.Session(id: "working", conversationID: nil, model: nil,
                                          updatedAt: now.addingTimeInterval(-20))
        let ordered = DashboardConversation.ordered(codex: codex, agy: agy, runningAgy: [running])
        expect(ordered.map(\.id) == ["codex-new", "agy-working", "agy-finished", "codex-older", "codex-older-2"],
               "rank active sessions and completed sessions by recency across both providers")
        let finishedOnly = DashboardConversation.ordered(codex: codex, agy: agy, runningAgy: [])
        expect(finishedOnly.prefix(3).map(\.id) == ["codex-new", "agy-finished", "codex-older"],
               "starting Codex work leaves the latest completed AGY session in the mixed list")
    }

    private static func checkAgyActivity(_ directory: URL) throws {
        let activity = directory.appendingPathComponent("activity", isDirectory: true)
        try FileManager.default.createDirectory(at: activity, withIntermediateDirectories: true)

        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &process, size) == size else {
            expect(false, "read test process identity")
            return
        }
        let stamp = "\(process.pbi_pid).\(process.pbi_start_tvsec).\(process.pbi_start_tvusec)"
        let staleStamp = "\(process.pbi_pid).\(process.pbi_start_tvsec + 1).\(process.pbi_start_tvusec)"
        let first = activity.appendingPathComponent("\(stamp).\(String(repeating: "a", count: 64)).active")
        let second = activity.appendingPathComponent("\(stamp).\(String(repeating: "b", count: 64)).active")
        let stale = activity.appendingPathComponent("\(staleStamp).\(String(repeating: "c", count: 64)).active")

        try Data().write(to: stale)
        expect(!AgyActivity.isRunning(in: activity), "an activity marker from a reused PID does not start the pulse")
        expect(!FileManager.default.fileExists(atPath: stale.path), "stale activity markers are removed")

        try Data().write(to: first)
        try Data().write(to: second)
        expect(AgyActivity.isRunning(in: activity), "AGY activity starts the pulse")
        try FileManager.default.removeItem(at: first)
        expect(AgyActivity.isRunning(in: activity), "one completed turn leaves a second active turn running")
        try FileManager.default.removeItem(at: second)
        expect(!AgyActivity.isRunning(in: activity), "the pulse stops after the last turn completes")
    }

    private static func checkAgyPluginUpgrade(_ directory: URL) throws {
        let plugin = directory.appendingPathComponent(".gemini/config/plugins/codex-island-activity")
        let packaged = directory.appendingPathComponent("bundled-activity-plugin")
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: packaged, withIntermediateDirectories: true)
        let installedHook = plugin.appendingPathComponent("hooks.json")
        let manifest = plugin.appendingPathComponent("plugin.json")
        let newHook = "exec '\(AgyActivity.installedExecutablePath)' --agy-activity-hook"
        let oldHook = "exec '/Applications/Codex Island.app/Contents/MacOS/Codex Island' --agy-activity-hook"
        let legacyManifest = [
            "name": "codex-island-activity",
            "displayName": "Codex Island Activity",
            "description": "Shows local Antigravity CLI activity in Codex Island.",
            "version": "1.0.0"
        ]
        var newManifest = legacyManifest
        newManifest["displayName"] = "x-island Activity"
        newManifest["description"] = "Shows local Antigravity CLI activity in x-island."
        try JSONEncoder().encode(newManifest).write(to: packaged.appendingPathComponent("plugin.json"))
        try JSONEncoder().encode(legacyManifest).write(to: manifest)
        try Data(newHook.utf8).write(to: packaged.appendingPathComponent("hooks.json"))
        try Data(oldHook.utf8).write(to: installedHook)
        AgyActivity.upgradeInstalledPlugin(from: packaged, home: directory)
        let upgradedHook = try String(contentsOf: installedHook, encoding: .utf8)
        expect(upgradedHook == newHook, "the existing activity plugin follows the renamed installed app")
        let upgradedManifest = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: manifest))
        expect(upgradedManifest == newManifest, "the activity plugin shows x-island and keeps its registered name")

        let customized = oldHook + " # local customization"
        try Data(customized.utf8).write(to: installedHook)
        var customManifest = legacyManifest
        customManifest["displayName"] = "My activity monitor"
        customManifest["additionalSetting"] = "custom value"
        try JSONEncoder().encode(customManifest).write(to: manifest)
        AgyActivity.upgradeInstalledPlugin(from: packaged, home: directory)
        let retainedHook = try String(contentsOf: installedHook, encoding: .utf8)
        expect(retainedHook == customized, "the upgrade preserves customized activity hooks")
        customManifest["description"] = newManifest["description"]
        let migratedCustomManifest = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: manifest))
        expect(migratedCustomManifest == customManifest, "the plugin upgrade updates only original branding fields")
    }

    private static func checkCombinedActivityTimeline() {
        let agyCounts = AgyTokenCounts(input: 6, output: 3, cacheRead: 1)
        let daily = DashboardUsageBucket.daily(codex: [
            .init(startDate: "2026-11-01", tokens: 20),
            .init(startDate: "2026-11-02", tokens: 4)
        ], agy: [
            .init(start: "2026-11-02", counts: agyCounts),
            .init(start: "2026-10-31", counts: agyCounts)
        ])
        expect(daily.map(\.id) == [.day("2026-11-01"), .day("2026-11-02")], "the daily plot keeps the displayed calendar window")
        expect(daily.first?.agyCounts == nil && daily.last?.agyCounts == agyCounts,
               "daily counts are matched by date even when the sources cover different dates")
        expect(daily.map(\.totalTokens) == [20, 14], "each stacked bar scales by the combined provider totals")

        let calendar = CodexUsageTimeline.calendar(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let now = ISO8601DateFormatter().date(from: "2026-11-01T09:30:00Z")!
        let current = now.addingTimeInterval(-1_800)
        let previous = current.addingTimeInterval(-3_600)
        let hourly = DashboardUsageBucket.hourly(codex: [.init(hourStart: previous, tokens: 20)], agy: [
            .init(start: current, counts: agyCounts),
            .init(start: previous, counts: .init())
        ], now: now, calendar: calendar)
        expect(hourly.count == 48 && hourly.last?.id == .hour(current), "the hourly timeline ends at the current hour")
        let lastPair = Array(hourly.suffix(2))
        if lastPair.count == 2 {
            expect(lastPair[0].id == .hour(previous) && lastPair[0].codexTokens == 20 && lastPair[0].agyCounts?.totalTokens == 0,
                   "the first repeated hour keeps its Codex usage and known zero AGY usage")
            expect(lastPair[1].codexTokens == nil && lastPair[1].agyCounts == agyCounts,
                   "the second repeated hour shows AGY without borrowing Codex usage from the previous hour")
        }
    }

    private static func checkActivityChartPreference() {
        let suite = "codex-island-chart-fixture-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            expect(false, "create chart preference fixture")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let navigation = IslandNavigation(defaults: defaults)
        expect(!navigation.isActivityChartExpanded, "the chart starts collapsed with fresh preferences")
        navigation.toggleActivityChart()
        navigation.navigate(to: .islandSettings)
        navigation.reset()
        expect(navigation.isActivityChartExpanded, "navigating away and collapsing the island preserves the chart state")
        let reopened = IslandNavigation(defaults: defaults)
        expect(reopened.isActivityChartExpanded, "an expanded chart is restored on restart")
        reopened.toggleActivityChart()
        expect(!IslandNavigation(defaults: defaults).isActivityChartExpanded, "a collapsed chart is also restored")
        let legacyAgyChartKey = "codexIsland.agyActivityChartExpanded"
        defaults.set(true, forKey: legacyAgyChartKey)
        let migrated = IslandNavigation(defaults: defaults)
        expect(migrated.isActivityChartExpanded, "opening either legacy chart opens the combined chart after an update")
        expect(defaults.object(forKey: legacyAgyChartKey) == nil, "the legacy AGY chart preference is retired")
        migrated.toggleActivityChart()
        expect(!IslandNavigation(defaults: defaults).isActivityChartExpanded, "closing the combined chart takes precedence after migration")
    }

    private static func checkAgyUsage(_ directory: URL) throws {
        let fileManager = FileManager.default
        let fixture = directory.appendingPathComponent("agy-fixture", isDirectory: true)
        let logFolder = fixture.appendingPathComponent(
            ".gemini/antigravity-cli/brain/example/.system_generated/logs", isDirectory: true
        )
        try fileManager.createDirectory(at: logFolder, withIntermediateDirectories: true)
        let executable = fixture.appendingPathComponent("agy")
        let script = #"""
        #!/bin/sh
        case "$*" in
            --help) /bin/cat "$AGY_FIXTURE/help.txt" >&2 ;;
            'usage --json') /bin/cat "$AGY_FIXTURE/quota.json" ;;
            --settings*)
                [ -t 0 ] && [ -t 1 ] || exit 2
                hook=$(/usr/bin/printf '%s' "$2" | /usr/bin/plutil -extract statusLine.command raw -o - -) || exit 2
                /bin/sh -c "$hook" < "$AGY_FIXTURE/status.json" ;;
            *) exit 1 ;;
        esac
        """#
        try Data(script.utf8).write(to: executable)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let help = fixture.appendingPathComponent("help.txt")
        let quota = #"""
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
            {"name":"Gemini models","buckets":[
                {"name":"Weekly","window":"weekly","remaining_fraction":0.42,"reset_time":"2026-12-05T12:00:00Z"},
                {"name":"Five hours","window":"5h","remaining_fraction":1,"disabled":true},
                {"name":"Other","window":"other","remaining_fraction":0}
            ]}
        ]}}}
        """#
        try quota.write(to: fixture.appendingPathComponent("quota.json"), atomically: true, encoding: .utf8)
        try "Available subcommands:\n  usage    Show account quota usage\n"
            .write(to: help, atomically: true, encoding: .utf8)
        let environment = ["PATH": fixture.path, "AGY_FIXTURE": fixture.path]
        let compact = try AgyUsageReader.readSnapshot(environment: environment)
        let windows = compact.groups.flatMap(\.buckets)
        expect(windows.count == 3, "agy usage preserves the CLI's quota groups and windows")
        expect(windows.first?.fraction == 0.42 && windows.first?.resetsAt != nil,
               "agy quota decodes fractions and UTC reset timestamps")
        expect(windows.dropFirst().first?.isDisabled == true && windows.dropFirst().first?.fraction == nil,
               "agy disabled windows do not display their placeholder fractions")
        expect(windows.last?.fraction == 0, "agy depleted quota remains distinguishable from a disabled window")

        try "--settings    Session settings\nAvailable subcommands:\n  usage    Show account quota usage\n"
            .write(to: help, atomically: true, encoding: .utf8)
        let status = fixture.appendingPathComponent("status.json")
        try #"""
        {
          "email": " mira.work+test@example.test ", "plan_tier": " Google AI Pro ",
          "quota": {"gemini-weekly":{"remaining_fraction":0.25,"reset_time":"2026-12-06T12:00:00Z"}}
        }
        """#.write(to: status, atomically: true, encoding: .utf8)
        let expanded = try AgyUsageReader.readSnapshot(environment: environment)
        expect(expanded.account?.name == "mira.work+test" && expanded.account?.plan == "Google AI Pro",
               "the account row uses the full email local part and the reported subscription")
        expect(expanded.groups.first?.buckets.first?.fraction == 0.25,
               "the visible quota follows the same account status as the name and plan")
        expect(expanded.groups.first?.buckets.count == 3, "a partial status line preserves the available quota windows")
        let quotaFile = fixture.appendingPathComponent("quota.json")
        try fileManager.removeItem(at: quotaFile)
        try #"""
        {
          "email": "previous@example.test", "plan_tier": "Google AI Pro",
          "quota": {
            "gemini-weekly": {"remaining_fraction":0.995,"reset_time":"2026-12-06T12:00:00Z"},
            "gemini-5h": {"remaining_fraction":0.83,"reset_time":"2026-12-03T08:00:00Z"}
          }
        }
        """#.write(to: status, atomically: true, encoding: .utf8)
        let shared = try AgyUsageReader.readSnapshot(environment: environment)
        expect(shared.account?.name == "previous"
               && shared.groups.first?.buckets.map(\.fraction) == [0.995, 0.83],
               "a complete status line supplies the account and both quotas without a separate usage command")
        try quota.write(to: quotaFile, atomically: true, encoding: .utf8)
        try #"{"email":"second@example.test","plan_tier":"  "}"#.write(to: status, atomically: true, encoding: .utf8)
        let switched = try AgyUsageReader.readSnapshot(environment: environment)
        expect(switched.account?.name == "second" && switched.account?.plan == nil,
               "switching accounts replaces the name and clears the previous subscription")
        try #"{"plan_tier":"Google AI Pro"}"#.write(to: status, atomically: true, encoding: .utf8)
        let signedOut = try AgyUsageReader.readSnapshot(environment: environment)
        expect(signedOut.account == nil && signedOut.groups.first?.buckets.first?.fraction == 0.42,
               "absence of identity clears the account row while keeping available quota")

        try "Available subcommands:\n  models   List models\n"
            .write(to: help, atomically: true, encoding: .utf8)
        do {
            _ = try AgyUsageReader.readSnapshot(environment: environment)
            expect(false, "an old agy CLI cannot receive a positional usage command")
        } catch AgyQuotaError.unsupportedCLI { }

        let now = try Date.ISO8601FormatStyle().parse("2026-12-03T04:00:00Z")
        let log = logFolder.appendingPathComponent("transcript_full.jsonl")
        func row(
            _ date: String, type: String = "PLANNER_RESPONSE", source: String = "MODEL", status: String = "DONE",
            model: String = "example-a", content: String = ""
        ) -> String {
            #"{"created_at":"\#(date)","type":"\#(type)","source":"\#(source)","status":"\#(status)","model":"\#(model)","#
                + #""input_tokens":4,"output_tokens":3,"cache_read_tokens":2,"content":"\#(content)"}"#
        }
        let rows = [
            row("2026-12-02T15:59:59Z"),
            row("2026-12-03T00:00:00+08:00", content: String(repeating: "x", count: 70_000)),
            row("2026-12-03T01:00:00.125+08:00", status: "ERROR", model: "example-b"),
            row("2026-12-03T02:00:00+08:00", type: "CHECKPOINT", source: "SYSTEM"),
            row("2026-12-03T03:00:00+08:00", status: "RUNNING"),
            row("2026-12-03T04:00:00+08:00", model: "partial")
        ]
        try rows.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.modificationDate: now], ofItemAtPath: log.path)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let usage = try AgyUsageReader.readToday(home: fixture, now: now, calendar: calendar)
        expect(Set(usage.models.keys) == ["example-a", "example-b"],
               "agy usage uses local midnight and excludes checkpoints, running and uncommitted records")
        expect(usage.total == AgyTokenCounts(calls: 2, input: 8, output: 6, cacheRead: 4),
               "agy usage counts oversized and errored responses with recorded tokens")
    }

    private static func configure(_ directory: URL, _ configuration: JSONObject = [:]) throws {
        try JSONSerialization.data(withJSONObject: configuration)
            .write(to: directory.appendingPathComponent("config.json"), options: .atomic)
    }

    private static func checkAgyUsageHistory(_ directory: URL) async throws {
        let home = directory.appendingPathComponent("agy-history", isDirectory: true)
        let data = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        let id = UUID()
        let logDirectory = data.appendingPathComponent(
            "brain/\(id.uuidString.lowercased())/.system_generated/logs", isDirectory: true
        )
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let log = logDirectory.appendingPathComponent("transcript_full.jsonl")
        let now = try Date.ISO8601FormatStyle().parse("2026-12-03T04:00:00Z")
        let calendar = CodexUsageTimeline.calendar(timeZone: TimeZone(secondsFromGMT: 8 * 3600)!)
        func record(_ date: String, input: Int) -> String {
            #"{"type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","model":"fixture-model","created_at":"\#(date)","input_tokens":\#(input),"cache_read_tokens":5,"output_tokens":2}"# + "\n"
        }
        let records = record("2026-11-03T02:00:00Z", input: 1)
            + record("2026-12-02T15:59:59Z", input: 3)
            + record("2026-12-02T16:00:00Z", input: 7)
            + record("2026-12-03T05:00:00Z", input: 80)
        try records.write(to: log, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: log.path)

        var database: OpaquePointer?
        let dbPath = data.appendingPathComponent("conversation_summaries.db").path
        guard sqlite3_open(dbPath, &database) == SQLITE_OK, let database else {
            expect(false, "open AGY title fixture")
            sqlite3_close(database)
            return
        }
        let sql = """
        CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT,
            last_modified_time TEXT, last_user_input_time TEXT, nesting_depth INTEGER);
        INSERT INTO conversation_summaries VALUES ('\(id.uuidString.lowercased())', 'Fixture session', '',
            '2026-12-03 03:59:25.871672+00:00', '2026-12-02 16:00:00+00:00', 0);
        """
        expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, "write AGY title fixture")
        sqlite3_close(database)

        let conversations = data.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        var conversation: OpaquePointer?
        let conversationPath = conversations.appendingPathComponent(id.uuidString.lowercased() + ".db").path
        defer { sqlite3_close(conversation) }
        guard sqlite3_open(conversationPath, &conversation) == SQLITE_OK else {
            expect(false, "open AGY context fixture")
            return
        }
        func varint(_ value: UInt64) -> [UInt8] {
            var remaining = value
            var bytes: [UInt8] = []
            while remaining >= 128 {
                bytes.append(UInt8(remaining & 127) | 128)
                remaining >>= 7
            }
            return bytes + [UInt8(remaining)]
        }
        func message(_ field: UInt8, _ bytes: [UInt8]) -> [UInt8] {
            [field << 3 | 2] + varint(UInt64(bytes.count)) + bytes
        }
        func context(used: UInt64, capacity: UInt64) -> String {
            let window = [UInt8(8)] + varint(used) + [32] + varint(capacity)
            let request = message(5, Array("Fixture prompt".utf8)) + message(10, window)
            return message(1, message(9, request)).map { String(format: "%02x", $0) }.joined()
        }
        let contextFixture = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB NOT NULL);
        INSERT INTO gen_metadata VALUES (0, X'\(context(used: 60, capacity: 400))');
        INSERT INTO gen_metadata VALUES (1, X'\(context(used: 120, capacity: 400))');
        """
        expect(sqlite3_exec(conversation, contextFixture, nil, nil, nil) == SQLITE_OK,
               "write AGY context fixture into the WAL")

        let session = AgyActivity.Session(id: AgyActivity.sessionID(for: id), conversationID: nil, model: nil)
        let reader = AgyLocalUsageReader()
        let compact = await reader.read(sessions: [session], scope: .today, home: home, now: now, calendar: calendar)
        expect(compact.todayTokens == 14 && compact.history == nil && compact.sessions.isEmpty,
               "AGY reports today's total without loading chart or session data")
        expect(compact.today?.start == calendar.startOfDay(for: now),
               "AGY's live usage is tagged with the local day it represents")
        expect(CodexDisplayPolicy.combinedTodayTokens(codex: 61, agy: compact.todayTokens) == 75,
               "today's header includes usage from both providers")
        expect(CodexDisplayPolicy.combinedTodayTokens(codex: nil, agy: compact.todayTokens) == 14
               && CodexDisplayPolicy.combinedTodayTokens(codex: 61, agy: nil) == 61
               && CodexDisplayPolicy.combinedTodayTokens(codex: nil, agy: nil) == nil,
               "today's header handles providers that have not reported usage")
        expect(CodexDisplayPolicy.combinedTodayTokens(codex: .max, agy: 14) == .max,
               "today's combined usage saturates at Int64.max")

        let first = await reader.read(sessions: [session], scope: .history, home: home, now: now, calendar: calendar)
        expect(first.history?.daily.count == 30 && first.history?.hourly.count == 48,
               "AGY fills both chart ranges through the current interval")
        expect(first.history?.daily.last?.start == "2026-12-03" && first.history?.daily.last?.counts.totalTokens == 14
               && first.today == compact.today && first.today?.counts == first.history?.daily.last?.counts,
               "AGY chart and header agree on today's usage, cutting at local midnight and excluding future records")
        expect(first.history?.daily.reduce(Int64(0), { $0 + $1.counts.totalTokens }) == 24,
               "AGY drops records outside the 30-day chart")
        expect(first.history?.hourly.filter { $0.counts.calls > 0 }.map { $0.counts.totalTokens } == [10, 14],
               "AGY hourly usage keeps the adjacent buckets around local midnight")
        expect(first.sessions[session.id]?.title == "Fixture session" && first.sessions[session.id]?.model == "fixture-model",
               "legacy active markers resolve the actual AGY title and model from local state")
        expect(first.sessions[session.id]?.counts.totalTokens == 32,
               "a live session includes its own older usage outside the chart")
        expect(first.sessions[session.id]?.contextWindow == ThreadContextUsage(used: 120, capacity: 400),
               "an AGY row reads the latest recorded window from the WAL, apart from cumulative tokens")

        let handle = try FileHandle(forWritingTo: log)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(record("2026-12-02T16:00:00Z", input: 33).utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(1)], ofItemAtPath: log.path)
        let refreshedContext = "INSERT INTO gen_metadata VALUES (2, X'\(context(used: 5, capacity: 500))');"
        expect(sqlite3_exec(conversation, refreshedContext, nil, nil, nil) == SQLITE_OK,
               "write an updated context budget")
        let recent = await reader.read(sessions: [], scope: .recentSessions, home: home, now: now, calendar: calendar)
        expect(recent.todayTokens == 40 && recent.history == nil,
               "AGY today usage updates when the dashboard chart is folded")
        expect(recent.sessions[session.id]?.contextWindow?.usedPercent == 1,
               "live AGY context reflects a subsequent committed window change")
        expect(sqlite3_exec(conversation, "INSERT INTO gen_metadata VALUES (3, X'0A81');", nil, nil, nil) == SQLITE_OK,
               "write a truncated context record")
        let rewritten = await reader.read(sessions: [], scope: .history, home: home, now: now, calendar: calendar)
        expect(rewritten.history?.daily.last?.counts.totalTokens == 40 && rewritten.history?.daily.reduce(Int64(0), {
            $0 + $1.counts.totalTokens
        }) == 40, "a regenerated AGY transcript replaces its previous usage")
        expect(rewritten.sessions[session.id]?.title == "Fixture session"
               && rewritten.sessions[session.id]?.updatedAt == agyDate("2026-12-03T03:59:25.871672Z"),
               "a completed AGY session remains available with its summary timestamp and without a running marker")
        expect(rewritten.sessions[session.id]?.contextWindow == nil,
               "a malformed latest record leaves the context ring unavailable")
    }

    private static func events(_ directory: URL) -> [String] {
        ((try? String(contentsOf: directory.appendingPathComponent("events"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    private static func waitUntil(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(condition(), description)
    }

    private static func checkServerRequestRejection(_ directory: URL) async throws {
        try configure(directory)
        let client = CodexAppServerClient()
        defer { client.stop() }
        try await client.start()
        // The fixture sends an approval request with the pending RPC's numeric
        // ID and a tool request with a string ID before replying to this RPC.
        let result = try await client.request(method: "fixture/server-requests", timeout: 2)
        expect(result.bool("rejectedBoth") == true,
               "server approvals and tool requests must be rejected without consuming the pending RPC")
        let ping = try await client.request(method: "fixture/ping", timeout: 2)
        expect(ping.bool("ok") == true, "rejecting server requests must preserve the connection")
    }

    private static func checkOutputEOF(_ directory: URL) async throws {
        try configure(directory)
        let client = CodexAppServerClient()
        defer { client.stop() }
        try await client.start()
        _ = try await client.request(method: "fixture/close-output")
        do {
            _ = try await client.request(method: "fixture/ping", timeout: 0.3)
            expect(false, "closed stdout must reject requests")
        } catch CodexAppServerError.requestTimedOut {
            expect(false, "stdout EOF must immediately invalidate a still-running child")
        } catch { }
        try await client.start()
        do {
            let result = try await client.request(method: "fixture/ping", timeout: 0.3)
            expect(result.bool("ok") == true, "a connection with closed stdout can restart")
        } catch {
            expect(false, "a connection with closed stdout can restart: \(error)")
        }
    }

    private static func checkStoppedRefresh(_ directory: URL) async throws {
        try configure(directory, ["stallAccount": true])
        let before = events(directory)
        let model = CodexStatusViewModel()
        model.refresh()
        try await waitUntil("full refresh reaches account/read") {
            events(directory).filter { $0 == "account/read" }.count
                > before.filter { $0 == "account/read" }.count
        }
        model.refresh() // Coalesce a second refresh while the first one awaits its RPC.
        model.stop()
        try await Task.sleep(nanoseconds: 250_000_000)
        expect(!model.isRefreshing, "stop immediately clears the refreshing indicator")
        expect(events(directory).filter { $0 == "launch" }.count
               == before.filter { $0 == "launch" }.count + 1,
               "a queued refresh must not restart the server after stop")
        expect(model.snapshot.lastUpdated == nil, "stopped refresh cannot publish a stale snapshot")
        model.stop()
        try configure(directory)
        model.start()
        try await waitUntil("the model can start again after stop") {
            model.snapshot.lastUpdated != nil && !model.isRefreshing
        }
        model.stop()
    }

    private static func checkAccountChange(_ directory: URL) async throws {
        let weekly: JSONObject = ["usedPercent": 30, "windowDurationMins": 10_080, "resetsAt": 2_000_000_000]
        let fiveHours: JSONObject = ["usedPercent": 5, "windowDurationMins": 300, "resetsAt": 1_999_999_000]
        try configure(directory, [
            "account": ["type": "chatgpt", "email": "old@fixture.invalid", "planType": "plus"],
            "tokens": 111,
            "rateLimits": ["planType": "plus", "primary": fiveHours, "secondary": weekly]
        ])
        var initial = CodexSnapshot.initial
        initial.account = AccountSummary(authType: "chatgpt", planType: nil, requiresOpenAIAuth: false)
        initial.profileIdentity = ProfileIdentitySummary(displayName: "Previous account", avatarData: Data([1]))
        let model = CodexStatusViewModel(initialSnapshot: initial)
        defer { model.stop() }
        model.refresh()
        try await waitUntil("initial account refresh completes") { !model.isRefreshing }
        expect(model.snapshot.usage.lifetimeTokens == 111, "initial account usage loads")
        expect(model.snapshot.rateLimit?.displayWindows.map(\.windowDurationMinutes) == [10_080, 300],
               "the Plus fixture displays the reported weekly and five-hour windows in that order")
        try configure(directory, [
            "account": ["type": "chatgpt", "email": "new@fixture.invalid", "planType": "pro"],
            "tokens": 222,
            "rateLimits": ["planType": "pro", "primary": weekly]
        ])
        model.refresh()
        try await waitUntil("switched account refresh completes") { !model.isRefreshing }
        expect(model.snapshot.usage.lifetimeTokens == 222,
               "account/read identity changes invalidate the previous account usage cache without a notification")
        expect(model.snapshot.profileIdentity == .empty,
               "a changed account cannot retain another account's name or avatar after a profile failure")
        expect(model.snapshot.account.planType == "pro"
               && model.snapshot.rateLimit?.displayWindows.map(\.windowDurationMinutes) == [10_080],
               "switching to a Pro fixture with a single window drops the Plus five-hour quota")
        try configure(directory, ["account": NSNull()])
        model.refresh()
        try await waitUntil("logout refresh completes") { !model.isRefreshing }
        expect(model.snapshot.account == .empty && model.snapshot.profileIdentity == .empty,
               "logout clears account identity")
    }

    private static func checkStoppedActivity(_ directory: URL) async throws {
        try configure(directory, ["stallThreadAfter": 1])
        let initialThreadRequests = events(directory).filter { $0 == "thread/list" }.count
        let model = CodexStatusViewModel()
        model.start()
        defer { model.stop() }
        try await waitUntil("the activity poll waits for thread/list after the initial refresh") {
            events(directory).filter { $0 == "thread/list" }.count == initialThreadRequests + 2
        }
        expect(model.snapshot.todayThreadTokens == nil, "activity fixture has not scanned local usage yet")
        model.stop()
        try await Task.sleep(nanoseconds: 250_000_000)
        expect(model.snapshot.todayThreadTokens == nil,
               "cancelling a pending activity RPC must not begin a detached usage scan after stop")
        await model.refreshDailyThreadTokens()
        expect(model.snapshot.todayThreadTokens == nil,
               "direct local usage refresh also respects an explicit stop")
    }

    private static func checkExpansionRefresh(_ directory: URL) async throws {
        try configure(directory)
        let model = CodexStatusViewModel()
        defer { model.stop() }
        func quotaRequests() -> Int {
            events(directory).filter { $0 == "account/rateLimits/read" }.count
        }
        let before = quotaRequests()
        model.refreshIfStale()
        model.refreshIfStale()
        try await waitUntil("first expansion refresh completes") { !model.isRefreshing }
        expect(quotaRequests() == before + 1, "expansion does not queue another pending quota refresh")

        let lastUpdate = model.snapshot.lastUpdated ?? Date()
        model.refreshIfStale(now: lastUpdate.addingTimeInterval(59))
        expect(!model.isRefreshing, "expansion within one minute uses the cached quota")

        model.refreshIfStale(now: Date().addingTimeInterval(60))
        try await waitUntil("expansion after the cooldown completes") { !model.isRefreshing }
        expect(quotaRequests() == before + 2, "expansion after one minute requests quota again")
    }

    private static func checkProfileDownloadLimits() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProfileResponseFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let account = Data(#"{"chatgpt_account_id":"fixture"}"#.utf8).base64EncodedString()
        let token = "e30.\(account).fixture"
        for avatar in [false, true] {
            ProfileResponseFixture.configure(avatar ? .oversizedAvatar : .oversizedProfile)
            let result = await CodexProfileIdentityProvider.load(authToken: token, session: session)
            expect(result.retrySoon && result.identity.avatarData == nil,
                   "oversized \(avatar ? "avatar" : "profile") response fails without an image")
            expect(ProfileResponseFixture.bytesSent < ProfileResponseFixture.responseSize,
                   "\(avatar ? "avatar" : "profile") size limit cancels the download before receiving its entire body")
        }
        ProfileResponseFixture.configure(.unauthorized)
        let unauthorized = await CodexProfileIdentityProvider.load(authToken: token, session: session)
        expect(unauthorized.authorizationRejected,
               "authentication rejection is detected without downloading even a large error body")
        ProfileResponseFixture.configure(.success)
        let success = await CodexProfileIdentityProvider.load(authToken: token, session: session)
        expect(success.isRemoteProfile && !success.retrySoon && success.identity.displayName == "Fixture"
               && success.identity.avatarData != nil, "bounded downloads preserve valid profiles and avatars")
    }

    private static func checkApplicationShutdown(_ directory: URL) async throws {
        let pidURL = directory.appendingPathComponent("shutdown-child-pid")
        let descendantURL = directory.appendingPathComponent("shutdown-grandchild-pid")
        for (stopFirst, fork) in [(false, false), (true, false), (false, true), (true, true)] {
            try configure(directory, ["shutdownFork": fork])
            try? FileManager.default.removeItem(at: pidURL)
            try? FileManager.default.removeItem(at: descendantURL)
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            helper.arguments = ["--shutdown-child-fixture"] + (stopFirst ? ["--stop-first"] : [])
            helper.standardInput = FileHandle.nullDevice
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            try helper.run()
            defer { if helper.isRunning { kill(helper.processIdentifier, SIGKILL) } }
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while helper.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            expect(!helper.isRunning, "application shutdown finishes within its bounded grace period")
            if !helper.isRunning { expect(helper.terminationStatus == 0, "shutdown fixture exits successfully") }
            let pid = try String(contentsOf: pidURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let child = Int32(pid) else { throw CodexAppServerError.invalidResponse }
            let exited = kill(child, 0) == -1 && errno == ESRCH
            if !exited { kill(child, SIGKILL) }
            expect(exited, "parent exit reaps a TERM-resistant \(stopFirst ? "already-stopping" : "active") app-server")
            if fork {
                let text = try String(contentsOf: descendantURL, encoding: .utf8)
                guard let descendant = Int32(text) else { throw CodexAppServerError.invalidResponse }
                let deadline = ProcessInfo.processInfo.systemUptime + 1
                while kill(descendant, 0) == 0, ProcessInfo.processInfo.systemUptime < deadline {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                let exited = kill(descendant, 0) == -1 && errno == ESRCH
                if !exited { kill(descendant, SIGKILL) }
                expect(exited, "shutdown also terminates a server whose launcher exited first (stopping=\(stopFirst))")
            }
        }
    }

    private static func checkLauncherTermination(_ directory: URL) async throws {
        try configure(directory, ["shutdownFork": true])
        let pidURL = directory.appendingPathComponent("shutdown-grandchild-pid")
        try? FileManager.default.removeItem(at: pidURL)
        let client = CodexAppServerClient()
        defer { client.stop() }
        try await client.start()
        _ = try await client.request(method: "fixture/pause-for-shutdown")
        guard let descendant = Int32(try String(contentsOf: pidURL, encoding: .utf8)) else {
            throw CodexAppServerError.invalidResponse
        }
        defer { if kill(descendant, 0) == 0 { kill(descendant, SIGKILL) } }
        client.stop()
        try await client.start()
        _ = try await client.request(method: "fixture/ping")
        try await waitUntil("stop terminates the launcher and its remaining server") {
            kill(descendant, 0) == -1 && errno == ESRCH
        }
        let ping = try await client.request(method: "fixture/ping")
        expect(ping.bool("ok") == true, "retiring the old process group preserves the replacement connection")
    }
}

/// Delivers a response without Content-Length in small chunks, so a limit
/// checked only after URLSession.data(for:) finishes cannot pass this check.
private final class ProfileResponseFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    enum Mode { case oversizedProfile, oversizedAvatar, success, unauthorized }
    private static var mode = Mode.oversizedProfile
    private static var sent = 0
    static let responseSize = 8 * 1_024 * 1_024
    static var bytesSent: Int { lock.withLock { sent } }
    static func configure(_ newMode: Mode) { lock.withLock { mode = newMode; sent = 0 } }
    private let stateLock = NSLock()
    private var stopped = false
    private var sentForRequest = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let mode = Self.lock.withLock { Self.mode }
        let isProfile = request.url!.path.contains("profiles")
        var headers = ["Content-Type": isProfile ? "application/json" : "image/png"]
        if mode == .unauthorized { headers["Content-Length"] = String(Self.responseSize) }
        let response = HTTPURLResponse(url: request.url!, statusCode: mode == .unauthorized ? 401 : 200,
            httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if mode == .unauthorized {
            sendChunk()
        } else if mode != .oversizedProfile && isProfile {
            client?.urlProtocol(self, didLoad: Data(#"{"profile":{"display_name":"Fixture","profile_picture_url":"https://fixture.invalid/avatar"}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } else if mode == .success {
            let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6X8AAAAASUVORK5CYII=")!
            client?.urlProtocol(self, didLoad: pixel)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            sendChunk()
        }
    }
    override func stopLoading() { stateLock.withLock { stopped = true } }
    private func sendChunk() {
        guard !stateLock.withLock({ stopped }) else { return }
        let size = min(64 * 1_024, Self.responseSize - sentForRequest)
        guard size > 0 else { client?.urlProtocolDidFinishLoading(self); return }
        sentForRequest += size
        Self.lock.withLock { Self.sent += size }
        client?.urlProtocol(self, didLoad: Data(repeating: 32, count: size))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { self.sendChunk() }
    }
}

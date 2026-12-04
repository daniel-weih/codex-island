import Darwin
import Foundation

enum AgyQuotaError: Error {
    case executableNotFound
    case unsupportedCLI
    case unavailable
}

struct AgyAccount: Equatable, Sendable {
    let name: String
    let plan: String?

    init?(email: String?, plan: String?) {
        guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines),
              let separator = email.lastIndex(of: "@"), separator != email.startIndex,
              email.index(after: separator) != email.endIndex,
              !email[..<separator].contains("@") else { return nil }
        name = String(email[..<separator])
        let tier = plan?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.plan = tier?.isEmpty == false ? tier : nil
    }
}

struct AgyAccountSnapshot: Sendable {
    let groups: [AgyQuotaGroup]
    let account: AgyAccount?
}

struct AgyQuotaGroup: Decodable, Sendable {
    let name: String
    let description: String?
    let buckets: [AgyQuotaBucket]
}

struct AgyQuotaBucket: Decodable, Sendable {
    let name: String
    let window: String
    fileprivate let disabled: Bool?
    fileprivate let remainingFraction: Double?
    fileprivate let resetTime: String?

    var isDisabled: Bool { disabled == true }

    var fraction: Double? {
        guard !isDisabled, let remainingFraction, (0...1).contains(remainingFraction) else { return nil }
        return remainingFraction
    }

    var resetsAt: Date? {
        guard !isDisabled, let resetTime else { return nil }
        return agyDate(resetTime)
    }
}

struct AgyTokenCounts: Equatable, Sendable {
    var calls = 0
    var input: Int64 = 0
    var output: Int64 = 0
    var cacheRead: Int64 = 0

    var totalTokens: Int64 { Self.sum(Self.sum(input, cacheRead), output) }

    mutating func add(_ counts: Self) {
        calls += counts.calls
        input = Self.sum(input, counts.input)
        output = Self.sum(output, counts.output)
        cacheRead = Self.sum(cacheRead, counts.cacheRead)
    }

    private static func sum(_ current: Int64, _ increment: Int64) -> Int64 {
        let (result, overflow) = current.addingReportingOverflow(increment)
        return overflow ? .max : result
    }
}

struct AgyModelUsage: Sendable {
    let timestamp: Date
    let model: String
    let counts: AgyTokenCounts
}

struct AgyTodayUsage: Sendable {
    let dayStart: Date
    let models: [String: AgyTokenCounts]

    var total: AgyTokenCounts {
        models.values.reduce(into: AgyTokenCounts()) { $0.add($1) }
    }
}

enum AgyUsageReader {
    static func readSnapshot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: TimeInterval = 12
    ) throws -> AgyAccountSnapshot {
        guard timeout.isFinite, timeout > 0 else { throw AgyQuotaError.unavailable }
        let launchEnvironment = CodexExecutableLocator.augmentedEnvironment(environment: environment)
        let paths = [environment["PATH"], launchEnvironment["PATH"]].compactMap { $0 }.joined(separator: ":")
        guard let executable = paths.split(separator: ":").lazy
            .filter({ $0.hasPrefix("/") })
            .map({ URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("agy") })
            .first(where: {
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory)
                    && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: $0.path)
            }) else { throw AgyQuotaError.executableNotFound }

        let help = try run(
            executable, arguments: ["--help"], environment: launchEnvironment,
            timeout: min(timeout, 3), includeStandardError: true
        )
        // Older versions can interpret a positional argument as a prompt.
        // Verify that the installed binary advertises the usage subcommand.
        let helpText = String(decoding: help, as: UTF8.self)
        guard let subcommands = helpText.range(of: "Available subcommands:"),
              helpText[subcommands.upperBound...].split(whereSeparator: \.isNewline)
                .contains(where: { $0.split(whereSeparator: \.isWhitespace).first == "usage" })
        else { throw AgyQuotaError.unsupportedCLI }

        let status = helpText.contains("--settings")
            ? try? readStatusLine(executable, environment: launchEnvironment, timeout: min(timeout, 8)) : nil
        try Task.checkCancellation()
        if let status, let group = status.geminiGroup {
            return AgyAccountSnapshot(groups: [group], account: status.account)
        }

        let data = try run(
            executable, arguments: ["usage", "--json"], environment: launchEnvironment, timeout: timeout
        )
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(QuotaResponse.self, from: data)
        guard response.status == "SUCCESS", response.command.name == "usage" else {
            throw AgyQuotaError.unavailable
        }
        let groups = response.command.data.groups
        return AgyAccountSnapshot(groups: status?.quotaGroups(matching: groups) ?? groups, account: status?.account)
    }

    static func readToday(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> AgyTodayUsage {
        let manager = FileManager.default
        let root = home.appendingPathComponent(".gemini/antigravity-cli/brain", isDirectory: true)
        let directoryKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let directories = try manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(directoryKeys), options: .skipsHiddenFiles
        )
        let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let start = calendar.startOfDay(for: now)
        var models: [String: AgyTokenCounts] = [:]

        for directory in directories {
            let values = try? directory.resourceValues(forKeys: directoryKeys)
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            let log = directory.appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
            do {
                let file = try log.resourceValues(forKeys: fileKeys)
                guard file.isRegularFile == true, file.isSymbolicLink != true, let size = file.fileSize, size > 0,
                      let modified = file.contentModificationDate, modified >= start else { continue }
                try scanModelUsage(in: log, to: UInt64(size)) { record in
                    guard record.timestamp >= start, record.timestamp <= now else { return }
                    models[record.model, default: AgyTokenCounts()].add(record.counts)
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // CLI cleanup can remove a conversation between enumeration and open.
                continue
            }
        }
        return AgyTodayUsage(dayStart: start, models: models)
    }

    static func scanModelUsage(in log: URL, to size: UInt64, visit: (AgyModelUsage) -> Void) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let modelResponse = Data("PLANNER_RESPONSE".utf8)
        try CodexRolloutLineReader.scanCommittedLines(
            url: log, to: size, oversizedKinds: [.agyModelResponse]
        ) { line, _, _ in
            guard let line, line.range(of: modelResponse) != nil,
                  let row = try? decoder.decode(ModelResponse.self, from: line),
                  row.type == "PLANNER_RESPONSE", row.source == "MODEL",
                  row.status == "DONE" || row.status == "ERROR",
                  let time = agyDate(row.createdAt), !row.model.isEmpty,
                  row.inputTokens >= 0, row.outputTokens >= 0 else { return false }
            visit(AgyModelUsage(timestamp: time, model: row.model,
                                counts: .init(calls: 1, input: row.inputTokens, output: row.outputTokens,
                                              cacheRead: max(0, row.cacheReadTokens ?? 0))))
            return false
        }
    }

    private static func run(
        _ executable: URL, arguments: [String], environment: [String: String],
        timeout: TimeInterval, includeStandardError: Bool = false
    ) throws -> Data {
        // An unlinked temporary file avoids pipe backpressure and stores no
        // named copy of the user's quota response.
        guard let stream = tmpfile() else { throw AgyQuotaError.unavailable }
        defer { fclose(stream) }
        let output = FileHandle(fileDescriptor: fileno(stream), closeOnDealloc: false)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = includeStandardError ? output : FileHandle.nullDevice
        process.terminationHandler = { IslandChildProcesses.shared.didExit($0) }
        try IslandChildProcesses.shared.launch(process)
        defer { if process.isRunning { IslandChildProcesses.shared.terminate(process) } }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw AgyQuotaError.unavailable
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        guard process.terminationStatus == 0 else { throw AgyQuotaError.unavailable }
        try output.seek(toOffset: 0)
        let limit = 256 * 1024
        let data = try output.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw AgyQuotaError.unavailable }
        return data
    }

    // agy exposes email and plan through its status line in an interactive terminal.
    // Use a session-only hook in an empty workspace. No prompt or keystroke is sent.
    private static func readStatusLine(
        _ executable: URL, environment: [String: String], timeout: TimeInterval
    ) throws -> StatusLine? {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let pipe = directory.appendingPathComponent("status").path
        guard mkfifo(pipe, 0o600) == 0 else { throw AgyQuotaError.unavailable }
        let input = open(pipe, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw AgyQuotaError.unavailable }
        defer { close(input) }

        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 40, ws_col: 100, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw AgyQuotaError.unavailable }
        defer { close(master) }
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        guard fcntl(master, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(master, F_SETFL, O_NONBLOCK) == 0 else { throw AgyQuotaError.unavailable }

        let settings: [String: Any] = [
            "trustedWorkspaces": [directory.path],
            "statusLine": ["enabled": true, "command": #"{ /bin/cat; /usr/bin/printf '\036'; } > "$CODEX_ISLAND_AGY_PIPE""#]
        ]
        let process = Process()
        process.executableURL = executable
        let options = try JSONSerialization.data(withJSONObject: settings)
        process.arguments = ["--settings", String(decoding: options, as: UTF8.self)]
        process.environment = environment.merging(["CODEX_ISLAND_AGY_PIPE": pipe]) { _, value in value }
        process.currentDirectoryURL = directory
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { IslandChildProcesses.shared.didExit($0) }
        try IslandChildProcesses.shared.launch(process)
        defer { IslandChildProcesses.shared.terminate(process) }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var bytes = [UInt8](repeating: 0, count: 8192)
        var pending = Data()
        var latest: StatusLine?
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            try Task.checkCancellation()
            // Discard terminal drawing and read only the status-line JSON from the private pipe.
            _ = read(master, &bytes, bytes.count)
            let count = read(input, &bytes, bytes.count)
            if count > 0 {
                pending.append(contentsOf: bytes.prefix(count))
                guard pending.count <= 256 * 1024 else { throw AgyQuotaError.unavailable }
                while let end = pending.firstIndex(of: 0x1e) {
                    if let status = try? decoder.decode(StatusLine.self, from: pending[..<end]),
                       let account = status.account {
                        latest = status
                        if account.plan != nil, status.quota?["gemini-weekly"]?.isReported == true { return status }
                    }
                    pending.removeSubrange(...end)
                }
            } else if !process.isRunning {
                break
            } else {
                Thread.sleep(forTimeInterval: 0.03)
            }
        } while ProcessInfo.processInfo.systemUptime < deadline
        return latest
    }

    private struct StatusLine: Decodable {
        struct Window: Decodable {
            let remainingFraction: Double?
            let resetTime: String?
            let disabled: Bool?

            var isReported: Bool {
                disabled == true || remainingFraction.map { (0...1).contains($0) } == true
            }

            func bucket(named name: String, window: String, defaultDisabled: Bool = false) -> AgyQuotaBucket {
                AgyQuotaBucket(name: name, window: window, disabled: disabled ?? defaultDisabled,
                               remainingFraction: remainingFraction, resetTime: resetTime)
            }
        }

        let email: String?
        let planTier: String?
        let quota: [String: Window]?

        var account: AgyAccount? { AgyAccount(email: email, plan: planTier) }

        // A complete status line supplies both quotas and the account in one read.
        var geminiGroup: AgyQuotaGroup? {
            guard let weekly = quota?["gemini-weekly"], weekly.isReported,
                  let fiveHours = quota?["gemini-5h"], fiveHours.isReported else { return nil }
            return AgyQuotaGroup(name: "Gemini Models", description: nil, buckets: [
                weekly.bucket(named: "Weekly", window: "weekly"),
                fiveHours.bucket(named: "Five hours", window: "5h")
            ])
        }

        func quotaGroups(matching groups: [AgyQuotaGroup]) -> [AgyQuotaGroup]? {
            guard let quota, quota["gemini-weekly"] != nil || quota["gemini-5h"] != nil else { return nil }
            return groups.map { group in
                guard group.name.lowercased().hasPrefix("gemini") else { return group }
                return AgyQuotaGroup(name: group.name, description: group.description, buckets: group.buckets.map { bucket in
                    guard let window = quota["gemini-" + bucket.window], window.isReported else { return bucket }
                    return window.bucket(named: bucket.name, window: bucket.window, defaultDisabled: bucket.isDisabled)
                })
            }
        }
    }

    private struct QuotaResponse: Decodable {
        struct Command: Decodable {
            struct Payload: Decodable {
                let groups: [AgyQuotaGroup]
            }

            let name: String
            let data: Payload
        }

        let status: String
        let command: Command
    }

    private struct ModelResponse: Decodable {
        let type: String
        let source: String
        let status: String
        let createdAt: String
        let model: String
        let inputTokens: Int64
        let outputTokens: Int64
        let cacheReadTokens: Int64?
    }
}

func agyDate(_ text: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
        ?? (try? Date.ISO8601FormatStyle().parse(text))
}

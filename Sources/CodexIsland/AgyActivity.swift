import CryptoKit
import Darwin
import Foundation

enum AgyActivity {
    private static let pluginName = "codex-island-activity"
    static let installedExecutablePath = "/Applications/x-island.app/Contents/MacOS/x-island"
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/CodexIsland/agy-activity", isDirectory: true)

    static func upgradeInstalledPlugin(from bundledPlugin: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let plugin = home.appendingPathComponent(".gemini/config/plugins/\(pluginName)", isDirectory: true)
        guard let folder = try? plugin.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              folder.isDirectory == true, folder.isSymbolicLink != true else { return }

        // Keep the installed plugin ID and any user-customized hook commands.
        let installedHook = plugin.appendingPathComponent("hooks.json")
        if let updated = try? String(contentsOf: bundledPlugin.appendingPathComponent("hooks.json"), encoding: .utf8) {
            let previous = updated.replacingOccurrences(of: installedExecutablePath,
                                                         with: "/Applications/Codex Island.app/Contents/MacOS/Codex Island")
            if previous != updated, installedPluginFile(at: installedHook) == Data(previous.utf8) {
                try? Data(updated.utf8).write(to: installedHook, options: .atomic)
            }
        }

        let manifest = plugin.appendingPathComponent("plugin.json")
        guard let installedData = installedPluginFile(at: manifest),
              var installed = (try? JSONSerialization.jsonObject(with: installedData)) as? [String: Any],
              installed["name"] as? String == pluginName,
              let bundledData = try? Data(contentsOf: bundledPlugin.appendingPathComponent("plugin.json")),
              let bundled = (try? JSONSerialization.jsonObject(with: bundledData)) as? [String: Any],
              bundled["name"] as? String == pluginName else { return }
        let previousCopy = [
            "displayName": "Codex Island Activity",
            "description": "Shows local Antigravity CLI activity in Codex Island."
        ]
        var changed = false
        for (field, previous) in previousCopy {
            if installed[field] as? String == previous, let updated = bundled[field] as? String, updated != previous {
                installed[field] = updated
                changed = true
            }
        }
        if changed, let updated = try? JSONSerialization.data(withJSONObject: installed, options: [.prettyPrinted, .sortedKeys]),
           installedPluginFile(at: manifest) == installedData {
            try? updated.write(to: manifest, options: .atomic)
        }
    }

    private static func installedPluginFile(at url: URL) -> Data? {
        guard let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              file.isRegularFile == true, file.isSymbolicLink != true, let size = file.fileSize, size <= 8192 else { return nil }
        return try? Data(contentsOf: url)
    }

    struct Session: Equatable, Identifiable, Sendable {
        let id: String
        let conversationID: UUID?
        let model: String?
        var updatedAt: Date? = nil
    }

    private struct Metadata: Codable {
        let conversationID: UUID
        let model: String?
    }

    private struct HookEvent: Decodable {
        enum Kind: String, Decodable {
            case preInvocation = "PreInvocation"
            case stop = "Stop"
        }

        let hookEventName: Kind
        let conversationId: UUID
        let modelName: String?
    }

    static func recordHook() {
        // Both hooks accept an empty reply. Only persist the session ID and model.
        defer { print("{}") }
        guard let process = agyAncestor(),
              let data = try? FileHandle.standardInput.readToEnd(),
              let event = try? JSONDecoder().decode(HookEvent.self, from: data) else { return }

        let conversation = sessionID(for: event.conversationId)
        let marker = directory.appendingPathComponent("\(processStamp(process)).\(conversation).active")
        switch event.hookEventName {
        case .preInvocation:
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                       attributes: [.posixPermissions: 0o700])
                let trimmedModel = event.modelName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let model = trimmedModel.flatMap { $0.isEmpty ? nil : String($0.prefix(160)) }
                let metadata = Metadata(conversationID: event.conversationId, model: model)
                try JSONEncoder().encode(metadata).write(to: marker, options: .atomic)
            } catch {
                // Activity reporting is optional for AGY to complete its turn.
            }
        case .stop:
            _ = unlink(marker.path)
        }
    }

    static func sessionID(for conversationID: UUID) -> String {
        SHA256.hash(data: Data(conversationID.uuidString.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func isRunning(in directory: URL = directory) -> Bool {
        !activeSessions(in: directory).isEmpty
    }

    static func activeSessions(in directory: URL = directory) -> [Session] {
        let markers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var sessions: [String: Session] = [:]
        for marker in markers.sorted() where marker.hasSuffix(".active") {
            let parts = marker.split(separator: ".")
            guard parts.count == 5, parts[3].count == 64, let pid = pid_t(parts[0]) else { continue }
            let url = directory.appendingPathComponent(marker)
            if let process = processInfo(pid), processStamp(process) == parts.prefix(3).joined(separator: ".") {
                let id = String(parts[3])
                let metadata = readMetadata(at: url)
                if metadata != nil || sessions[id] == nil {
                    // Previous app builds wrote empty markers. They still indicate an active session.
                    let updatedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    sessions[id] = Session(id: id, conversationID: metadata?.conversationID,
                                           model: metadata?.model, updatedAt: updatedAt)
                }
            } else {
                // A killed CLI may exit without running Stop. Also reject a reused PID.
                _ = unlink(url.path)
            }
        }
        return sessions.values.sorted { $0.id < $1.id }
    }

    private static func readMetadata(at url: URL) -> Metadata? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 2_048,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 2_048) else { return nil }
        return try? JSONDecoder().decode(Metadata.self, from: data)
    }

    private static func agyAncestor() -> proc_bsdinfo? {
        var pid = getppid()
        var name = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2)
        // Antigravity Apps can share the plugin registry. Only local CLI hooks count.
        for _ in 0..<16 {
            guard let process = processInfo(pid) else { return nil }
            if proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name) == "agy" {
                return process
            }
            pid = pid_t(process.pbi_ppid)
        }
        return nil
    }

    private static func processInfo(_ pid: pid_t) -> proc_bsdinfo? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_status != UInt32(SZOMB) else { return nil }
        return info
    }

    private static func processStamp(_ process: proc_bsdinfo) -> String {
        "\(process.pbi_pid).\(process.pbi_start_tvsec).\(process.pbi_start_tvusec)"
    }
}

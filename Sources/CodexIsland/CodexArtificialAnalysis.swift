import Foundation
import CoreFoundation

/// Reads the public site's serialized page data without executing its JavaScript.
enum CodexArtificialAnalysis {
    static let modelsURL = URL(string: "https://artificialanalysis.ai/models")!
    private static let efforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    struct ModelIssue: CustomStringConvertible {
        let model: String
        let message: String
        var versionMismatch = false

        var description: String { model + " · " + message }
    }

    struct Snapshot {
        let version: String
        let scores: [CodexModelConfiguration.AAScore]
        var issues: [ModelIssue] = []

        func requireComplete() throws {
            if !issues.isEmpty { throw ScoreError.modelIssues(issues) }
        }

        func applying(to previous: CodexModelConfiguration, at date: Date) throws -> CodexModelConfiguration {
            // A verified directory with no matching models is a successful empty result.
            // Every successfully parsed model contributes a row even when its score is null.
            if scores.isEmpty { try requireComplete() }
            if let cached = previous.aaIndexVersion, version.compare(cached, options: .numeric) == .orderedAscending,
               scores.isEmpty || issues.contains(where: \.versionMismatch) {
                throw ScoreError.unconfirmedRollback(from: cached, to: version)
            }

            let failedModels = Set(issues.map(\.model))
            let retained = (previous.aaScores ?? []).filter { $0.version == version && failedModels.contains($0.model) }
            var updated = previous
            updated.aaIndexVersion = version
            updated.aaScores = scores + retained
            updated.aaUpdatedAt = date
            return try CodexModelConfiguration.decode(JSONEncoder().encode(updated))
        }
    }

    static func fetchScores(_ models: [CodexModelConfiguration.CatalogModel],
                            load: (URL) async throws -> String = CodexConfigurationRefresh.fetchPage) async throws -> Snapshot {
        let catalogIDs = Set(models.map(\.id))
        let requestedModels = models + CodexModelConfiguration.antigravityModels.filter { !catalogIDs.contains($0.id) }
        let index: [[String: Any]]
        do {
            index = try pageObjects(try await load(modelsURL))
        } catch CodexConfigurationRefresh.RefreshError.invalidSource {
            throw ScoreError.unavailablePage
        } catch CodexConfigurationRefresh.RefreshError.invalidAA {
            throw ScoreError.unknownIndexVersion
        }
        let versions = indexVersions(in: index)
        guard let version = versions.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else {
            throw ScoreError.unknownIndexVersion
        }
        var scores: [CodexModelConfiguration.AAScore] = []
        var issues: [ModelIssue] = []
        guard let releases = releaseURLs(in: index, models: requestedModels), releases.count <= 40 else {
            throw ScoreError.invalidDirectory
        }
        for model in requestedModels {
            try Task.checkCancellation()
            guard let url = releases[model.id] else { continue }
            do {
                let page = try await load(url)
                let entries = try parseScores(page, modelID: model.id, source: url)
                guard let pageVersion = entries.first?.version else { throw ScoreError.invalidModelPage }
                if pageVersion == version {
                    scores += entries
                } else {
                    issues.append(.init(model: model.id, message: "榜单 / Index " + version + " · 模型页 / Model page " + pageVersion,
                                        versionMismatch: true))
                }
            } catch {
                try Task.checkCancellation()
                let reason: String
                switch error {
                case CodexConfigurationRefresh.RefreshError.invalidSource: reason = ScoreError.unavailablePage.localizedDescription
                case CodexConfigurationRefresh.RefreshError.invalidAA: reason = ScoreError.invalidModelPage.localizedDescription
                default: reason = error.localizedDescription
                }
                issues.append(.init(model: model.id, message: reason))
            }
        }
        return Snapshot(version: version, scores: scores, issues: issues)
    }

    private enum ScoreError: LocalizedError {
        case unknownIndexVersion, unavailablePage, invalidDirectory, invalidModelPage
        case modelIssues([ModelIssue]), unconfirmedRollback(from: String, to: String)

        var errorDescription: String? {
            switch self {
            case .unavailablePage: return "AA 网页响应异常 / Invalid AA response"
            case .unknownIndexVersion: return "无法确认 AA 榜单版本 / Unknown AA leaderboard version"
            case .invalidDirectory: return "AA 模型列表无法识别 / Unrecognized AA model directory"
            case .invalidModelPage: return "模型评分格式无法识别 / Unrecognized model score data"
            case .modelIssues(let issues): return issues.map(\.description).joined(separator: "\n")
            case .unconfirmedRollback(let from, let to): return "AA 版本回退待核实 / Unconfirmed AA rollback " + from + " → " + to
            }
        }
    }

    private static func releaseURLs(in objects: [[String: Any]], models: [CodexModelConfiguration.CatalogModel]) -> [String: URL]? {
        let allowed = Set(models.map(\.id))
        var result: [String: URL] = [:]
        var listedModels = Set<String>()
        var hasRelease = false
        for object in objects {
            guard let creator = (object["creator"] as? [String: Any])?["slug"] as? String, !creator.isEmpty,
                  object["release"] == nil,
                  let name = object["name"] as? String, !name.isEmpty,
                  let slug = object["slug"] as? String, !slug.isEmpty else { continue }
            let id = name.lowercased().replacingOccurrences(of: " ", with: "-")
            // Exact release identity prevents matching a similarly named specialist variant.
            if ["openai", "google"].contains(creator), slug != id.replacingOccurrences(of: ".", with: "-") { continue }
            let matchesCatalog = allowed.contains(id) && creator == creatorSlug(for: id)
            if matchesCatalog { listedModels.insert(id) }
            guard let date = object["releaseDate"] as? String, !date.isEmpty else { continue }
            hasRelease = true
            if matchesCatalog {
                result[id] = modelsURL.appendingPathComponent(slug)
            }
        }
        // A named catalog model without a usable release record is not verified absence.
        guard hasRelease, listedModels.count == result.count else { return nil }
        return result
    }

    private static func creatorSlug(for modelID: String) -> String {
        CodexModelConfiguration.antigravityModels.contains { $0.id == modelID } ? "google" : "openai"
    }

    static func parseScores(_ html: String, modelID: String, source: URL) throws -> [CodexModelConfiguration.AAScore] {
        let objects = try pageObjects(html)
        // A release page has one unversioned intelligenceIndex per effort. Multiple
        // active definitions on that page cannot be safely associated with its scores.
        let versions = indexVersions(in: objects)
        guard versions.count == 1, let version = versions.first else { throw ScoreError.invalidModelPage }
        var result: [String: CodexModelConfiguration.AAScore] = [:]
        for object in objects {
            guard (object["creator"] as? [String: Any])?["slug"] as? String == creatorSlug(for: modelID),
                  let release = object["release"] as? [String: Any], let releaseName = release["name"] as? String,
                  releaseName.lowercased().replacingOccurrences(of: " ", with: "-") == modelID,
                  release["slug"] as? String == modelID.replacingOccurrences(of: ".", with: "-"),
                  let name = object["name"] as? String,
                  let rawScore = object["intelligenceIndex"] else { continue }
            // Release pages currently omit effort.slug; the exact displayed suffix is authoritative.
            let suffix = CodexConfigurationRefresh.captures(
                "^" + NSRegularExpression.escapedPattern(for: releaseName) + #" \(([A-Za-z-]+)\)$"#, name).first?.first?.lowercased()
            let effort = (object["effort"] as? [String: Any])?["slug"] as? String
                ?? (suffix == "non-reasoning" ? "none" : suffix)
            guard let effort, efforts.contains(effort) else { throw CodexConfigurationRefresh.RefreshError.invalidAA }
            let score: Double?
            if rawScore is NSNull { score = nil }
            else {
                guard let number = rawScore as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite, (0...100).contains(number.doubleValue) else {
                    throw CodexConfigurationRefresh.RefreshError.invalidAA
                }
                score = number.doubleValue
            }
            let entry = CodexModelConfiguration.AAScore(model: modelID, effort: effort, score: score,
                                                        version: version, source: source.absoluteString)
            if let previous = result[effort], previous != entry { throw CodexConfigurationRefresh.RefreshError.invalidAA }
            result[effort] = entry
        }
        guard !result.isEmpty else { throw CodexConfigurationRefresh.RefreshError.invalidAA }
        return efforts.compactMap { result[$0] }
    }

    private static func indexVersions(in objects: [[String: Any]]) -> Set<String> {
        Set(objects.compactMap { object in
            guard object["deprecated"] as? Bool != true,
                  let name = object["name"] as? String,
                  object["href"] as? String == "/evaluations/artificial-analysis-intelligence-index"
                    || object["slug"] as? String == "artificial-analysis-intelligence-index"
                    || object["shortName"] as? String == "Artificial Analysis Intelligence Index" else { return nil }
            return CodexConfigurationRefresh.captures(
                #"^Artificial Analysis Intelligence Index (v[0-9]+(?:\.[0-9]+)*)$"#, name
            ).first?.first
        })
    }

    private static func pageObjects(_ html: String) throws -> [[String: Any]] {
        guard html.utf8.count <= 8_000_000 else { throw CodexConfigurationRefresh.RefreshError.invalidAA }
        var stream = ""
        for match in CodexConfigurationRefresh.captures(#"(?s)self\.__next_f\.push\((\[.*?\])\)</script>"#, html) {
            guard let data = match[0].data(using: .utf8),
                  let chunk = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  chunk.count == 2, chunk[0] as? Int == 1, let payload = chunk[1] as? String else { continue }
            stream += payload
        }
        var objects: [[String: Any]] = []
        func visit(_ value: Any, depth: Int = 0) {
            guard depth < 100 else { return }
            if let object = value as? [String: Any] {
                objects.append(object)
                for child in object.values { visit(child, depth: depth + 1) }
            } else if let array = value as? [Any] {
                for child in array { visit(child, depth: depth + 1) }
            }
        }
        // Flight chunks can split JSON records; join first, then decode complete records.
        for line in stream.split(separator: "\n") {
            guard let separator = line.firstIndex(of: ":"),
                  let data = String(line[line.index(after: separator)...]).data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) else { continue }
            visit(value)
        }
        guard !objects.isEmpty else { throw CodexConfigurationRefresh.RefreshError.invalidAA }
        return objects
    }
}

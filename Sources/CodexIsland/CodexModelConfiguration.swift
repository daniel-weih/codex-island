import Foundation

/// Bundled and cached model pricing, catalog and scores.
struct CodexModelConfiguration: Codable {
    static let resourceName = "ModelTokenPrices"
    static let bundled = load(resources: .shared)
    private static let priceUnit = "usd_per_million_tokens"

    struct CatalogModel: Codable, Equatable {
        let id: String
        let displayName: String
        let reasoningEfforts: [String]
        let serviceTiers: [String]
        var supportsFast: Bool {
            serviceTiers.contains { ["fast", "priority"].contains($0.lowercased()) }
        }
    }

    // Antigravity models are displayed alongside the models from the Codex catalog.
    static let antigravityModels: [CatalogModel] = [
        .init(id: "gemini-4-neon", displayName: "Gemini 4 Neon",
              reasoningEfforts: ["low", "medium", "high", "xhigh"], serviceTiers: []),
        .init(id: "gemini-4-carbon", displayName: "Gemini 4 Carbon",
              reasoningEfforts: ["low", "medium", "high"], serviceTiers: []),
        .init(id: "gemini-4-hydrogen", displayName: "Gemini 4 Hydrogen",
              reasoningEfforts: ["low", "medium", "high", "xhigh"], serviceTiers: [])
    ]

    // Remember models actually observed in Codex, so historical rates can stay available.
    var knownCodexModelIDs: [String]? = nil
    var catalog: [CatalogModel]? = nil
    var catalogUpdatedAt: Date? = nil
    var pricingUpdatedAt: Date? = nil
    var updateIntervalDays: Int? = nil
    var refreshIntervalStartedAt: Date? = nil
    var aaScores: [AAScore]? = nil
    var aaIndexVersion: String? = nil
    var aaUpdatedAt: Date? = nil

    struct AAScore: Codable, Equatable {
        let model: String
        let effort: String
        let score: Double?
        let version: String
        let source: String
    }

    struct Rate: Codable, Equatable {
        let input: Double
        let cachedInput: Double?
        let output: Double
    }

    struct Model: Codable, Equatable {
        let id: String
        let verifiedOn: String
        let rate: Rate
    }

    private(set) var schemaVersion: Int
    var revision: String
    private(set) var unit: String
    private(set) var sources: [String]
    var models: [Model]

    static func load(resources: AppResources) -> Self? {
        guard let data = resources.data(named: resourceName, withExtension: "json"),
              let card = try? JSONDecoder().decode(Self.self, from: data),
              card.schemaVersion == 2, card.unit == priceUnit else { return nil }
        return try? card.validated()
    }

    static func hasValidCatalogEntries(_ models: [CatalogModel]) -> Bool {
        Set(models.map(\.id)).count == models.count && models.allSatisfy { isID($0.id) && !$0.displayName.isEmpty }
    }

    static func decode(_ data: Data) throws -> Self {
        var card = try JSONDecoder().decode(Self.self, from: data).validated()
        guard card.schemaVersion == 1 else { return card }
        guard let bundled else { throw ValidationError.invalidRateCard }
        // Replace credit-denominated prices and keep the saved catalog, scores and schedule.
        if card.refreshIntervalStartedAt == nil, let pricing = card.pricingUpdatedAt,
           let catalog = card.catalogUpdatedAt, let aa = card.aaUpdatedAt {
            card.refreshIntervalStartedAt = min(pricing, catalog, aa)
        }
        card.schemaVersion = bundled.schemaVersion
        card.unit = bundled.unit
        card.sources = bundled.sources
        card.models = bundled.models
        card.revision = bundled.revision
        card.pricingUpdatedAt = nil
        return card
    }

    private func validated() throws -> Self {
        var card = self
        let versionPattern = #"^v[0-9]+(?:\.[0-9]+)*$"#
        // Older caches recorded a version on each row only. Keep comparable rows.
        if card.aaIndexVersion == nil, let scores = card.aaScores {
            card.aaIndexVersion = scores.map(\.version).max { $0.compare($1, options: .numeric) == .orderedAscending }
            card.aaScores = scores.filter { $0.version == card.aaIndexVersion }
        }
        let isUSD = card.schemaVersion == 2 && card.unit == Self.priceUnit
        let isLegacy = card.schemaVersion == 1 && card.unit == "credits_per_million_tokens"
        guard isUSD || isLegacy,
              Self.isDate(card.revision),
              !card.sources.isEmpty,
              card.sources.allSatisfy({ URL(string: $0)?.scheme == "https" && URL(string: $0)?.host != nil }),
              (card.updateIntervalDays.map { (1...365).contains($0) } ?? true),
              (card.catalog.map(Self.hasValidCatalogEntries) ?? true),
              (card.knownCodexModelIDs.map { Set($0).count == $0.count && $0.allSatisfy(Self.isID) } ?? true),
              (card.aaIndexVersion.map { $0.range(of: versionPattern, options: .regularExpression) != nil } ?? true),
              (card.aaScores.map { scores in
                  Set(scores.map { $0.model + "/" + $0.effort }).count == scores.count && scores.allSatisfy {
                      Self.isID($0.model) && Self.isID($0.effort)
                          && ($0.score.map { $0.isFinite && (0...100).contains($0) } ?? true)
                          && $0.version == card.aaIndexVersion
                          && URL(string: $0.source)?.scheme == "https"
                          && URL(string: $0.source)?.host == "artificialanalysis.ai"
                          && URL(string: $0.source)?.path.hasPrefix("/models/") == true
                  }
              } ?? true),
              !card.models.isEmpty,
              Set(card.models.map(\.id)).count == card.models.count,
              card.models.allSatisfy({ model in
                  Self.isID(model.id) && Self.isDate(model.verifiedOn) && model.verifiedOn <= card.revision
                      && [model.rate.input, model.rate.output]
                          .allSatisfy { $0.isFinite && $0 > 0 }
                      && (model.rate.cachedInput.map { $0.isFinite && (0...model.rate.input).contains($0) } ?? true)
              }) else {
            throw ValidationError.invalidRateCard
        }
        return card
    }

    /// Fill missing bundled prices while preserving saved values.
    func addingMissingBundledPricing() -> Self {
        guard let bundled = Self.bundled else { return self }
        let modelIDs = Set(models.map(\.id))
        let missingModels = bundled.models.filter { !modelIDs.contains($0.id) }
        guard !missingModels.isEmpty else { return self }
        var result = self
        result.models += missingModels
        result.revision = max(revision, bundled.revision)
        return result
    }

    private var modelsByMaxScore: [CatalogModel] {
        var maxScores: [String: Double] = [:]
        for entry in aaScores ?? [] where entry.effort == "max" {
            maxScores[entry.model] = entry.score
        }
        // Swift's stable sort keeps catalog order for ties and missing scores.
        return (catalog ?? []).sorted {
            (maxScores[$0.id] ?? -.infinity) > (maxScores[$1.id] ?? -.infinity)
        }
    }

    var pricingModels: [CatalogModel] {
        let antigravityByPrice = Self.antigravityModels.sorted {
            (rate(for: $0.id)?.output ?? -.infinity) > (rate(for: $1.id)?.output ?? -.infinity)
        }
        let antigravityIDs = Set(antigravityByPrice.map(\.id))
        let ordered = modelsByMaxScore.filter { !antigravityIDs.contains($0.id) }
        let olderIDs = supersededModelIDs
        return ordered.filter { !olderIDs.contains($0.id) }
            + ordered.filter { olderIDs.contains($0.id) }
            + antigravityByPrice
    }

    var supersededModelIDs: Set<String> {
        let models = catalog ?? []
        let versions = models.compactMap { Self.modelFamilyVersion($0.id) }
        return Set(models.filter { model in
            guard let candidate = Self.modelFamilyVersion(model.id) else { return false }
            return versions.contains { other in
                other.family == candidate.family
                    && candidate.version.lexicographicallyPrecedes(other.version)
            }
        }.map(\.id))
    }

    var aaModels: [CatalogModel] {
        let olderIDs = supersededModelIDs
        let antigravityIDs = Set(Self.antigravityModels.map(\.id))
        return modelsByMaxScore.filter { !olderIDs.contains($0.id) && !antigravityIDs.contains($0.id) }
            + Self.antigravityModels
    }

    private static func modelFamilyVersion(_ id: String) -> (family: String, version: [Int])? {
        // Unknown naming schemes remain visible; suffixes identify distinct variants.
        guard id.range(of: #"^gpt-[0-9]+(?:\.[0-9]+)*(?:-[a-z][a-z0-9-]*)?$"#,
                       options: .regularExpression) != nil else { return nil }
        let parts = id.dropFirst(4).split(separator: "-", maxSplits: 1)
        let components = parts[0].split(separator: ".")
        var version = components.compactMap { Int($0) }
        guard version.count == components.count else { return nil }
        // Treat 6 and 6.0 as the same version.
        while version.last == 0 { version.removeLast() }
        return (parts.count > 1 ? String(parts[1]) : "", version)
    }

    var fastModels: [CatalogModel] {
        (catalog ?? []).filter(\.supportsFast)
    }

    /// Only the Codex catalog establishes availability. Pricing rows never add models.
    func retainingCodexModels() -> Self {
        var result = self
        let observed = Set((knownCodexModelIDs ?? []) + (catalog ?? []).map(\.id))
        result.knownCodexModelIDs = observed.sorted()
        let allowed = observed.union(Self.bundled?.models.map(\.id) ?? [])
        result.models.removeAll { !allowed.contains($0.id) }
        return result
    }

    func rate(for model: String?) -> Rate? {
        guard let slug = Self.normalizedModel(model) else { return nil }
        // Only dated snapshots inherit prices; unknown variants stay unpriced.
        return models.first(where: { $0.id == slug })?.rate
            ?? models.first(where: { Self.isDatedSnapshot(slug, of: $0.id) })?.rate
    }

    private static func isDatedSnapshot(_ slug: String, of model: String) -> Bool {
        slug.hasPrefix(model + "-") && isDate(String(slug.dropFirst(model.count + 1)))
    }

    private static func normalizedModel(_ model: String?) -> String? {
        model?.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/").last.map { $0.lowercased() }
    }

    private static func isID(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9][a-z0-9.-]*$"#, options: .regularExpression) != nil
    }

    private static func isDate(_ value: String) -> Bool {
        guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return false }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter.date(from: value).map { formatter.string(from: $0) == value } ?? false
    }

    private enum ValidationError: Error {
        case invalidRateCard
    }
}

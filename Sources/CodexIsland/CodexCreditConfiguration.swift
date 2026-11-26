import Foundation

/// Versioned pricing data. An invalid or absent card leaves calls unpriced.
/// Bundled fallback plus an atomically installed, validated runtime configuration.
struct CodexCreditConfiguration: Codable {
    static let resourceName = "CodexCreditRates"
    static let bundled = load(resources: .shared)
    private static let runtimeLock = NSLock()
    private static var runtime: Self? = bundled
    private static var runtimeGeneration: UInt64 = 0
    static var current: Self? { runtimeLock.withLock { runtime } }
    static var generation: UInt64 { runtimeLock.withLock { runtimeGeneration } }
    static func activate(_ configuration: Self) {
        runtimeLock.withLock { runtime = configuration; runtimeGeneration &+= 1 }
    }

    struct CatalogModel: Codable, Equatable {
        let id: String
        let displayName: String
        let reasoningEfforts: [String]
        let serviceTiers: [String]
        var supportsFast: Bool {
            serviceTiers.contains { ["fast", "priority"].contains($0.lowercased()) }
        }
    }

    struct SubscriptionEstimate: Codable {
        let credits: Double
        let basis: String
    }

    // Remember models actually observed in Codex, so retired models can still price old logs.
    var knownCodexModelIDs: [String]? = nil
    var catalog: [CatalogModel]? = nil
    var catalogUpdatedAt: Date? = nil
    var pricingUpdatedAt: Date? = nil
    var subscriptionEstimates: [String: SubscriptionEstimate]? = nil
    var subscriptionMultipliers: [String: Double]? = nil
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
        let cachedInput: Double
        let output: Double
    }

    struct Model: Codable, Equatable {
        let id: String
        let verifiedOn: String
        let rate: Rate
    }

    struct FastPolicy: Codable, Equatable {
        let family: String
        let verifiedOn: String
        let includedSubscription: Double
        // Optional for historical policies whose purchased-credit rate is unverified.
        let purchasedCredits: Double?
    }

    struct UltrafastPolicy: Codable, Equatable {
        let model: String
        let verifiedOn: String
        let includedSubscription: Double
    }

    let schemaVersion: Int
    var revision: String
    let unit: String
    let sources: [String]
    var models: [Model]
    var fastPolicies: [FastPolicy]
    var ultrafastPolicies: [UltrafastPolicy]? = nil

    static func load(resources: AppResources) -> Self? {
        guard let data = resources.data(named: resourceName, withExtension: "json") else { return nil }
        return try? decode(data)
    }

    static func hasValidCatalogEntries(_ models: [CatalogModel]) -> Bool {
        Set(models.map(\.id)).count == models.count && models.allSatisfy { isID($0.id) && !$0.displayName.isEmpty }
    }

    static func decode(_ data: Data) throws -> Self {
        var card = try JSONDecoder().decode(Self.self, from: data)
        let versionPattern = #"^v[0-9]+(?:\.[0-9]+)*$"#
        // Older caches recorded a version on each row only. Keep comparable rows.
        if card.aaIndexVersion == nil, let scores = card.aaScores {
            card.aaIndexVersion = scores.map(\.version).max { $0.compare($1, options: .numeric) == .orderedAscending }
            card.aaScores = scores.filter { $0.version == card.aaIndexVersion }
        }
        guard card.schemaVersion == 1,
              card.unit == "credits_per_million_tokens",
              isDate(card.revision),
              !card.sources.isEmpty,
              card.sources.allSatisfy({ URL(string: $0)?.scheme == "https" && URL(string: $0)?.host != nil }),
              (card.updateIntervalDays.map { (1...365).contains($0) } ?? true),
              (card.subscriptionEstimates?.allSatisfy { isID($0.key) && $0.value.credits.isFinite && $0.value.credits > 0 && !$0.value.basis.isEmpty } ?? true),
              (card.subscriptionMultipliers?.allSatisfy { plan, multiplier in
                  isID(plan) && plan != "plus" && multiplier.isFinite && multiplier > 0
                      && card.subscriptionEstimates?["plus"].map { ($0.credits * multiplier).isFinite } == true
              } ?? true),
              (card.catalog.map(hasValidCatalogEntries) ?? true),
              (card.knownCodexModelIDs.map { Set($0).count == $0.count && $0.allSatisfy(isID) } ?? true),
              (card.aaIndexVersion.map { $0.range(of: versionPattern, options: .regularExpression) != nil } ?? true),
              (card.aaScores.map { scores in
                  Set(scores.map { $0.model + "/" + $0.effort }).count == scores.count && scores.allSatisfy {
                      isID($0.model) && isID($0.effort)
                          && ($0.score.map { $0.isFinite && (0...100).contains($0) } ?? true)
                          && $0.version == card.aaIndexVersion
                          && URL(string: $0.source)?.scheme == "https"
                          && URL(string: $0.source)?.host == "artificialanalysis.ai"
                          && URL(string: $0.source)?.path.hasPrefix("/models/") == true
                  }
              } ?? true),
              !card.models.isEmpty,
              Set(card.models.map(\.id)).count == card.models.count,
              Set(card.fastPolicies.map(\.family)).count == card.fastPolicies.count,
              card.models.allSatisfy({ model in
                  isID(model.id) && isDate(model.verifiedOn) && model.verifiedOn <= card.revision
                      && [model.rate.input, model.rate.cachedInput, model.rate.output]
                          .allSatisfy { $0.isFinite && $0 > 0 }
                      && model.rate.cachedInput <= model.rate.input
              }),
              (card.ultrafastPolicies.map { policies in
                  Set(policies.map(\.model)).count == policies.count && policies.allSatisfy { policy in
                      isDate(policy.verifiedOn) && policy.verifiedOn <= card.revision
                          && policy.includedSubscription.isFinite && policy.includedSubscription >= 1
                          && card.models.contains { $0.id == policy.model }
                  }
              } ?? true),
              card.fastPolicies.allSatisfy({ policy in
                  isID(policy.family) && isDate(policy.verifiedOn) && policy.verifiedOn <= card.revision
                      && policy.includedSubscription.isFinite && policy.includedSubscription >= 1
                      && (policy.purchasedCredits.map { $0.isFinite && $0 >= 1 } ?? true)
                      && card.models.contains { $0.id == policy.family || $0.id.hasPrefix(policy.family + "-") }
              }) else {
            throw ValidationError.invalidRateCard
        }
        return card
    }

    func subscriptionCredits(for plan: String) -> Double? {
        if let multiplier = subscriptionMultipliers?[plan] {
            guard let plus = subscriptionEstimates?["plus"]?.credits else { return nil }
            let value = plus * multiplier
            return value.isFinite && value > 0 ? value : nil
        }
        return subscriptionEstimates?[plan]?.credits
    }

    /// Convert old independent Pro estimates into ratios, preserving the user's Plus value.
    func migratingSubscriptionEstimates() -> Self {
        var result = self
        if result.subscriptionMultipliers == nil {
            result.subscriptionMultipliers = Self.bundled?.subscriptionMultipliers
            if result.subscriptionEstimates?["plus"] == nil,
               let plus = Self.bundled?.subscriptionEstimates?["plus"] {
                if result.subscriptionEstimates == nil { result.subscriptionEstimates = [:] }
                result.subscriptionEstimates?["plus"] = plus
            }
        }
        for plan in (result.subscriptionMultipliers ?? [:]).keys {
            result.subscriptionEstimates?.removeValue(forKey: plan)
        }
        return result
    }

    /// Fill missing bundled prices and speed policies while preserving saved values.
    func addingMissingBundledPricing() -> Self {
        guard let bundled = Self.bundled else { return self }
        let modelIDs = Set(models.map(\.id))
        let fastFamilies = Set(fastPolicies.map(\.family))
        let ultrafastIDs = Set((ultrafastPolicies ?? []).map(\.model))
        let missingModels = bundled.models.filter { !modelIDs.contains($0.id) }
        let missingFast = bundled.fastPolicies.filter { !fastFamilies.contains($0.family) }
        let missingUltrafast = (bundled.ultrafastPolicies ?? []).filter { !ultrafastIDs.contains($0.model) }
        guard !missingModels.isEmpty || !missingFast.isEmpty || !missingUltrafast.isEmpty else { return self }
        var result = self
        result.models += missingModels
        result.fastPolicies += missingFast
        if !missingUltrafast.isEmpty {
            result.ultrafastPolicies = (ultrafastPolicies ?? []) + missingUltrafast
        }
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

    var creditModels: [CatalogModel] {
        let ordered = modelsByMaxScore
        let olderIDs = supersededModelIDs
        return ordered.filter { !olderIDs.contains($0.id) }
            + ordered.filter { olderIDs.contains($0.id) }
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
        return modelsByMaxScore.filter { !olderIDs.contains($0.id) }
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
        result.fastPolicies.removeAll { policy in
            !allowed.contains { $0 == policy.family || $0.hasPrefix(policy.family + "-") }
        }
        result.ultrafastPolicies?.removeAll { !allowed.contains($0.model) }
        return result
    }

    func rate(for model: String?) -> Rate? {
        guard let slug = Self.normalizedModel(model) else { return nil }
        // Only dated snapshots inherit prices; unknown variants stay unpriced.
        return models.first(where: { $0.id == slug })?.rate
            ?? models.first(where: { Self.isDatedSnapshot(slug, of: $0.id) })?.rate
    }

    func fastPolicy(for model: String?) -> FastPolicy? {
        guard let slug = Self.normalizedModel(model) else { return nil }
        // Preserve historical family matching, preferring the most specific entry.
        return fastPolicies.filter {
            slug == $0.family || slug.hasPrefix($0.family + "-")
        }.max { $0.family.count < $1.family.count }
    }

    func ultrafastPolicy(for model: String?) -> UltrafastPolicy? {
        guard let slug = Self.normalizedModel(model) else { return nil }
        return ultrafastPolicies?.first(where: { $0.model == slug })
            ?? ultrafastPolicies?.first(where: { Self.isDatedSnapshot(slug, of: $0.model) })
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

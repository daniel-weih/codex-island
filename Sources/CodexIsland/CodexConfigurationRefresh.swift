import Foundation

/// Parses the official documentation, never a model-generated price guess.
enum CodexConfigurationRefresh {
    static let pricingURL = URL(string: "https://learn.chatgpt.com/docs/pricing.md")!

    enum RefreshError: LocalizedError {
        case invalidSource, invalidCatalog, invalidAA
        var errorDescription: String? {
            switch self {
            case .invalidSource: return "官方费率页面格式变化或数据不完整，已保留上次配置。 / Official pricing could not be verified; previous configuration retained."
            case .invalidCatalog: return "Codex 模型目录不可用，已保留上次目录。 / Model catalog unavailable; previous catalog retained."
            case .invalidAA: return "AA 评分不可用，已保留上次数据。 / AA scores unavailable; previous data retained."
            }
        }
    }

    static func fetchPricing() async throws -> String {
        try await fetchPage(pricingURL)
    }

    static func fetchPage(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == url.host, http.url?.scheme == "https",
              data.count <= 8_000_000, let text = String(data: data, encoding: .utf8) else {
            throw RefreshError.invalidSource
        }
        return text
    }

    static func applyingPricing(_ text: String, to original: CodexCreditConfiguration,
                                now: Date = Date()) throws -> CodexCreditConfiguration {
        let date = ISO8601DateFormatter().string(from: now).prefix(10).description
        // Scope extraction to the table with explicit credit units and all three token columns.
        let tables = captures(#"(?is)<table\b[^>]*>(.*?)</table>"#, text).map { $0[0] }
        guard let table = tables.first(where: {
            $0.contains("Credits per 1M tokens") && $0.contains("Cached input tokens") && $0.contains("Output Tokens")
        }) else { throw RefreshError.invalidSource }
        var parsed: [CodexCreditConfiguration.Model] = []
        for row in captures(#"(?is)<tr\b[^>]*>(.*?)</tr>"#, table) {
            let cells = captures(#"(?is)<td\b[^>]*>(.*?)</td>"#, row[0]).map { stripTags($0[0]) }
            if cells.isEmpty { continue } // Header uses <th> cells.
            if cells.count == 1, row[0].range(
                of: #"(?i)<td\b[^>]*\scolspan\s*=\s*(?:"4"|'4'|4)(?=[\s>])"#, options: .regularExpression
            ) != nil { continue } // The pricing table embeds full-width notes.
            guard cells.count == 4 else { throw RefreshError.invalidSource }
            // Text model IDs have a direct documented display-name → slug mapping.
            // Image modality rows must not be flattened into text token rates.
            let name = cells[0].lowercased()
            guard !name.contains("("), !name.contains("image") else { continue }
            let id = name.replacingOccurrences(of: " ", with: "-")
            guard id.range(of: #"^[a-z0-9][a-z0-9.-]*$"#, options: .regularExpression) != nil else { continue }
            let amounts = cells.dropFirst().compactMap { cell -> Double? in
                guard cell.hasSuffix(" credits") else { return nil }
                return Double(cell.replacingOccurrences(of: " credits", with: "").replacingOccurrences(of: ",", with: ""))
            }
            guard amounts.count == 3, !parsed.contains(where: { $0.id == id }) else { throw RefreshError.invalidSource }
            parsed.append(.init(id: id, verifiedOn: date, rate: .init(input: amounts[0], cachedInput: amounts[1], output: amounts[2])))
        }
        guard !parsed.isEmpty else { throw RefreshError.invalidSource }
        let speedRates = try speedMultipliers(in: text, pricedModels: parsed.map(\.id))
        var result = original.retainingCodexModels()
        let allowed = Set(result.models.map(\.id) + (result.knownCodexModelIDs ?? []))
        let updatedModels = parsed.filter { allowed.contains($0.id) }
        guard !updatedModels.isEmpty else { throw RefreshError.invalidSource }
        let fastIDs = Set(result.fastModels.map(\.id))
        result.revision = max(original.revision, date)
        for model in updatedModels {
            if let index = result.models.firstIndex(where: { $0.id == model.id }) { result.models[index] = model }
            else { result.models.append(model) }
            // A price row alone does not establish that Fast exists for this model.
            if fastIDs.contains(model.id), let fast = speedRates.fast[model.id] {
                let policy = CodexCreditConfiguration.FastPolicy(family: model.id, verifiedOn: date,
                                                                 includedSubscription: fast.included, purchasedCredits: fast.purchased)
                if let index = result.fastPolicies.firstIndex(where: { $0.family == model.id }) { result.fastPolicies[index] = policy }
                else { result.fastPolicies.append(policy) }
            }
            if let ultrafast = speedRates.ultrafast[model.id] {
                let policy = CodexCreditConfiguration.UltrafastPolicy(model: model.id, verifiedOn: date,
                                                                      includedSubscription: ultrafast.included)
                var policies = result.ultrafastPolicies ?? []
                policies.removeAll { $0.model == model.id }
                policies.append(policy)
                result.ultrafastPolicies = policies
            }
        }
        // Retired models keep their dated historical reference rates. Project plan estimates
        // are deliberately preserved: the official page does not publish fixed plan balances.
        result.pricingUpdatedAt = now
        return try CodexCreditConfiguration.decode(JSONEncoder().encode(result))
    }

    private typealias SpeedRates = [String: (included: Double, purchased: Double?)]

    private static func speedMultipliers(in text: String, pricedModels: [String]) throws
        -> (fast: SpeedRates, ultrafast: SpeedRates) {
        // The two tables share column names. Match each speed label with its header.
        let headingPrefix = #"(?m)^\h*(?:#{1,6}\h+)?"#
        let headingSuffix = #"(?:\h+#+)?\h*"#
        func groupedHeader(for speed: String) -> Range<String.Index>? {
            let columns = #"\R\s*\|?\h*Model\h*\|\h*Included usage\h*\|\h*Credits / PAYG\h*\|?\h*\R"#
            return text.range(of: headingPrefix + speed + headingSuffix + columns, options: .regularExpression)
        }
        if let fast = groupedHeader(for: "Fast") {
            guard let ultrafast = groupedHeader(for: "Ultrafast") else { throw RefreshError.invalidSource }
            return (
                try parseSpeedRows(text[fast.upperBound...]),
                try parseSpeedRows(text[ultrafast.upperBound...], requiresPurchased: false)
            )
        }
        let legacyHeader = #"(?m)^\h*\|?\h*Speed mode\h*\|\h*Included subscription usage\h*\|\h*Purchased credits and Enterprise pay-as-you-go usage\h*\|?\h*\R"#
        let ultrafastHeading = headingPrefix + "Ultrafast" + headingSuffix + "$"
        guard let legacy = text.range(of: legacyHeader, options: .regularExpression),
              text.range(of: ultrafastHeading, options: .regularExpression) == nil else {
            throw RefreshError.invalidSource
        }
        return (try parseSpeedRows(text[legacy.upperBound...], legacyModels: pricedModels), [:])
    }

    private static func parseSpeedRows(
        _ table: Substring, legacyModels: [String]? = nil, requiresPurchased: Bool = true
    ) throws -> SpeedRates {
        let lines = table.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
        let body = lines.prefix { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("</")
            && !$0.hasPrefix("\\* ") && !$0.hasPrefix("* ") }
        // Outer pipes are optional on each line. Preserve empty internal cells for validation.
        func cells(in line: String) -> [String] {
            var row = line[...]
            if row.first == "|" { row = row.dropFirst() }
            if row.last == "|" { row = row.dropLast() }
            return row.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        func multiplier(_ cell: String) -> Double? {
            guard cell.hasSuffix("x"), let value = Double(cell.dropLast()), value.isFinite, value >= 1 else { return nil }
            return value
        }
        // A blank line ends a Markdown table. A speed row immediately after the gap
        // means the table was split and accepting its first part would retain stale rates.
        let remainder = lines.dropFirst(body.count)
        if remainder.first?.isEmpty == true, let nextLine = remainder.first(where: { !$0.isEmpty }) {
            let nextCells = cells(in: nextLine)
            if nextCells.count >= 2, multiplier(nextCells[1]) != nil { throw RefreshError.invalidSource }
        }

        let rows = body.map(cells(in:))
        guard let divider = rows.first, divider.count == 3,
              divider.allSatisfy({ $0.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil }) else {
            throw RefreshError.invalidSource
        }

        var rates: SpeedRates = [:]
        for cells in rows.dropFirst() {
            guard cells.count == 3 else { throw RefreshError.invalidSource }
            if legacyModels != nil && cells[0] != "Fast" { continue }
            // Ultrafast purchased-credit rates can depend on time or plan.
            // Local rollouts only support estimates of included usage.
            let purchased = requiresPurchased ? multiplier(cells[2]) : nil
            guard let included = multiplier(cells[1]), !requiresPurchased || purchased != nil else {
                throw RefreshError.invalidSource
            }
            let ids = legacyModels ?? cells[0]
                .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
                .components(separatedBy: "\n").map {
                    $0.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "-")
                }
            for id in ids {
                guard id.range(of: #"^[a-z0-9][a-z0-9.-]*$"#, options: .regularExpression) != nil,
                      rates[id] == nil else { throw RefreshError.invalidSource }
                rates[id] = (included, purchased)
            }
        }
        guard !rates.isEmpty else { throw RefreshError.invalidSource }
        return rates
    }

    static func validatedCatalog(_ models: [CodexCreditConfiguration.CatalogModel]) throws -> [CodexCreditConfiguration.CatalogModel] {
        guard !models.isEmpty, CodexCreditConfiguration.hasValidCatalogEntries(models) else { throw RefreshError.invalidCatalog }
        return models
    }

    static func listModels() async throws -> [CodexCreditConfiguration.CatalogModel] {
        let startedAt = Date()
        let client = CodexAppServerClient(clientName: "codex_island_catalog")
        defer { client.stop() }
        return try await withTaskCancellationHandler(operation: {
            try await client.start()
            var models: [CodexCreditConfiguration.CatalogModel] = []
            var cursor: String?
            var seen = Set<String>()
            repeat {
                var params: JSONObject = ["limit": 100, "includeHidden": false]
                if let cursor { params["cursor"] = cursor }
                let response = try await client.request(method: "model/list", params: params)
                guard let items = response.array("data") as? [JSONObject] else { throw RefreshError.invalidCatalog }
                for item in items where item.bool("hidden") != true {
                    guard let id = item.string("model") ?? item.string("id"),
                          let name = item.string("displayName") else { throw RefreshError.invalidCatalog }
                    if models.contains(where: { $0.id == id }) { continue }
                    models.append(.init(id: id, displayName: name,
                        reasoningEfforts: (item.array("supportedReasoningEfforts") as? [JSONObject] ?? []).compactMap { $0.string("reasoningEffort") },
                        serviceTiers: (item.array("serviceTiers") as? [JSONObject] ?? []).compactMap { $0.string("id") }))
                }
                cursor = response.string("nextCursor")
                if let cursor, !seen.insert(cursor).inserted { throw RefreshError.invalidCatalog }
                guard seen.count < 20 else { throw RefreshError.invalidCatalog }
            } while cursor != nil
            let reconciled = reconcileCatalog(models, cacheData: readModelCache(), newerThan: startedAt.addingTimeInterval(-300))
            return try validatedCatalog(reconciled)
        }, onCancel: { client.stop() })
    }

    static func readModelCache() -> Data? {
        let configuredHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .map { ($0 as NSString).expandingTildeInPath }
        let home = configuredHome.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        return try? Data(contentsOf: home.appendingPathComponent("models_cache.json"))
    }

    /// Some CLI catalogs include bundled fallback models. A newer remote catalog
    /// bounds picker availability; prices and historical usage never establish it.
    static func reconcileCatalog(_ models: [CodexCreditConfiguration.CatalogModel], cacheData: Data?,
                                 newerThan date: Date, now: Date = Date()) -> [CodexCreditConfiguration.CatalogModel] {
        struct Cache: Decodable {
            struct Model: Decodable { let slug: String; let visibility: String }
            let fetched_at: String
            let models: [Model]
        }
        guard let cacheData, let cache = try? JSONDecoder().decode(Cache.self, from: cacheData) else { return models }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fetchedAt = formatter.date(from: cache.fetched_at)
            ?? ISO8601DateFormatter().date(from: cache.fetched_at)
        guard let fetchedAt, fetchedAt >= date, fetchedAt <= now,
              !cache.models.isEmpty,
              cache.models.allSatisfy({ !$0.slug.isEmpty && ["list", "hide"].contains($0.visibility) }),
              Set(cache.models.map(\.slug)).count == cache.models.count else { return models }
        let visibleIDs = Set(cache.models.filter { $0.visibility == "list" }.map(\.slug))
        guard !visibleIDs.isEmpty else { return models }
        // Keep app-server metadata and auth filtering; never add cache-only models.
        return models.filter { visibleIDs.contains($0.id) }
    }

    static func captures(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (1..<match.numberOfRanges).map { ns.substring(with: match.range(at: $0)) }
        }
    }
    private static func stripTags(_ value: String) -> String {
        value.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

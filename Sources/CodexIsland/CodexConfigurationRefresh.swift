import Foundation

/// Parses the official documentation, never a model-generated price guess.
enum CodexConfigurationRefresh {
    static let openAIPricingURL = URL(string: "https://developers.openai.com/api/docs/pricing")!
    static let geminiPricingURL = URL(string: "https://aistudio.google.com/docs/pricing")!

    struct PricingPages {
        var openAI: String
        var gemini: String
    }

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

    static func fetchPricing() async throws -> PricingPages {
        async let openAI = fetchPage(openAIPricingURL.appendingPathExtension("md"))
        async let gemini = fetchPage(geminiPricingURL.appendingPathExtension("md"))
        return try await PricingPages(openAI: openAI, gemini: gemini)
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

    static func applyingPricing(_ pages: PricingPages, to original: CodexModelConfiguration,
                                now: Date = Date()) throws -> CodexModelConfiguration {
        let date = ISO8601DateFormatter().string(from: now).prefix(10).description
        var result = original.retainingCodexModels()
        let geminiIDs = Set(CodexModelConfiguration.antigravityModels.map(\.id))
        let openAIIDs = Set(result.models.map(\.id) + (result.knownCodexModelIDs ?? [])).subtracting(geminiIDs)
        var prices = try openAIPrices(pages.openAI, matching: openAIIDs)
        for id in geminiIDs {
            prices[id] = try geminiPrice(pages.gemini, modelID: id)
        }
        result.revision = max(original.revision, date)
        for (id, rate) in prices.sorted(by: { $0.key < $1.key }) {
            let model = CodexModelConfiguration.Model(id: id, verifiedOn: date, rate: rate)
            if let index = result.models.firstIndex(where: { $0.id == id }) { result.models[index] = model }
            else { result.models.append(model) }
        }
        // Retired models keep their historical reference rates.
        result.pricingUpdatedAt = now
        return try CodexModelConfiguration.decode(JSONEncoder().encode(result))
    }

    private static func openAIPrices(_ text: String, matching modelIDs: Set<String>) throws -> [String: CodexModelConfiguration.Rate] {
        // Standard has separate short/long columns for flagship models and one rate for older models.
        guard text.contains("Prices per 1M tokens."),
              let standard = captures(#"(?ms)^### Standard pricing data[ \t]*\R(.*?)(?=^#{1,3} |\z)"#, text).first?.first
        else { throw RefreshError.invalidSource }
        var prices: [String: CodexModelConfiguration.Rate] = [:]
        for table in captures(#"(?m)((?:^[ \t]*\|[^\r\n]*(?:\r?\n|\z))+)"#, standard) {
            let rows = table[0].split(whereSeparator: \.isNewline).map { line in
                line.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            }
            guard rows.count >= 3, let header = rows.first, header.first == "Model",
                  let input = header.firstIndex(of: "Short context input") ?? header.firstIndex(of: "Input"),
                  let output = header.firstIndex(of: "Short context output") ?? header.firstIndex(of: "Output"),
                  let cache = header.firstIndex(of: "Short context cached input") ?? header.firstIndex(of: "Cached input"),
                  rows[1].count == header.count, rows[1].allSatisfy({ $0 == "---" }) else {
                throw RefreshError.invalidSource
            }
            for cells in rows.dropFirst(2) {
                guard cells.count == header.count else { throw RefreshError.invalidSource }
                guard let id = cells[0].split(whereSeparator: \.isWhitespace).first.map(String.init),
                      modelIDs.contains(id) else { continue }
                let cachedInput = usdPrice(cells[cache])
                guard prices[id] == nil, let inputPrice = usdPrice(cells[input]),
                      let outputPrice = usdPrice(cells[output]),
                      cachedInput != nil || ["-", "—"].contains(cells[cache]) else { throw RefreshError.invalidSource }
                prices[id] = .init(input: inputPrice, cachedInput: cachedInput, output: outputPrice)
            }
        }
        guard !prices.isEmpty else { throw RefreshError.invalidSource }
        return prices
    }

    private static func geminiPrice(_ text: String, modelID: String) throws -> CodexModelConfiguration.Rate {
        let id = NSRegularExpression.escapedPattern(for: modelID)
        guard let section = captures(#"(?ms)^## [^\r\n]+\{% id="\#(id)" %\}[ \t]*\R(.*?)(?=^## |\z)"#, text).first?.first,
              let standard = captures(#"(?s)\{% tab title="Standard" %\}(.*?)\{% /tab %\}"#, section).first?.first,
              let table = captures(#"(?s)\{% table %\}(.*?)\{% /table %\}"#, standard).first?.first
        else { throw RefreshError.invalidSource }
        let rows = table.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .split(separator: "---")
            .map { row in row.filter { $0.hasPrefix("* ") }.map { String($0.dropFirst(2)) } }
        func paidPrice(_ label: String) -> Double? {
            let matches = rows.filter { $0.first == label }
            guard matches.count == 1, matches[0].count == 3 else { return nil }
            return usdPrice(matches[0][2])
        }
        guard rows.first == ["Feature", "Free Tier", "Paid Tier, per 1M tokens in USD"],
              let input = paidPrice("Input price"), let output = paidPrice("Output price (including thinking tokens)"),
              let cache = paidPrice("Context caching price") else { throw RefreshError.invalidSource }
        return .init(input: input, cachedInput: cache, output: output)
    }

    private static func usdPrice(_ value: String) -> Double? {
        guard value.range(of: #"^\$[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
        return Double(value.dropFirst())
    }

    static func validatedCatalog(_ models: [CodexModelConfiguration.CatalogModel]) throws -> [CodexModelConfiguration.CatalogModel] {
        guard !models.isEmpty, CodexModelConfiguration.hasValidCatalogEntries(models) else { throw RefreshError.invalidCatalog }
        return models
    }

    static func listModels() async throws -> [CodexModelConfiguration.CatalogModel] {
        let startedAt = Date()
        let client = CodexAppServerClient(clientName: "codex_island_catalog")
        defer { client.stop() }
        return try await withTaskCancellationHandler(operation: {
            try await client.start()
            var models: [CodexModelConfiguration.CatalogModel] = []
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
    static func reconcileCatalog(_ models: [CodexModelConfiguration.CatalogModel], cacheData: Data?,
                                 newerThan date: Date, now: Date = Date()) -> [CodexModelConfiguration.CatalogModel] {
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
}

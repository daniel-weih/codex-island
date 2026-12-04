import Foundation

@main
struct ConfigurationChecks {
    @MainActor
    static func main() async {
        do { try await runChecks() }
        catch {
            let label = CommandLine.arguments.contains("--live") ? "Live configuration check failed: " : "Configuration check failed: "
            FileHandle.standardError.write(Data((label + error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func runChecks() async throws {
        let navigation = IslandNavigation()
        navigation.toggleModelInformation()
        precondition(navigation.page == .modelInformation)
        navigation.toggleModelInformation()
        precondition(navigation.page == .dashboard)
        navigation.navigate(to: .islandSettings)
        navigation.toggleModelInformation()
        navigation.back()
        precondition(navigation.page == .islandSettings)
        navigation.toggleModelInformation()
        navigation.reset()
        navigation.toggleModelInformation()
        navigation.back()
        precondition(navigation.page == .dashboard)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        var base = try CodexModelConfiguration.decode(Data(contentsOf: root.appendingPathComponent("Sources/CodexIsland/Resources/ModelTokenPrices.json")))
        base.catalog = [
            .init(id: "gpt-6.1-sol", displayName: "GPT-6.1 Sol", reasoningEfforts: ["high"], serviceTiers: ["priority"]),
            .init(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra", reasoningEfforts: ["high"], serviceTiers: []),
            .init(id: "gpt-fixture", displayName: "GPT-Fixture", reasoningEfforts: ["high"], serviceTiers: ["fast"])
        ]
        let fixture = CodexConfigurationRefresh.PricingPages(
            openAI: try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/pricing.md"), encoding: .utf8),
            gemini: try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/gemini-pricing.md"), encoding: .utf8)
        )
        let aaFixture = try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/aa.html"), encoding: .utf8)
        let aaSource = URL(string: "https://artificialanalysis.ai/models/releases/gpt-6-1-sol")!
        let aaScores = try CodexArtificialAnalysis.parseScores(aaFixture, modelID: "gpt-6.1-sol", source: aaSource)
        precondition(aaScores.map(\.effort) == ["low", "medium", "high", "xhigh", "max"])
        precondition(aaScores.first?.score == 34.8029244314559 && aaScores.last?.score == 54.6087338138148)
        precondition(aaScores.allSatisfy { $0.version == "v5.0.1" })
        let fixtureSnapshot = CodexArtificialAnalysis.Snapshot(version: "v5.0.1", scores: aaScores)
        let currentFixture = try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/aa-current.html"), encoding: .utf8)
        let fixtures = base.catalog!
        func fetchSample(_ index: String, pages: [String: String]) async throws -> CodexArtificialAnalysis.Snapshot {
            try await CodexArtificialAnalysis.fetchScores(fixtures) { url in
                if url == CodexArtificialAnalysis.modelsURL { return index }
                guard let page = pages[url.path] else { throw URLError(.timedOut) }
                return page
            }
        }
        let solPath = "/models/gpt-6-1-sol"
        let oldSample = try await fetchSample(aaFixture, pages: [solPath: aaFixture])
        precondition(oldSample.issues.isEmpty && oldSample.scores.map(\.score) == aaScores.map(\.score))
        let newSample = try await fetchSample(currentFixture, pages: [solPath: currentFixture])
        precondition(newSample.version == "v5.0.2" && newSample.scores.map(\.score) == [54.6592388643199])
        let neonPath = "/models/gemini-4-neon"
        let neonPage = currentFixture.replacingOccurrences(of: "gpt-6-1-sol", with: "gemini-4-neon")
            .replacingOccurrences(of: "GPT-6.1 Sol", with: "Gemini 4 Neon")
            .replacingOccurrences(of: "openai", with: "google")
            .replacingOccurrences(of: "Max", with: "Xhigh")
            .replacingOccurrences(of: "max", with: "xhigh")
            .replacingOccurrences(of: "54.6592388643199", with: "42.125")
        let sameNameWrongProvider = neonPage.replacingOccurrences(of: "google", with: "openai")
            .replacingOccurrences(of: "42.125", with: "81")
        let mixedProviders = try await fetchSample(
            currentFixture + neonPage + sameNameWrongProvider,
            pages: [solPath: currentFixture, neonPath: neonPage + sameNameWrongProvider]
        )
        precondition(mixedProviders.issues.isEmpty && mixedProviders.version == newSample.version)
        let googleScores = mixedProviders.scores.filter { $0.model == "gemini-4-neon" }
        precondition(googleScores.count == 1 && googleScores.first?.effort == "xhigh" && googleScores.first?.score == 42.125)
        precondition(mixedProviders.scores.filter { $0.model == "gpt-6.1-sol" } == newSample.scores)
        let nextPage = currentFixture.replacingOccurrences(of: "v5.0.2", with: "v5.0.10")
        let retiredDefinition = nextPage.replacingOccurrences(of: "false", with: "true")
        let activeIndex = try await fetchSample(currentFixture + retiredDefinition, pages: [solPath: currentFixture + retiredDefinition])
        precondition(activeIndex.version == newSample.version && activeIndex.scores == newSample.scores)
        let terraPage = currentFixture.replacingOccurrences(of: "gpt-6-1-sol", with: "gpt-6-1-terra")
            .replacingOccurrences(of: "GPT-6.1 Sol", with: "GPT-6.1 Terra")
        let twoReleases = nextPage + terraPage
        let mixed = try await fetchSample(twoReleases, pages: [solPath: nextPage, "/models/gpt-6-1-terra": terraPage])
        precondition(mixed.version == "v5.0.10" && mixed.scores.map(\.model) == ["gpt-6.1-sol"])
        precondition(mixed.issues.map(\.model) == ["gpt-6.1-terra"] && mixed.issues[0].versionMismatch)
        let partial = try await fetchSample(twoReleases, pages: [solPath: nextPage])
        precondition(partial.version == mixed.version && partial.scores == mixed.scores && partial.issues.count == 1)
        let ambiguous = try await fetchSample(twoReleases, pages: [solPath: nextPage + currentFixture])
        precondition(ambiguous.version == mixed.version && ambiguous.scores.isEmpty && ambiguous.issues.count == 2)
        let noValues = try await fetchSample(currentFixture, pages: [solPath: currentFixture.replacingOccurrences(of: "54.6592388643199", with: "null")])
        precondition(noValues.version == "v5.0.2" && noValues.scores.count == 1 && noValues.scores[0].score == nil && noValues.issues.isEmpty)
        let terraPath = "/models/gpt-6-1-terra"
        let sameIndex = currentFixture + terraPage
        let full = try await fetchSample(sameIndex, pages: [solPath: currentFixture, terraPath: terraPage])
        let solNull = currentFixture.replacingOccurrences(of: "54.6592388643199", with: "null")
        let terraTimeout = try await fetchSample(sameIndex, pages: [solPath: solNull])
        let allTimedOut = try await fetchSample(sameIndex, pages: [:])
        let splitVersions = try await fetchSample(sameIndex, pages: [solPath: currentFixture,
            terraPath: terraPage.replacingOccurrences(of: "v5.0.2", with: "v5.0.10")])
        let unlisted = currentFixture.replacingOccurrences(of: "GPT-6.1 Sol", with: "Example Model")
            .replacingOccurrences(of: "gpt-6-1-sol", with: "example-model")
        let noCoverage = try await fetchSample(unlisted, pages: [:])
        precondition(noCoverage.scores.isEmpty && noCoverage.issues.isEmpty)
        let otherCreator = try await fetchSample(currentFixture.replacingOccurrences(of: "openai", with: "example-creator"), pages: [:])
        precondition(otherCreator.scores.isEmpty && otherCreator.issues.isEmpty)
        try noCoverage.requireComplete()
        try noValues.requireComplete()
        for incomplete in [terraTimeout, allTimedOut, splitVersions, ambiguous] {
            do { try incomplete.requireComplete(); fatalError("Incomplete AA check reported success") }
            catch {}
        }
        let brokenRelease = currentFixture.replacingOccurrences(of: "releaseDate", with: "unknownField")
        for brokenIndex in [brokenRelease, brokenRelease + terraPage] {
            do {
                _ = try await fetchSample(brokenIndex, pages: [terraPath: terraPage])
                fatalError("Unreadable AA directory accepted")
            } catch {}
        }
        do {
            _ = try await fetchSample(currentFixture.replacingOccurrences(of: "v5.0.2", with: "unknown"), pages: [solPath: nextPage])
            fatalError("Unconfirmed index version accepted")
        } catch {}
        for invalid in ["<html>Unavailable</html>", aaFixture.replacingOccurrences(of: "34.8029244314559", with: "-1"),
                        aaFixture.replacingOccurrences(of: "34.8029244314559", with: "true"),
                        aaFixture.replacingOccurrences(of: "v5.0.1", with: "unknown"),
                        aaFixture.replacingOccurrences(of: "GPT-6.1 Sol", with: "GPT-6 Sol")] {
            do { _ = try CodexArtificialAnalysis.parseScores(invalid, modelID: "gpt-6.1-sol", source: aaSource); fatalError("Invalid AA page accepted") }
            catch {}
        }
        let unscored = try CodexArtificialAnalysis.parseScores(aaFixture.replacingOccurrences(of: "34.8029244314559", with: "null"), modelID: "gpt-6.1-sol", source: aaSource)
        precondition(unscored.first?.score == nil)
        let nonReasoning = try CodexArtificialAnalysis.parseScores(aaFixture.replacingOccurrences(of: "(Low)", with: "(Non-reasoning)"), modelID: "gpt-6.1-sol", source: aaSource)
        precondition(nonReasoning.first?.effort == "none" && nonReasoning.first?.score == aaScores.first?.score)
        var mixedCache = base
        mixedCache.aaScores = aaScores + mixed.scores
        let legacyCache = try CodexModelConfiguration.decode(JSONEncoder().encode(mixedCache))
        precondition(legacyCache.aaIndexVersion == mixed.version && legacyCache.aaScores == mixed.scores)
        mixedCache.aaIndexVersion = mixed.version
        do {
            _ = try CodexModelConfiguration.decode(JSONEncoder().encode(mixedCache))
            fatalError("Mismatched score versions accepted")
        } catch {}
        var aaTable = base
        let googleIDs = ["gemini-4-neon", "gemini-4-carbon", "gemini-4-hydrogen"]
        let googlePriceOrder = ["gemini-4-carbon", "gemini-4-neon", "gemini-4-hydrogen"]
        aaTable.catalog = ["gpt-6.9-sol", "gpt-6.10-sol", "gpt-6-terra", "gpt-6-luna"].map {
            .init(id: $0, displayName: $0, reasoningEfforts: ["low", "high"], serviceTiers: [])
        }
        precondition(Set(aaTable.aaModels.map(\.id)) == Set(["gpt-6.10-sol", "gpt-6-terra", "gpt-6-luna"] + googleIDs))
        func score(_ model: String, _ effort: String, _ value: Double?) -> CodexModelConfiguration.AAScore {
            .init(model: model, effort: effort, score: value, version: "v5.0.1", source: aaSource.absoluteString)
        }
        aaTable.aaScores = [score("gpt-6.9-sol", "max", 95), score("gpt-6.10-sol", "max", nil),
                            score("gpt-6.10-sol", "high", 90), score("gpt-6-terra", "max", 50),
                            score("gpt-6-luna", "max", 55)]
        precondition(aaTable.aaModels.map(\.id) == ["gpt-6-luna", "gpt-6-terra", "gpt-6.10-sol"] + googleIDs)
        aaTable.aaScores = [score("gpt-6-terra", "max", 50), score("gpt-6-luna", "max", 50)]
        precondition(aaTable.aaModels.map(\.id) == ["gpt-6-terra", "gpt-6-luna", "gpt-6.10-sol"] + googleIDs)
        aaTable.catalog! += ["gpt-5-sol", "gpt-5-terra", "gpt-5-luna"].map {
            .init(id: $0, displayName: $0, reasoningEfforts: ["max"], serviceTiers: [])
        }
        aaTable.aaScores! += [score("gpt-6.9-sol", "high", 99), score("gpt-5-sol", "max", 60),
                              score("gpt-5-terra", "max", 90), score("gpt-5-luna", "max", 60)]
        precondition(aaTable.pricingModels.map(\.id) == [
            "gpt-6-terra", "gpt-6-luna", "gpt-6.10-sol",
            "gpt-5-terra", "gpt-5-sol", "gpt-5-luna", "gpt-6.9-sol"
        ] + googlePriceOrder)
        let now = ISO8601DateFormatter().date(from: "2026-11-02T08:00:00Z")!
        let cacheData = Data(#"{"fetched_at":"2026-11-02T08:00:00.000Z","models":[{"slug":"gpt-6.1-sol","visibility":"list"},{"slug":"gpt-hidden","visibility":"hide"},{"slug":"gpt-cache-only","visibility":"list"}]}"#.utf8)
        var staleCatalog = base
        staleCatalog.catalog! += [
            .init(id: "gpt-5.5", displayName: "GPT-5.5", reasoningEfforts: ["high"], serviceTiers: ["priority"]),
            .init(id: "gpt-hidden", displayName: "Hidden", reasoningEfforts: ["high"], serviceTiers: ["priority"])
        ]
        staleCatalog.aaScores = [score("gpt-5.5", "high", 99), score("gpt-6.1-sol", "high", 50)]
        staleCatalog.catalogUpdatedAt = now.addingTimeInterval(-60)
        let reconciled = CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: cacheData,
            newerThan: staleCatalog.catalogUpdatedAt!, now: now)
        precondition(reconciled == [base.catalog![0]])
        for unusableCache in [nil, Data("{}".utf8), Data(#"{"fetched_at":"2026-11-02T08:00:00Z","models":[]}"#.utf8)] as [Data?] {
            precondition(CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: unusableCache,
                newerThan: .distantPast, now: now) == staleCatalog.catalog)
        }
        precondition(CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: cacheData,
            newerThan: now.addingTimeInterval(1), now: now) == staleCatalog.catalog)
        precondition(CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: cacheData,
            newerThan: .distantPast, now: now.addingTimeInterval(-1)) == staleCatalog.catalog)
        let updated = try CodexConfigurationRefresh.applyingPricing(fixture, to: base, now: now)
        precondition(updated.rate(for: "gpt-6.1-terra")?.cachedInput == 0.05)
        precondition(updated.rate(for: "gpt-unlisted-fixture") == nil)
        precondition(updated.rate(for: "gpt-5.4-mini") == .init(input: 0.75, cachedInput: 0.075, output: 4.50))
        precondition(updated.rate(for: "gemini-4-neon") == .init(input: 3, cachedInput: 0.15, output: 15))
        precondition(updated.rate(for: "gemini-4-carbon") == .init(input: 4, cachedInput: 0.20, output: 20))
        precondition(updated.rate(for: "gemini-4-hydrogen") == .init(input: 1.50, cachedInput: 0.075, output: 7.50))
        var repricedGemini = fixture
        repricedGemini.gemini = fixture.gemini.replacingOccurrences(of: "$7.50", with: "$25.00")
        let repriced = try CodexConfigurationRefresh.applyingPricing(repricedGemini, to: updated, now: now)
        precondition(repriced.pricingModels.suffix(3).map(\.id) == ["gemini-4-hydrogen", "gemini-4-carbon", "gemini-4-neon"])
        precondition(updated.fastModels.map(\.id) == ["gpt-6.1-sol", "gpt-fixture"])
        let groupedNow = ISO8601DateFormatter().date(from: "2026-11-19T08:00:00Z")!
        var newCatalog = base
        newCatalog.catalog! += ["gpt-6.2-astra", "gpt-6.2-sol"].map {
            .init(id: $0, displayName: $0, reasoningEfforts: ["max"], serviceTiers: ["priority"])
        }
        let standardUpdate = try CodexConfigurationRefresh.applyingPricing(fixture, to: newCatalog, now: groupedNow)
        precondition(standardUpdate.rate(for: "gpt-6.2-astra") == .init(input: 8, cachedInput: 0.40, output: 40))
        precondition(standardUpdate.rate(for: "gpt-6.2-sol") == .init(input: 2, cachedInput: 0.10, output: 10))
        var missingTokenRateCell = fixture
        missingTokenRateCell.openAI = fixture.openAI.replacingOccurrences(of: "| $0.40 | $16.00", with: "| $16.00")
        var futurePages = fixture
        futurePages.openAI = fixture.openAI.replacingOccurrences(of: "gpt-unlisted-fixture", with: "gpt-fixture")
        let future = try CodexConfigurationRefresh.applyingPricing(futurePages, to: base, now: now)
        precondition(future.rate(for: "gpt-fixture") == .init(input: 4, cachedInput: nil, output: 20))
        var retired = future
        retired.catalog = []
        retired = retired.retainingCodexModels()
        precondition(retired.rate(for: "gpt-fixture")?.input == 4 && retired.fastModels.isEmpty)
        precondition(updated.rate(for: "gpt-5.3-codex") == base.rate(for: "gpt-5.3-codex"))
        let invalidOpenAIPages = ["<html>Sign in</html>",
                                 fixture.openAI.replacingOccurrences(of: "$8.00", with: "-$8.00"),
                                 fixture.openAI.replacingOccurrences(of: "Prices per 1M tokens.", with: "Credits per 1M tokens.")]
        let missingGeminiCache = fixture.gemini.replacingOccurrences(of: "* $0.075", with: "* Unknown")
        let invalidPages = invalidOpenAIPages.map { CodexConfigurationRefresh.PricingPages(openAI: $0, gemini: fixture.gemini) }
            + [missingTokenRateCell, .init(openAI: fixture.openAI, gemini: missingGeminiCache)]
        for invalid in invalidPages {
            do {
                _ = try CodexConfigurationRefresh.applyingPricing(invalid, to: base)
                fatalError("Invalid source accepted")
            } catch {}
        }
        // Previously saved speed fields are ignored without discarding rates or AA scores.
        var legacy = base
        legacy.aaScores = aaScores
        legacy.aaUpdatedAt = now
        var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
        legacyJSON["fastSpeeds"] = [["family": "gpt-5.6", "multiplier": 1.5]]
        legacyJSON["speedUpdatedAt"] = now.timeIntervalSinceReferenceDate
        let compatible = try CodexModelConfiguration.decode(JSONSerialization.data(withJSONObject: legacyJSON))
        precondition(compatible.aaScores == aaScores && compatible.rate(for: "gpt-6.1-sol") == base.rate(for: "gpt-6.1-sol"))
        let resaved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(compatible)) as! [String: Any]
        precondition(resaved["fastSpeeds"] == nil && resaved["speedUpdatedAt"] == nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("island-configuration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("config.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The old credit cache must migrate without ever displaying credits as dollars.
        var oldCredits = legacyJSON
        oldCredits["schemaVersion"] = 1
        oldCredits["unit"] = "credits_per_million_tokens"
        oldCredits["sources"] = ["https://learn.chatgpt.com/docs/pricing"]
        oldCredits["models"] = [["id": "gpt-6.1-sol", "verifiedOn": "2026-11-02",
                                 "rate": ["input": 50, "cachedInput": 2.5, "output": 250]]]
        oldCredits["updateIntervalDays"] = 13
        oldCredits["pricingUpdatedAt"] = now.timeIntervalSinceReferenceDate
        oldCredits["catalogUpdatedAt"] = now.timeIntervalSinceReferenceDate
        let legacyPricesFile = folder.appendingPathComponent("old-credits.json")
        try JSONSerialization.data(withJSONObject: oldCredits).write(to: legacyPricesFile)
        let migratedPrices = CodexConfigurationService(fileURL: legacyPricesFile, readModelCache: { nil }, clock: { now })
        precondition(migratedPrices.configuration?.rate(for: "gpt-6.1-sol")?.input == 2)
        precondition(migratedPrices.configuration?.rate(for: "gemini-4-hydrogen")?.cachedInput == 0.075)
        precondition(migratedPrices.configuration?.catalog == base.catalog && migratedPrices.configuration?.aaScores == aaScores)
        precondition(migratedPrices.nextUpdate == now.addingTimeInterval(13 * 86400))
        migratedPrices.start()
        migratedPrices.stop()
        let savedMigration = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyPricesFile)) as? [String: Any]
        precondition(savedMigration?["unit"] as? String == "usd_per_million_tokens")
        precondition(savedMigration?["pricingUpdatedAt"] == nil)

        var oldPricing = newCatalog
        oldPricing.models.removeAll { $0.id.hasPrefix("gpt-6.2-") }
        oldPricing.pricingUpdatedAt = groupedNow
        oldPricing.catalogUpdatedAt = groupedNow
        oldPricing.aaUpdatedAt = groupedNow
        let upgradeFile = folder.appendingPathComponent("old-pricing.json")
        try JSONEncoder().encode(oldPricing).write(to: upgradeFile)
        let upgraded = CodexConfigurationService(fileURL: upgradeFile, readModelCache: { nil }, clock: { groupedNow })
        precondition(upgraded.configuration?.rate(for: "gpt-6.2-sol")?.input == 2)
        upgraded.start()
        upgraded.stop()
        var equalCountUpgrade = try CodexModelConfiguration.decode(Data(contentsOf: upgradeFile))
        let lunaRate = equalCountUpgrade.rate(for: "gpt-6-luna")!
        equalCountUpgrade.models.removeAll { $0.id == "gpt-6-luna" }
        equalCountUpgrade.models.append(.init(id: "gpt-unlisted-fixture", verifiedOn: "2026-11-19", rate: lunaRate))
        try JSONEncoder().encode(equalCountUpgrade).write(to: upgradeFile)
        let equalCountService = CodexConfigurationService(fileURL: upgradeFile, readModelCache: { nil }, clock: { groupedNow })
        equalCountService.start()
        equalCountService.stop()
        let equalCountSaved = try CodexModelConfiguration.decode(Data(contentsOf: upgradeFile))
        precondition(equalCountSaved.models.count == equalCountUpgrade.models.count)
        precondition(equalCountSaved.rate(for: "gpt-6-luna") == lunaRate)
        precondition(equalCountSaved.rate(for: "gpt-unlisted-fixture") == nil)

        let aaFile = folder.appendingPathComponent("aa-refresh.json")
        var nextAA: Result<CodexArtificialAnalysis.Snapshot, Error> = .success(full)
        var syncTime = now
        let partialService = CodexConfigurationService(fileURL: aaFile, fetchPricing: { fixture },
            listModels: { fixtures }, fetchAA: { _ in try nextAA.get() }, readModelCache: { nil }, clock: { syncTime })
        func refreshAA(_ result: Result<CodexArtificialAnalysis.Snapshot, Error>) async throws -> CodexModelConfiguration {
            syncTime.addTimeInterval(60)
            nextAA = result
            partialService.updateNow()
            try await wait(partialService)
            return try CodexModelConfiguration.decode(Data(contentsOf: aaFile))
        }
        let fullCache = try await refreshAA(.success(full))
        let hybrid = try await refreshAA(.success(terraTimeout))
        precondition(hybrid.aaScores == noValues.scores + full.scores.filter { $0.model == "gpt-6.1-terra" })
        precondition(hybrid.aaUpdatedAt == syncTime && fullCache.aaUpdatedAt != hybrid.aaUpdatedAt)
        precondition(partialService.aaOnlyIssue == .incomplete && partialService.error?.contains("gpt-6.1-terra") == true)
        for failure: Result<CodexArtificialAnalysis.Snapshot, Error> in [.success(allTimedOut), .failure(URLError(.timedOut))] {
            let retained = try await refreshAA(failure)
            precondition(partialService.aaOnlyIssue == .retained && retained.aaUpdatedAt == hybrid.aaUpdatedAt)
            precondition(retained.aaScores == hybrid.aaScores && retained.pricingUpdatedAt == syncTime)
        }
        let partialCache = try await refreshAA(.success(partial))
        precondition(partialCache.aaIndexVersion == partial.version && partialCache.aaScores == partial.scores)
        for conflict in [splitVersions, noCoverage] {
            let retained = try await refreshAA(.success(conflict))
            precondition(partialService.aaOnlyIssue == .retained && retained.aaIndexVersion == partial.version)
            precondition(retained.aaScores == partial.scores && retained.aaUpdatedAt == partialCache.aaUpdatedAt)
        }
        let confirmedRollback = try await refreshAA(.success(full))
        precondition(partialService.error == nil && confirmedRollback.aaIndexVersion == full.version && confirmedRollback.aaScores == full.scores)
        let notCovered = try await refreshAA(.success(noCoverage))
        precondition(partialService.error == nil && notCovered.aaScores == [] && notCovered.aaUpdatedAt == syncTime)
        let nullScores = try await refreshAA(.success(noValues))
        precondition(partialService.error == nil && nullScores.aaScores == noValues.scores && nullScores.aaUpdatedAt == syncTime)
        _ = try await refreshAA(.failure(URLError(.timedOut)))
        precondition(partialService.aaOnlyIssue == .retained)
        try FileManager.default.moveItem(at: aaFile, to: folder.appendingPathComponent("saved-aa-refresh.json"))
        try FileManager.default.createDirectory(at: aaFile, withIntermediateDirectories: false)
        partialService.setIntervalDays(14)
        precondition(partialService.intervalDays == 7 && partialService.error != nil && partialService.aaOnlyIssue == nil)
        partialService.stop()
        let migratedFile = folder.appendingPathComponent("stale-catalog.json")
        try JSONEncoder().encode(staleCatalog).write(to: migratedFile)
        let migratedCatalog = CodexConfigurationService(fileURL: migratedFile,
            fetchPricing: { fixture }, listModels: { reconciled }, fetchAA: { _ in throw CodexConfigurationRefresh.RefreshError.invalidAA },
            readModelCache: { cacheData }, clock: { now })
        precondition(migratedCatalog.configuration?.pricingModels.map(\.id) == ["gpt-6.1-sol"] + googlePriceOrder)
        precondition(migratedCatalog.configuration?.aaModels.map(\.id) == ["gpt-6.1-sol"] + googleIDs)
        precondition(migratedCatalog.configuration?.fastModels.map(\.id) == ["gpt-6.1-sol"])
        precondition(migratedCatalog.configuration?.rate(for: "gpt-5.5") == base.rate(for: "gpt-5.5"))
        migratedCatalog.start()
        try await wait(migratedCatalog)
        migratedCatalog.stop()
        let migratedReadback = try CodexModelConfiguration.decode(Data(contentsOf: migratedFile))
        precondition(migratedReadback.catalog == reconciled && migratedReadback.aaScores == staleCatalog.aaScores)
        precondition(migratedReadback.rate(for: "gpt-5.5") == base.rate(for: "gpt-5.5"))
        let catalog = [CodexModelConfiguration.CatalogModel(id: "gpt-fixture", displayName: "Fixture", reasoningEfforts: ["high"], serviceTiers: ["fast"])]
        let disjoint = CodexConfigurationRefresh.reconcileCatalog(catalog, cacheData: cacheData,
            newerThan: now.addingTimeInterval(-60), now: now)
        precondition(disjoint.isEmpty)
        var lastCatalog = nullScores
        lastCatalog.catalog = catalog
        lastCatalog.catalogUpdatedAt = now.addingTimeInterval(-60)
        let catalogFile = folder.appendingPathComponent("last-catalog.json")
        try JSONEncoder().encode(lastCatalog).write(to: catalogFile)
        let restartWithDisjointCache = CodexConfigurationService(fileURL: catalogFile, readModelCache: { cacheData }, clock: { now })
        precondition(restartWithDisjointCache.configuration?.catalog == catalog)
        let invalidModel = CodexModelConfiguration.CatalogModel(id: "bad id", displayName: "Invalid", reasoningEfforts: [], serviceTiers: [])
        for invalid in [disjoint, catalog + catalog, [invalidModel]] {
            try JSONEncoder().encode(nullScores).write(to: catalogFile)
            syncTime.addTimeInterval(60)
            let invalidCatalog = CodexConfigurationService(fileURL: catalogFile, fetchPricing: { fixture },
                listModels: { invalid }, fetchAA: { models in
                    precondition(models == nullScores.catalog)
                    return full
                }, readModelCache: { nil }, clock: { syncTime })
            invalidCatalog.updateNow()
            try await wait(invalidCatalog)
            let readback = try CodexModelConfiguration.decode(Data(contentsOf: catalogFile))
            precondition(readback.catalog == nullScores.catalog && readback.catalogUpdatedAt == nullScores.catalogUpdatedAt)
            precondition(readback.pricingUpdatedAt == syncTime && readback.aaUpdatedAt == syncTime && readback.aaScores == full.scores)
            precondition(invalidCatalog.error == CodexConfigurationRefresh.RefreshError.invalidCatalog.localizedDescription)
            precondition(invalidCatalog.aaOnlyIssue == nil && readback.refreshIntervalStartedAt == nullScores.refreshIntervalStartedAt)
        }
        var requests = 0
        var failPricing = false
        var failAA = false
        var pricingPage = fixture
        var currentTime = now
        let service = CodexConfigurationService(fileURL: file, initialConfiguration: base,
            fetchPricing: {
                requests += 1
                if failPricing { throw CodexConfigurationRefresh.RefreshError.invalidSource }
                return pricingPage
            },
            listModels: { catalog }, fetchAA: { _ in if failAA { throw CodexConfigurationRefresh.RefreshError.invalidAA }; return fixtureSnapshot }, clock: { currentTime })
        precondition(service.intervalDays == 7 && service.nextUpdate == nil)
        service.start()
        try await wait(service)
        precondition(requests == 1 && service.error == nil)
        let persisted = try CodexModelConfiguration.decode(Data(contentsOf: file))
        precondition(persisted.aaScores == aaScores && persisted.aaUpdatedAt == now)
        precondition(persisted.catalog == catalog && persisted.catalogUpdatedAt == now && persisted.pricingUpdatedAt == now)
        precondition(service.nextUpdate == now.addingTimeInterval(7 * 86400))
        service.checkIfDue()
        precondition(!service.isRefreshing)
        currentTime = now.addingTimeInterval(2 * 86400)
        failPricing = true
        failAA = true
        service.setIntervalDays(1)
        try await wait(service)
        precondition(requests == 2 && service.error != nil)
        precondition(service.configuration?.aaScores == aaScores && service.configuration?.aaUpdatedAt == now)
        precondition(service.configuration?.pricingUpdatedAt == now && service.configuration?.catalogUpdatedAt == currentTime)
        precondition(service.configuration?.rate(for: "gpt-6.1-sol") == persisted.rate(for: "gpt-6.1-sol"))
        service.checkIfDue()
        precondition(!service.isRefreshing, "A due attempt starts the configured interval even on failure")
        failPricing = false
        failAA = false
        pricingPage = missingTokenRateCell
        service.updateNow()
        try await wait(service)
        precondition(requests == 3 && service.error == CodexConfigurationRefresh.RefreshError.invalidSource.localizedDescription)
        let afterInvalidTable = try CodexModelConfiguration.decode(Data(contentsOf: file))
        precondition(afterInvalidTable.pricingUpdatedAt == persisted.pricingUpdatedAt)
        precondition(afterInvalidTable.models == persisted.models)
        precondition(service.nextUpdate == currentTime.addingTimeInterval(86400))
        service.stop()
        let earlyRefreshFile = folder.appendingPathComponent("early-refresh.json")
        var scheduleClock = now.addingTimeInterval(60)
        var scheduledPage = missingTokenRateCell
        var scheduledRequests = 0
        var legacySchedule = persisted
        legacySchedule.refreshIntervalStartedAt = nil
        func scheduledService() -> CodexConfigurationService {
            CodexConfigurationService(fileURL: earlyRefreshFile, initialConfiguration: legacySchedule,
                fetchPricing: { scheduledRequests += 1; return scheduledPage }, listModels: { catalog },
                fetchAA: { _ in fixtureSnapshot }, readModelCache: { nil }, clock: { scheduleClock })
        }
        let earlyRefresh = scheduledService()
        earlyRefresh.updateNow()
        try await wait(earlyRefresh)
        precondition(scheduledRequests == 1 && earlyRefresh.error != nil)
        let afterPartialPricing = try CodexModelConfiguration.decode(Data(contentsOf: earlyRefreshFile))
        precondition(afterPartialPricing.models == persisted.models && afterPartialPricing.pricingUpdatedAt == now)
        precondition(earlyRefresh.nextUpdate == now.addingTimeInterval(7 * 86400))
        earlyRefresh.stop()
        scheduleClock.addTimeInterval(3600)
        let resumed = scheduledService()
        resumed.start()
        precondition(!resumed.isRefreshing && scheduledRequests == 1 && resumed.nextUpdate == earlyRefresh.nextUpdate)
        resumed.setIntervalDays(14)
        let due = now.addingTimeInterval(14 * 86400)
        precondition(resumed.nextUpdate == due)
        scheduleClock = due.addingTimeInterval(-1)
        resumed.checkIfDue()
        precondition(!resumed.isRefreshing && scheduledRequests == 1)
        scheduledPage = fixture
        scheduleClock = due
        resumed.checkIfDue()
        try await wait(resumed)
        precondition(scheduledRequests == 2 && resumed.error == nil && resumed.configuration?.pricingUpdatedAt == due)
        scheduleClock.addTimeInterval(60)
        resumed.updateNow()
        try await wait(resumed)
        precondition(scheduledRequests == 3 && resumed.nextUpdate == scheduleClock.addingTimeInterval(14 * 86400))
        resumed.stop()

        let offlineFile = folder.appendingPathComponent("first-run-offline.json")
        var offlineClock = now
        var offlineRequests = 0
        func offlineService() -> CodexConfigurationService {
            CodexConfigurationService(fileURL: offlineFile, initialConfiguration: base,
                fetchPricing: { offlineRequests += 1; throw URLError(.notConnectedToInternet) },
                listModels: { throw URLError(.notConnectedToInternet) }, fetchAA: { _ in throw URLError(.notConnectedToInternet) },
                readModelCache: { nil }, clock: { offlineClock })
        }
        let firstOffline = offlineService()
        firstOffline.start()
        try await wait(firstOffline)
        let offlineCard = try CodexModelConfiguration.decode(Data(contentsOf: offlineFile))
        precondition(offlineCard.refreshIntervalStartedAt == now)
        precondition(offlineCard.pricingUpdatedAt == nil && offlineCard.catalogUpdatedAt == nil && offlineCard.aaUpdatedAt == nil)
        for delay in [60.0, 3600.0] {
            offlineClock = now.addingTimeInterval(delay)
            firstOffline.checkIfDue()
            precondition(!firstOffline.isRefreshing && offlineRequests == 1)
        }
        firstOffline.stop()
        let offlineReload = offlineService()
        offlineReload.start()
        precondition(!offlineReload.isRefreshing && offlineReload.nextUpdate == now.addingTimeInterval(7 * 86400))
        offlineClock = now.addingTimeInterval(7 * 86400)
        offlineReload.checkIfDue()
        try await wait(offlineReload)
        precondition(offlineRequests == 2 && offlineReload.nextUpdate == offlineClock.addingTimeInterval(7 * 86400))
        offlineReload.stop()
        let restored = CodexConfigurationService(fileURL: file, initialConfiguration: base, readModelCache: { nil })
        precondition(restored.intervalDays == 1 && restored.configuration?.catalog == catalog)
        restored.stop()
        // Load an otherwise current configuration with legacy estimate keys.
        var legacyEstimates = persisted.retainingCodexModels()
        legacyEstimates.updateIntervalDays = 14
        var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyEstimates)) as! [String: Any]
        oldJSON["subscriptionEstimates"] = ["plus": ["credits": 3456, "basis": "User estimate"]]
        oldJSON["subscriptionMultipliers"] = ["pro": 20]
        oldJSON["fastPolicies"] = [["family": "gpt-6.1-sol", "includedSubscription": 2.5]]
        oldJSON["ultrafastPolicies"] = [["model": "gpt-6.2-sol", "includedSubscription": 6]]
        try JSONSerialization.data(withJSONObject: oldJSON).write(to: file)
        let migrated = CodexConfigurationService(fileURL: file, initialConfiguration: base,
                                                  readModelCache: { nil }, clock: { currentTime })
        migrated.start()
        precondition(!migrated.isRefreshing)
        migrated.stop()
        let migratedData = try Data(contentsOf: file)
        let cleaned = try CodexModelConfiguration.decode(migratedData)
        let cleanedJSON = try JSONSerialization.jsonObject(with: migratedData) as! [String: Any]
        precondition(["subscriptionEstimates", "subscriptionMultipliers", "fastPolicies", "ultrafastPolicies"]
            .allSatisfy { cleanedJSON[$0] == nil })
        precondition(cleaned.updateIntervalDays == 14 && cleaned.models == persisted.models
            && cleaned.catalog == persisted.catalog && cleaned.aaScores == persisted.aaScores)
        precondition(cleaned.refreshIntervalStartedAt == persisted.refreshIntervalStartedAt
            && cleaned.pricingUpdatedAt == persisted.pricingUpdatedAt)

        // An update-interval edit persists even while a network refresh is suspended.
        let editFile = folder.appendingPathComponent("editable.json")
        var fetchContinuation: CheckedContinuation<CodexConfigurationRefresh.PricingPages, Error>?
        let editing = CodexConfigurationService(fileURL: editFile, initialConfiguration: base,
            fetchPricing: { try await withCheckedThrowingContinuation { fetchContinuation = $0 } },
            listModels: { catalog }, fetchAA: { _ in fixtureSnapshot }, clock: { now })
        editing.updateNow()
        for _ in 0..<1000 {
            if fetchContinuation != nil { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        guard let fetchContinuation else { fatalError("Refresh did not start") }
        let duringFetch = try CodexModelConfiguration.decode(Data(contentsOf: editFile))
        precondition(duringFetch.refreshIntervalStartedAt == now && duringFetch.pricingUpdatedAt == nil)
        editing.setIntervalDays(14)
        fetchContinuation.resume(returning: fixture)
        try await wait(editing)
        precondition(editing.intervalDays == 14)
        let editedRestart = CodexConfigurationService(fileURL: editFile, initialConfiguration: base, readModelCache: { nil })
        precondition(editedRestart.intervalDays == 14 && editedRestart.nextUpdate == now.addingTimeInterval(14 * 86400))
        editing.stop()
        editedRestart.stop()

        try Data("invalid".utf8).write(to: file)
        let corrupt = CodexConfigurationService(fileURL: file, initialConfiguration: base, readModelCache: { nil })
        precondition(corrupt.error != nil && corrupt.configuration?.revision == base.revision)
        // A failed settings write preserves the previous interval and file.
        let blocked = CodexConfigurationService(fileURL: file.appendingPathComponent("child.json"), initialConfiguration: base,
                                                fetchPricing: { fixture }, listModels: { catalog }, fetchAA: { _ in fixtureSnapshot }, clock: { now })
        blocked.setIntervalDays(12)
        precondition(blocked.error != nil && blocked.intervalDays == (base.updateIntervalDays ?? 7))
        blocked.updateNow()
        try await wait(blocked)
        precondition(blocked.error != nil && blocked.configuration?.pricingUpdatedAt == nil)
        blocked.checkIfDue()
        precondition(!blocked.isRefreshing && blocked.nextUpdate == now.addingTimeInterval(7 * 86400))
        let untouched = try String(contentsOf: file, encoding: .utf8)
        precondition(untouched == "invalid")
        let checkAllSources = CommandLine.arguments.contains("--live")
        if CommandLine.arguments.contains("--live-catalog") {
            let models = try await CodexConfigurationRefresh.listModels()
            let local = CodexConfigurationService()
            var configuration = local.configuration!
            configuration.catalog = models
            guard Set(configuration.pricingModels.map(\.id)) == Set(models.map(\.id) + googleIDs) else {
                throw CodexConfigurationRefresh.RefreshError.invalidCatalog
            }
            print("Live selectable catalog: " + models.map(\.id).joined(separator: ", "))
            print("Migrated local catalog: " + (local.configuration?.catalog ?? []).map(\.id).joined(separator: ", "))
            if !checkAllSources, let index = CommandLine.arguments.firstIndex(of: "--output"),
               CommandLine.arguments.indices.contains(index + 1) {
                try JSONEncoder().encode(configuration).write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]), options: .atomic)
            }
        }
        if checkAllSources {
            try await checkLive(base)
        }
        print("Configuration checks passed")
    }

    private static func checkLive(_ base: CodexModelConfiguration) async throws {
        let text = try await CodexConfigurationRefresh.fetchPricing()
        let models = try await CodexConfigurationRefresh.listModels()
        var liveBase = base
        liveBase.catalog = models
        let pricing = try CodexConfigurationRefresh.applyingPricing(text, to: liveBase)
        let snapshot = try await CodexArtificialAnalysis.fetchScores(models)
        print("Live AA index " + snapshot.version + ", issues: " + String(snapshot.issues.count))
        try snapshot.requireComplete()
        let live = try snapshot.applying(to: pricing, at: Date())
        print("Live AA: \(snapshot.scores.count) effort scores")
        for model in models + CodexModelConfiguration.antigravityModels {
            let entries = snapshot.scores.filter { $0.model == model.id }
            print(model.id + ": " + entries.map { $0.effort + "=" + ($0.score.map { String(format: "%.1f", $0) } ?? "nil") }.joined(separator: ", "))
        }
        guard live.fastModels.allSatisfy({ models.contains($0) && $0.supportsFast }) else {
            throw CodexConfigurationRefresh.RefreshError.invalidCatalog
        }
        if let outputIndex = CommandLine.arguments.firstIndex(of: "--output"), CommandLine.arguments.indices.contains(outputIndex + 1) {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(live).write(to: URL(fileURLWithPath: CommandLine.arguments[outputIndex + 1]), options: .atomic)
        }
        print("Visible Fast models: " + live.fastModels.map(\.id).joined(separator: ", "))
        print("Live official pricing: \(live.models.count) rates; local Codex catalog: \(models.count) models; no inference calls")
    }
    @MainActor static func wait(_ service: CodexConfigurationService) async throws {
        for _ in 0..<1000 {
            if !service.isRefreshing { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        fatalError("Update timeout")
    }
}

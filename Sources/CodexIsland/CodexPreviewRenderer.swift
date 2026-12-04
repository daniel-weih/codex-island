import AppKit
import SwiftUI

@MainActor
enum CodexPreviewRenderer {
    static func render(to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let previewResetExpirations = [14, 21, 28, 35, 42].map { days in
            Date().addingTimeInterval(TimeInterval(days * 24 * 60 * 60))
        }
        let previewAvatarData = ProcessInfo.processInfo.environment[
            "CODEX_ISLAND_PREVIEW_AVATAR_PATH"
        ].flatMap { path in
            try? Data(contentsOf: URL(fileURLWithPath: path))
        } ?? defaultPreviewAvatarData()

        let snapshot = CodexSnapshot(
            connection: .connected,
            account: AccountSummary(authType: "chatgpt", planType: "pro", requiresOpenAIAuth: true),
            rateLimit: RateLimitBucket(
                id: "codex",
                name: "Codex",
                planType: "pro",
                primary: RateLimitWindow(
                    usedPercent: 90,
                    windowDurationMinutes: 10_080,
                    resetsAt: Date().addingTimeInterval(3 * 24 * 60 * 60)
                ),
                secondary: nil,
                reachedType: nil
            ),
            resetCredits: ResetCreditSummary(
                availableCount: 5,
                earliestExpiration: previewResetExpirations.first,
                expirationDates: previewResetExpirations
            ),
            usage: UsageSummary(
                lifetimeTokens: 8_435_323_666,
                peakDailyTokens: 338_060_020,
                longestRunningTurnSeconds: 10_022,
                currentStreakDays: 156,
                longestStreakDays: 156,
                dailyUsageBuckets: previewDailyUsageBuckets()
            ),
            profileIdentity: ProfileIdentitySummary(
                displayName: "Daniel",
                avatarData: previewAvatarData
            ),
            recentThreads: [
                ThreadSummary(
                    id: "preview-1",
                    title: "Create hatch pet",
                    status: "notLoaded",
                    clientSource: .app,
                    model: "gpt-5.6-sol",
                    reasoningEffort: "ultra",
                    serviceTier: "default",
                    serviceTierSource: .recorded,
                    tokenUsage: ThreadTokenUsage(
                        inputTokens: 2_929_630,
                        cachedInputTokens: 2_806_528,
                        outputTokens: 19_878,
                        reasoningOutputTokens: 2_428,
                        totalTokens: 2_949_508,
                        contextTokensUsed: 94_000,
                        contextWindowTokens: 258_400
                    ),
                    executionState: .idle,
                    cwd: nil,
                    rolloutPath: nil,
                    updatedAt: Date()
                ),
                ThreadSummary(
                    id: "preview-2",
                    title: "修复 OpenClaw OAuth 授权失败",
                    status: "notLoaded",
                    clientSource: .tui,
                    model: "gpt-5.5",
                    reasoningEffort: "high",
                    serviceTier: "priority",
                    serviceTierSource: .runtimeLog,
                    tokenUsage: ThreadTokenUsage(
                        inputTokens: 152_424_863,
                        cachedInputTokens: 145_716_480,
                        outputTokens: 502_748,
                        reasoningOutputTokens: 240_625,
                        totalTokens: 152_927_611,
                        contextTokensUsed: 188_432,
                        contextWindowTokens: 258_400
                    ),
                    executionState: .running,
                    cwd: nil,
                    rolloutPath: nil,
                    updatedAt: Date().addingTimeInterval(-4 * 60)
                ),
                ThreadSummary(
                    id: "preview-3",
                    title: "微调本地模型的计算能力",
                    status: "notLoaded",
                    clientSource: .app,
                    model: "o3",
                    reasoningEffort: "medium",
                    serviceTier: nil,
                    serviceTierSource: nil,
                    tokenUsage: ThreadTokenUsage(
                        inputTokens: 235_151,
                        cachedInputTokens: 202_752,
                        outputTokens: 6_625,
                        reasoningOutputTokens: 4_288,
                        totalTokens: 241_776,
                        contextTokensUsed: 18_600,
                        contextWindowTokens: 200_000
                    ),
                    executionState: .interrupted,
                    cwd: nil,
                    rolloutPath: nil,
                    updatedAt: Date().addingTimeInterval(-18 * 60)
                ),
                ThreadSummary(
                    id: "preview-4",
                    title: "升级本地 OpenClaw",
                    status: "notLoaded",
                    clientSource: .tui,
                    model: "gpt-5.6-sol",
                    reasoningEffort: "high",
                    serviceTier: "priority",
                    serviceTierSource: .recorded,
                    tokenUsage: ThreadTokenUsage(
                        inputTokens: 30_870_277,
                        cachedInputTokens: 30_249_472,
                        outputTokens: 131_261,
                        reasoningOutputTokens: 36_596,
                        totalTokens: 31_001_538,
                        contextTokensUsed: 231_000,
                        contextWindowTokens: 258_400
                    ),
                    executionState: .failed,
                    cwd: nil,
                    rolloutPath: nil,
                    updatedAt: Date().addingTimeInterval(-31 * 60)
                ),
                ThreadSummary(
                    id: "preview-5",
                    title: "分析 Codex 会话文件",
                    status: "notLoaded",
                    clientSource: nil,
                    model: "gpt-5.5",
                    reasoningEffort: "medium",
                    serviceTier: "default",
                    serviceTierSource: .recorded,
                    tokenUsage: nil,
                    executionState: .unknown,
                    cwd: nil,
                    rolloutPath: nil,
                    updatedAt: Date().addingTimeInterval(-47 * 60)
                )
            ],
            todayThreadTokens: 84_350_271,
            hourlyThreadTokens: previewHourlyUsageBuckets(),
            dailyThreadTokens: previewDailyUsageBuckets(),
            hasRunningSession: true,
            activeModel: ModelSummary(
                id: "gpt-5.6-sol",
                displayName: "GPT-5.6 Sol",
                isDefault: true
            ),
            lastUpdated: Date(),
            warning: nil
        )

        let agySession = AgyActivity.Session(id: "preview-agy", conversationID: nil, model: "gemini-4-neon-medium")
        let agyDays = CodexUsageTimeline.lastDaysIncludingToday(
            from: snapshot.usage.dailyUsageBuckets, todayTokens: snapshot.todayThreadTokens
        ).enumerated().map { index, day in
            AgyUsageInterval(start: day.startDate, counts: .init(input: day.tokens / 5, cacheRead: Int64(index % 5) * 100_000))
        }
        let agyLocalUsage = AgyLocalUsage(
            today: agyDays.last.map {
                .init(start: CodexUsageTimeline.calendar().startOfDay(for: .now), counts: $0.counts)
            },
            history: AgyUsageHistory(
                daily: agyDays,
                hourly: snapshot.hourlyThreadTokens.map { hour in
                    .init(start: hour.hourStart, counts: .init(input: hour.tokens / 5))
                }
            ),
            sessions: [agySession.id: .init(title: "Prepare release notes", model: agySession.model,
                                           counts: .init(input: 260_000, output: 58_000, cacheRead: 820_000),
                                           updatedAt: Date().addingTimeInterval(-60),
                                           contextWindow: .init(used: 495_000, capacity: 512_000))]
        )

        let compactURL = directory.appendingPathComponent("x-island-compact.png")
        let compactConsumingURL = directory.appendingPathComponent(
            "x-island-compact-token-consuming.png"
        )
        let compactBoundaryURL = directory.appendingPathComponent(
            "x-island-compact-token-boundary.png"
        )
        let compactConsuming1xURL = directory.appendingPathComponent(
            "x-island-compact-token-consuming-1x.png"
        )
        let expandedURL = directory.appendingPathComponent("x-island-expanded.png")
        let expandedHourlyURL = directory.appendingPathComponent(
            "x-island-expanded-hourly.png"
        )
        let expandedTsinghuaURL = directory.appendingPathComponent(
            "x-island-expanded-tsinghua.png"
        )
        let companyThemePreviews: [(theme: IslandColorTheme, url: URL)] = [
            (.meituan, directory.appendingPathComponent("x-island-expanded-meituan.png")),
            (.bytedance, directory.appendingPathComponent("x-island-expanded-bytedance.png")),
            (.alibaba, directory.appendingPathComponent("x-island-expanded-alibaba.png")),
            (.tencent, directory.appendingPathComponent("x-island-expanded-tencent.png"))
        ]
        let settingsURL = directory.appendingPathComponent(
            "x-island-expanded-settings.png"
        )
        let expandedEnglishURL = directory.appendingPathComponent(
            "x-island-expanded-english.png"
        )
        let settingsEnglishURL = directory.appendingPathComponent(
            "x-island-expanded-settings-english.png"
        )
        let settingsDisplayMenuURL = directory.appendingPathComponent(
            "x-island-expanded-settings-display-menu.png"
        )
        let settingsDisplayMenuEnglishURL = directory.appendingPathComponent(
            "x-island-expanded-settings-display-menu-english.png"
        )
        let resetHoverEnglishURL = directory.appendingPathComponent(
            "x-island-expanded-reset-hover-english.png"
        )
        let headerQuitHoverURL = directory.appendingPathComponent(
            "x-island-expanded-header-quit-hover.png"
        )
        let headerIslandSettingsHoverURL = directory.appendingPathComponent(
            "x-island-expanded-header-island-settings-hover.png"
        )
        let headerScreenshotHoverURL = directory.appendingPathComponent(
            "x-island-expanded-header-screenshot-hover.png"
        )
        let headerModelInformationHoverURL = directory.appendingPathComponent(
            "x-island-expanded-header-model-information-hover.png"
        )
        let hoverTopURL = directory.appendingPathComponent(
            "x-island-expanded-token-hover-top.png"
        )
        let hoverTopEnglishURL = directory.appendingPathComponent(
            "x-island-expanded-token-hover-top-english.png"
        )
        let hoverBottomURL = directory.appendingPathComponent(
            "x-island-expanded-token-hover-bottom.png"
        )
        let contextHoverURL = directory.appendingPathComponent(
            "x-island-expanded-context-hover.png"
        )
        let contextHoverEnglishURL = directory.appendingPathComponent(
            "x-island-expanded-context-hover-english.png"
        )
        let resetHoverURL = directory.appendingPathComponent(
            "x-island-expanded-reset-hover.png"
        )
        var outputURLs = [
            compactURL,
            compactConsumingURL,
            compactBoundaryURL,
            compactConsuming1xURL,
            expandedURL,
            expandedHourlyURL,
            expandedTsinghuaURL,
            settingsURL,
            expandedEnglishURL,
            settingsEnglishURL,
            settingsDisplayMenuURL,
            settingsDisplayMenuEnglishURL,
            resetHoverEnglishURL,
            headerIslandSettingsHoverURL,
            headerScreenshotHoverURL,
            headerModelInformationHoverURL,
            headerQuitHoverURL,
            hoverTopURL,
            hoverTopEnglishURL,
            hoverBottomURL,
            contextHoverURL,
            contextHoverEnglishURL,
            resetHoverURL,
        ]
        outputURLs.append(contentsOf: companyThemePreviews.map(\.url))
        var englishSnapshot = snapshot
        let englishThreadTitles = [
            "Create hatch pet",
            "Fix OpenClaw OAuth authentication",
            "Improve local model arithmetic",
            "Upgrade local OpenClaw",
            "Analyze Codex session files"
        ]
        englishSnapshot.recentThreads = zip(
            snapshot.recentThreads,
            englishThreadTitles
        ).map { thread, title in
            var localizedThread = thread
            localizedThread.title = title
            return localizedThread
        }
        let geometry = IslandDisplayGeometry(
            hasNotch: true,
            notchWidth: 185,
            topRegionHeight: 32
        )
        let expandedSize = CGSize(
            width: IslandLayout.expandedWidth,
            height: IslandLayout.expandedBodyHeight(for: .dashboard, isActivityChartExpanded: true) + geometry.topRegionHeight
        )
        var idleSnapshot = snapshot
        idleSnapshot.hasRunningSession = false
        idleSnapshot.recentThreads.removeAll { $0.executionState == .running }
        try render(
            snapshot: idleSnapshot,
            displayGeometry: geometry,
            expanded: false,
            size: CGSize(
                width: IslandLayout.compactWidth(forNotchWidth: 185),
                height: IslandLayout.compactHeight(forTopRegionHeight: 32)
            ),
            to: compactURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: false,
            initialTokenConsumptionPhase: 0.46,
            size: CGSize(
                width: IslandLayout.compactWidth(forNotchWidth: 185),
                height: IslandLayout.compactHeight(forTopRegionHeight: 32)
            ),
            to: compactConsumingURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: false,
            initialTokenConsumptionPhase: 0.46,
            size: CGSize(
                width: IslandLayout.compactWidth(forNotchWidth: 185),
                height: IslandLayout.compactHeight(forTopRegionHeight: 32)
            ),
            scale: 1,
            to: compactConsuming1xURL
        )
        var compactBoundarySnapshot = snapshot
        compactBoundarySnapshot.todayThreadTokens = 9_999_999
        try render(
            snapshot: compactBoundarySnapshot,
            displayGeometry: geometry,
            expanded: false,
            initialTokenConsumptionPhase: 0.46,
            size: CGSize(
                width: IslandLayout.compactWidth(forNotchWidth: 185),
                height: IslandLayout.compactHeight(forTopRegionHeight: 32)
            ),
            to: compactBoundaryURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            previewAgyLocalUsage: agyLocalUsage,
            previewAgySessions: [agySession],
            size: expandedSize,
            to: expandedURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialTokenChartRange: .hours48,
            previewAgyLocalUsage: agyLocalUsage,
            size: expandedSize,
            to: expandedHourlyURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            previewColorTheme: .tsinghua,
            size: expandedSize,
            to: expandedTsinghuaURL
        )
        for preview in companyThemePreviews {
            try render(
                snapshot: snapshot,
                displayGeometry: geometry,
                expanded: true,
                previewColorTheme: preview.theme,
                size: expandedSize,
                to: preview.url
            )
        }
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialIslandSettingsPresented: true,
            size: expandedSize,
            to: settingsURL
        )
        try render(
            snapshot: englishSnapshot,
            displayGeometry: geometry,
            expanded: true,
            previewLanguagePreference: .english,
            previewAgyLocalUsage: agyLocalUsage,
            previewAgySessions: [agySession],
            size: expandedSize,
            to: expandedEnglishURL
        )
        try render(
            snapshot: englishSnapshot,
            displayGeometry: geometry,
            expanded: true,
            initialIslandSettingsPresented: true,
            previewLanguagePreference: .english,
            size: expandedSize,
            to: settingsEnglishURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialIslandSettingsPresented: true,
            previewDisplayPickerPresentation: true,
            size: expandedSize,
            to: settingsDisplayMenuURL
        )
        try render(
            snapshot: englishSnapshot,
            displayGeometry: geometry,
            expanded: true,
            initialIslandSettingsPresented: true,
            previewDisplayPickerPresentation: true,
            previewLanguagePreference: .english,
            size: expandedSize,
            to: settingsDisplayMenuEnglishURL
        )
        for theme in IslandColorTheme.allCases {
            for language in [IslandLanguagePreference.chinese, .english] {
                for enabled in [false, true] {
                    for menuPresented in [false, true] {
                        let suffix = "\(language.rawValue)-\(theme.rawValue)-\(enabled ? "on" : "off")"
                            + (menuPresented ? "-display-menu" : "")
                        let url = directory.appendingPathComponent("x-island-settings-theme-\(suffix).png")
                        try render(
                            snapshot: language == .english ? englishSnapshot : snapshot,
                            displayGeometry: geometry,
                            expanded: true,
                            initialIslandSettingsPresented: true,
                            previewDisplayPickerPresentation: menuPresented,
                            previewLanguagePreference: language,
                            previewColorTheme: theme,
                            previewSettingsEnabled: enabled,
                            size: expandedSize,
                            to: url
                        )
                        outputURLs.append(url)
                    }
                }
            }
        }
        try render(
            snapshot: englishSnapshot,
            displayGeometry: geometry,
            expanded: true,
            initialResetSummaryHover: true,
            previewLanguagePreference: .english,
            size: expandedSize,
            to: resetHoverEnglishURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredHeaderAction: .islandSettings,
            previewLanguagePreference: .chinese,
            size: expandedSize,
            to: headerIslandSettingsHoverURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredHeaderAction: .screenshot,
            previewLanguagePreference: .chinese,
            size: expandedSize,
            to: headerScreenshotHoverURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredHeaderAction: .modelInformation,
            previewLanguagePreference: .chinese,
            initialPage: .islandSettings,
            size: expandedSize,
            to: headerModelInformationHoverURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredHeaderAction: .quit,
            previewLanguagePreference: .chinese,
            size: expandedSize,
            to: headerQuitHoverURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredContextThreadID: "preview-2",
            size: expandedSize,
            to: contextHoverURL
        )
        try render(
            snapshot: englishSnapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredContextThreadID: "preview-2",
            previewLanguagePreference: .english,
            size: expandedSize,
            to: contextHoverEnglishURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredTokenThreadID: "preview-2",
            size: expandedSize,
            to: hoverTopURL
        )
        try render(
            snapshot: englishSnapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredTokenThreadID: "preview-2",
            previewLanguagePreference: .english,
            size: expandedSize,
            to: hoverTopEnglishURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialHoveredTokenThreadID: "preview-3",
            size: expandedSize,
            to: hoverBottomURL
        )
        try render(
            snapshot: snapshot,
            displayGeometry: geometry,
            expanded: true,
            initialResetSummaryHover: true,
            previewLanguagePreference: .chinese,
            size: expandedSize,
            to: resetHoverURL
        )

        func renderMatrixPreview(
            named fileName: String,
            snapshot previewSnapshot: CodexSnapshot,
            geometry previewGeometry: IslandDisplayGeometry = geometry,
            expanded: Bool = true,
            width: CGFloat = IslandLayout.expandedWidth,
            height: CGFloat? = nil,
            scale: CGFloat = 2,
            initialHoveredTokenThreadID: String? = nil,
            initialHoveredContextThreadID: String? = nil,
            initialResetSummaryHover: Bool = false,
            initialIslandSettingsPresented: Bool = false,
            previewLanguagePreference: IslandLanguagePreference? = nil,
            previewColorTheme: IslandColorTheme = .ocean,
            activityChartExpanded: Bool = true,
            initialTokenChartRange: TokenChartRange = .days30,
            previewAgyLocalUsage: AgyLocalUsage? = nil,
            previewAgySessions: [AgyActivity.Session] = []
        ) throws {
            let url = directory.appendingPathComponent(fileName)
            let defaultHeight = expanded
                ? IslandLayout.expandedBodyHeight(
                    for: initialIslandSettingsPresented ? .islandSettings : .dashboard,
                    isActivityChartExpanded: activityChartExpanded
                )
                    + IslandLayout.expandedHeaderHeight(
                        forTopRegionHeight: previewGeometry.topRegionHeight
                    )
                : IslandLayout.compactHeight(
                    forTopRegionHeight: previewGeometry.topRegionHeight
                )
            try render(
                snapshot: previewSnapshot,
                displayGeometry: previewGeometry,
                expanded: expanded,
                initialHoveredTokenThreadID: initialHoveredTokenThreadID,
                initialHoveredContextThreadID: initialHoveredContextThreadID,
                initialResetSummaryHover: initialResetSummaryHover,
                initialIslandSettingsPresented: initialIslandSettingsPresented,
                initialTokenChartRange: initialTokenChartRange,
                previewLanguagePreference: previewLanguagePreference,
                previewColorTheme: previewColorTheme,
                activityChartExpanded: activityChartExpanded,
                previewAgyLocalUsage: previewAgyLocalUsage,
                previewAgySessions: previewAgySessions,
                size: CGSize(width: width, height: height ?? defaultHeight),
                scale: scale,
                to: url
            )
            outputURLs.append(url)
        }

        func snapshotWithThreadCount(_ count: Int) -> CodexSnapshot {
            var previewSnapshot = snapshot
            previewSnapshot.recentThreads = Array(snapshot.recentThreads.prefix(count))
            previewSnapshot.hasRunningSession = previewSnapshot.recentThreads.contains {
                $0.executionState == .running
            }
            return previewSnapshot
        }

        let noNotchGeometry = IslandDisplayGeometry(
            hasNotch: false,
            notchWidth: 0,
            topRegionHeight: 31
        )
        try renderMatrixPreview(
            named: "matrix-expanded-no-notch-threads-5-scale-2x.png",
            snapshot: snapshot,
            geometry: noNotchGeometry
        )
        try renderMatrixPreview(
            named: "matrix-compact-no-notch-scale-2x.png",
            snapshot: snapshot,
            geometry: noNotchGeometry,
            expanded: false,
            width: IslandLayout.compactFallbackWidth
        )

        for threadCount in [0, 1, 4, 5] {
            try renderMatrixPreview(
                named: "matrix-expanded-notch-threads-\(threadCount)-scale-2x.png",
                snapshot: snapshotWithThreadCount(threadCount)
            )
        }

        var noResetSnapshot = snapshot
        noResetSnapshot.resetCredits = nil
        try renderMatrixPreview(
            named: "matrix-expanded-notch-reset-none-scale-2x.png",
            snapshot: noResetSnapshot
        )

        var exhaustedQuotaSnapshot = snapshot
        exhaustedQuotaSnapshot.rateLimit?.primary?.usedPercent = 100
        try renderMatrixPreview(
            named: "matrix-expanded-quota-exhausted.png",
            snapshot: exhaustedQuotaSnapshot,
            previewLanguagePreference: .english
        )

        var extremeContextSnapshot = snapshot
        extremeContextSnapshot.recentThreads[0].tokenUsage?.contextTokensUsed = Int64.max
        extremeContextSnapshot.recentThreads[0].tokenUsage?.contextWindowTokens = 1
        try renderMatrixPreview(
            named: "matrix-expanded-context-overflow.png",
            snapshot: extremeContextSnapshot,
            initialHoveredContextThreadID: extremeContextSnapshot.recentThreads[0].id
        )

        var lightReasoningSnapshot = snapshot
        lightReasoningSnapshot.recentThreads[0].reasoningEffort = "low"
        try renderMatrixPreview(
            named: "matrix-expanded-notch-reasoning-light-scale-2x.png",
            snapshot: lightReasoningSnapshot
        )

        var maxReasoningSnapshot = snapshot
        for index in maxReasoningSnapshot.recentThreads.indices {
            maxReasoningSnapshot.recentThreads[index].reasoningEffort = "max"
        }
        try renderMatrixPreview(
            named: "matrix-expanded-notch-reasoning-max-scale-2x.png",
            snapshot: maxReasoningSnapshot
        )

        var longIdentitySnapshot = snapshot
        longIdentitySnapshot.profileIdentity.displayName =
            "x-island · Visual Design Review"
        longIdentitySnapshot.account.planType = "enterprise_cbp_automation"
        longIdentitySnapshot.rateLimit?.planType = "enterprise_cbp_automation"
        try renderMatrixPreview(
            named: "matrix-expanded-notch-long-nickname-plan-scale-2x.png",
            snapshot: longIdentitySnapshot
        )

        try renderMatrixPreview(
            named: "matrix-expanded-notch-narrow-460pt-scale-2x.png",
            snapshot: snapshot,
            width: 460
        )
        try renderMatrixPreview(
            named: "matrix-expanded-notch-narrow-380pt-scale-2x.png",
            snapshot: snapshot,
            width: 380
        )

        var manyResetsSnapshot = snapshot
        manyResetsSnapshot.resetCredits = ResetCreditSummary(
            availableCount: 20,
            earliestExpiration: Date().addingTimeInterval(24 * 60 * 60),
            expirationDates: (1 ... 20).map { day in
                Date().addingTimeInterval(TimeInterval(day * 24 * 60 * 60))
            }
        )
        try renderMatrixPreview(
            named: "matrix-expanded-notch-reset-20-hover-scale-2x.png",
            snapshot: manyResetsSnapshot,
            initialResetSummaryHover: true
        )

        var hugeTokenSnapshot = snapshot
        hugeTokenSnapshot.todayThreadTokens = 1_234_567_890_123
        hugeTokenSnapshot.usage.lifetimeTokens = 9_876_543_210_987_654
        try renderMatrixPreview(
            named: "matrix-expanded-notch-token-units-large-scale-2x.png",
            snapshot: hugeTokenSnapshot
        )
        try renderMatrixPreview(
            named: "matrix-compact-notch-token-units-large-scale-2x.png",
            snapshot: hugeTokenSnapshot,
            expanded: false,
            width: IslandLayout.compactWidth(forNotchWidth: geometry.notchWidth)
        )

        var largeSessionTokenSnapshot = englishSnapshot
        largeSessionTokenSnapshot.recentThreads[1].tokenUsage = ThreadTokenUsage(
            inputTokens: 1_433_505_694,
            cachedInputTokens: 1_409_567_616,
            outputTokens: 3_051_868,
            reasoningOutputTokens: 1_077_695,
            totalTokens: 1_436_557_562,
            contextTokensUsed: 188_432,
            contextWindowTokens: 258_400
        )
        try renderMatrixPreview(
            named: "matrix-expanded-notch-token-popover-large-english-scale-2x.png",
            snapshot: largeSessionTokenSnapshot,
            initialHoveredTokenThreadID: "preview-2",
            previewLanguagePreference: .english
        )
        try renderMatrixPreview(
            named: "matrix-expanded-notch-token-popover-large-chinese-scale-2x.png",
            snapshot: largeSessionTokenSnapshot,
            initialHoveredTokenThreadID: "preview-2",
            previewLanguagePreference: .chinese
        )

        var headerWidthBoundarySnapshot = englishSnapshot
        headerWidthBoundarySnapshot.todayThreadTokens = 17_200_000
        headerWidthBoundarySnapshot.usage.lifetimeTokens = 14_100_000_000
        try renderMatrixPreview(
            named: "matrix-expanded-notch-header-width-english-scale-2x.png",
            snapshot: headerWidthBoundarySnapshot,
            initialIslandSettingsPresented: true,
            previewLanguagePreference: .english
        )
        try renderMatrixPreview(
            named: "matrix-expanded-notch-header-width-chinese-scale-2x.png",
            snapshot: headerWidthBoundarySnapshot,
            initialIslandSettingsPresented: true,
            previewLanguagePreference: .chinese
        )

        try renderMatrixPreview(
            named: "matrix-expanded-notch-threads-5-scale-1x.png",
            snapshot: snapshot,
            scale: 1
        )
        try renderMatrixPreview(
            named: "matrix-expanded-notch-threads-5-english-scale-1x.png",
            snapshot: englishSnapshot,
            scale: 1,
            previewLanguagePreference: .english
        )
        try renderMatrixPreview(
            named: "matrix-compact-notch-scale-1x.png",
            snapshot: snapshot,
            expanded: false,
            width: IslandLayout.compactWidth(forNotchWidth: geometry.notchWidth),
            scale: 1
        )
        try renderMatrixPreview(
            named: "matrix-compact-notch-scale-2x.png",
            snapshot: snapshot,
            expanded: false,
            width: IslandLayout.compactWidth(forNotchWidth: geometry.notchWidth)
        )

        try renderMatrixPreview(
            named: "matrix-compact-combined-today.png", snapshot: snapshot, expanded: false,
            width: IslandLayout.compactWidth(forNotchWidth: geometry.notchWidth), previewAgyLocalUsage: agyLocalUsage
        )
        var agyWithoutHistory = agyLocalUsage
        agyWithoutHistory.history = nil
        for range in [TokenChartRange.days30, .hours48] {
            try renderMatrixPreview(
                named: range == .days30 ? "matrix-dashboard-usage-daily.png" : "matrix-dashboard-usage-hourly.png",
                snapshot: snapshot, previewLanguagePreference: .chinese, previewColorTheme: .meituan,
                initialTokenChartRange: range,
                previewAgyLocalUsage: agyLocalUsage, previewAgySessions: [agySession]
            )
            try renderMatrixPreview(
                named: range == .days30 ? "matrix-dashboard-chart-collapsed.png" : "matrix-dashboard-hourly-collapsed.png",
                snapshot: snapshot, previewLanguagePreference: .chinese, previewColorTheme: .meituan,
                activityChartExpanded: false, initialTokenChartRange: range,
                previewAgyLocalUsage: agyWithoutHistory, previewAgySessions: [agySession]
            )
        }
        var plusSnapshot = snapshot
        plusSnapshot.account.planType = "plus"
        plusSnapshot.rateLimit?.planType = "plus"
        plusSnapshot.rateLimit?.secondary = snapshot.rateLimit?.primary
        plusSnapshot.rateLimit?.primary = RateLimitWindow(
            usedPercent: 12, windowDurationMinutes: 300, resetsAt: Date().addingTimeInterval(90 * 60)
        )
        for language in [IslandLanguagePreference.chinese, .english] {
            try renderMatrixPreview(
                named: "matrix-dashboard-plus-\(language.rawValue).png", snapshot: plusSnapshot,
                previewLanguagePreference: language, previewColorTheme: .meituan,
                activityChartExpanded: false, previewAgyLocalUsage: agyWithoutHistory
            )
        }
        try renderMatrixPreview(
            named: "matrix-dashboard-mixed-recent.png", snapshot: snapshot,
            previewLanguagePreference: .chinese, previewColorTheme: .meituan,
            activityChartExpanded: false, previewAgyLocalUsage: agyLocalUsage
        )
        try renderMatrixPreview(
            named: "matrix-dashboard-agy-context.png", snapshot: snapshot,
            initialHoveredContextThreadID: "agy-\(agySession.id)",
            previewLanguagePreference: .chinese, previewColorTheme: .meituan,
            activityChartExpanded: false, previewAgyLocalUsage: agyLocalUsage
        )
        var fullAgyUsage = agyLocalUsage
        fullAgyUsage.sessions[agySession.id]?.contextWindow = .init(used: 512_000, capacity: 512_000)
        try renderMatrixPreview(
            named: "matrix-dashboard-agy-context-full.png", snapshot: snapshot,
            previewLanguagePreference: .chinese, previewColorTheme: .meituan,
            activityChartExpanded: false, previewAgyLocalUsage: fullAgyUsage
        )

        let configurationPreview = try previewConfiguration()
        let configurationService = CodexConfigurationService(persistenceEnabled: false, initialConfiguration: configurationPreview)
        for language in [IslandLanguagePreference.chinese, .english] {
            for page in [IslandPage.islandSettings, .modelInformation] {
                let url = directory.appendingPathComponent("x-island-configuration-\(page.rawValue)-\(language.rawValue).png")
                try render(snapshot: snapshot, displayGeometry: geometry, expanded: true,
                           previewLanguagePreference: language, configurationService: configurationService,
                           initialPage: page, size: expandedSize, to: url)
                outputURLs.append(url)
            }
        }

        for language in [IslandInterfaceLanguage.chinese, .english] {
            let aaURL = directory.appendingPathComponent("x-island-aa-\(language.rawValue).png")
            let aaSize = CGSize(width: 472, height: 600)
            let aaRenderer = ImageRenderer(content: CodexAAScoresSection(configuration: configurationPreview,
                language: language)
                .padding(14).frame(width: aaSize.width, height: aaSize.height, alignment: .topLeading)
                .background(Color.black))
            aaRenderer.scale = 2
            guard let aaImage = aaRenderer.nsImage, let aaTIFF = aaImage.tiffRepresentation,
                  let aaBitmap = NSBitmapImageRep(data: aaTIFF),
                  let aaPNG = aaBitmap.representation(using: .png, properties: [:]) else {
                throw PreviewError.renderFailed
            }
            try aaPNG.write(to: aaURL, options: .atomic)
            outputURLs.append(aaURL)
            var longestInterval = configurationPreview
            longestInterval?.updateIntervalDays = 365
            let updateService = CodexConfigurationService(persistenceEnabled: false, initialConfiguration: longestInterval)
            let updateURL = directory.appendingPathComponent("x-island-model-update-365-\(language.rawValue).png")
            let updateSize = CGSize(width: 472, height: IslandLayout.settingsRowHeight)
            try renderHostedView(CodexConfigurationUpdateCard(service: updateService, language: language, theme: .meituan)
                .frame(width: updateSize.width, height: updateSize.height).background(Color.black),
                size: updateSize, scale: 2, to: updateURL)
            outputURLs.append(updateURL)
            let url = directory.appendingPathComponent("x-island-configuration-details-\(language.rawValue).png")
            let size = CGSize(width: 500, height: 1500)
            try renderHostedView(CodexModelInformationPage(service: configurationService,
                language: language, theme: .meituan, onBack: {})
                .frame(width: size.width, height: size.height).background(Color.black),
                size: size, scale: 2, to: url)
            outputURLs.append(url)
        }

        // Exercise each subscription badge in both languages.
        for plan in CodexSubscriptionPlan.allCases {
            var planSnapshot = snapshot
            planSnapshot.account.planType = plan.rawValue
            planSnapshot.rateLimit?.planType = plan.rawValue
            planSnapshot.rateLimit?.primary?.usedPercent = 3
            for language in [IslandLanguagePreference.chinese, .english] {
                try renderMatrixPreview(
                    named: "matrix-plan-\(plan.rawValue)-\(language.rawValue)-tokens-2x.png",
                    snapshot: planSnapshot, previewLanguagePreference: language
                )
            }
        }

        // Keep longer model labels visible beside Fast, reasoning, and usage columns.
        var modelSnapshot = snapshot
        for (index, model) in ["gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-astra"].enumerated() {
            modelSnapshot.recentThreads[index].model = model
        }
        for language in [IslandLanguagePreference.chinese, .english] {
            try renderMatrixPreview(
                named: "matrix-models-terra-\(language.rawValue)-tokens-2x.png",
                snapshot: modelSnapshot, previewLanguagePreference: language
            )
        }

        return outputURLs
    }

    private static func defaultPreviewAvatarData() -> Data? {
        guard let logo = AppResources.openAIBlossom else { return nil }
        let size = IslandLayout.accountAvatarSize
        let avatar = Image(nsImage: logo)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .background(Color(red: 0.07, green: 0.17, blue: 0.14), in: Circle())
        let renderer = ImageRenderer(content: avatar)
        renderer.scale = 2
        return renderer.nsImage?.tiffRepresentation
    }

    private static func previewConfiguration() throws -> CodexModelConfiguration? {
        if let path = ProcessInfo.processInfo.environment["CODEX_ISLAND_PREVIEW_CONFIGURATION_PATH"] {
            return try CodexModelConfiguration.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        }
        guard var configuration = CodexModelConfiguration.bundled else { return nil }
        configuration.catalog = [
            .init(id: "gpt-6.2-astra", displayName: "GPT-6.2-Astra", reasoningEfforts: ["high", "max"], serviceTiers: ["priority"]),
            .init(id: "gpt-6.2-sol", displayName: "GPT-6.2-Sol", reasoningEfforts: ["high", "max"], serviceTiers: ["priority"]),
            .init(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra", reasoningEfforts: ["high", "max"], serviceTiers: []),
            .init(id: "gpt-6-luna", displayName: "GPT-6-Luna", reasoningEfforts: ["high", "max"], serviceTiers: []),
            .init(id: "gpt-6-astra", displayName: "GPT-6-Astra", reasoningEfforts: ["high"], serviceTiers: ["priority"]),
            .init(id: "gpt-6.1-sol", displayName: "GPT-6.1-Sol", reasoningEfforts: ["high"], serviceTiers: ["priority"]),
            .init(id: "gpt-6-sol", displayName: "GPT-6-Sol", reasoningEfforts: ["high"], serviceTiers: ["priority"]),
            .init(id: "gpt-5.6-luna", displayName: "GPT-5.6-Luna", reasoningEfforts: ["high"], serviceTiers: [])
        ]

        // Use a fixed score snapshot for documentation, independent of the local account's cache.
        let indexVersion = "v5.0.2"
        let efforts = ["max", "xhigh", "high", "medium", "low", "none"]
        let rows: [(model: String, scores: [Double?])] = [
            ("gpt-6.2-astra", [62.2, 61.8, 60.3, 57.0, 45.7, nil]),
            ("gpt-6.2-sol", [57.3, 55.6, 54.8, 52.4, 40.6, nil]),
            ("gpt-6.1-terra", [51.4, 45.3, 42.5, 38.1, 29.4, 30.5]),
            ("gpt-6-luna", [27.9, 23.5, 21.5, 18.5, 9.7, 9.4]),
            ("gemini-4-neon", [nil, 61.5, 59.8, 54.9, 44.1, nil]),
            ("gemini-4-carbon", [nil, nil, 60.1, 58.4, 54.2, nil]),
            ("gemini-4-hydrogen", [nil, 54.1, 51.0, 41.1, 26.9, nil])
        ]
        configuration.aaIndexVersion = indexVersion
        configuration.aaScores = rows.flatMap { row in
            zip(efforts, row.scores).compactMap { effort, score -> CodexModelConfiguration.AAScore? in
                guard let score else { return nil }
                return .init(model: row.model, effort: effort, score: score, version: indexVersion,
                             source: CodexArtificialAnalysis.modelsURL.absoluteString + "/")
            }
        }
        let snapshotDate = ISO8601DateFormatter().date(from: "2026-12-04T06:54:00Z")
        configuration.aaUpdatedAt = snapshotDate
        configuration.catalogUpdatedAt = snapshotDate
        configuration.pricingUpdatedAt = snapshotDate
        return configuration
    }

    private static func previewDailyUsageBuckets(now: Date = Date()) -> [DailyUsageBucket] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let today = calendar.startOfDay(for: now)
        let values: [Int64] = [
            8, 23, 17, 41, 72, 38, 93, 61, 0, 27,
            49, 82, 34, 56, 18, 104, 76, 44, 121, 88,
            32, 67, 145, 91, 53, 116, 74, 158, 126, 97
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        return values.enumerated().compactMap { index, value in
            guard let date = calendar.date(
                byAdding: .day,
                value: index - values.count,
                to: today
            ) else {
                return nil
            }
            return DailyUsageBucket(
                startDate: formatter.string(from: date),
                tokens: value * 1_000_000
            )
        }
    }

    private static func previewHourlyUsageBuckets(
        now: Date = Date()
    ) -> [HourlyUsageBucket] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        guard let currentHour = calendar.dateInterval(of: .hour, for: now)?.start else {
            return []
        }
        let values: [Int64] = [
            3, 0, 7, 11, 5, 0, 18, 26, 14, 9, 4, 0,
            2, 6, 13, 21, 34, 19, 8, 0, 5, 12, 25, 41,
            28, 17, 6, 0, 9, 15, 31, 46, 23, 12, 7, 3,
            0, 8, 20, 37, 52, 29, 16, 10, 4, 13, 32, 24
        ]
        return values.enumerated().compactMap { index, value in
            calendar.date(
                byAdding: .hour,
                value: index - (values.count - 1),
                to: currentHour
            ).map {
                HourlyUsageBucket(
                    hourStart: $0,
                    tokens: value * 1_000_000
                )
            }
        }
    }

    private static func render(
        snapshot: CodexSnapshot,
        displayGeometry: IslandDisplayGeometry,
        expanded: Bool,
        initialHoveredTokenThreadID: String? = nil,
        initialHoveredContextThreadID: String? = nil,
        initialResetSummaryHover: Bool = false,
        initialIslandSettingsPresented: Bool = false,
        previewDisplayPickerPresentation: Bool? = nil,
        initialHoveredHeaderAction: IslandHeaderAction? = nil,
        initialTokenConsumptionPhase: Double? = nil,
        initialTokenChartRange: TokenChartRange = .days30,
        previewLanguagePreference: IslandLanguagePreference? = nil,
        previewColorTheme: IslandColorTheme = .ocean,
        previewSettingsEnabled: Bool? = nil,
        configurationService: CodexConfigurationService? = nil,
        initialPage: IslandPage? = nil,
        activityChartExpanded: Bool = true,
        previewAgyLocalUsage: AgyLocalUsage? = nil,
        previewAgySessions: [AgyActivity.Session] = [],
        size: CGSize,
        scale: CGFloat = 2,
        to url: URL
    ) throws {
        // Preview control states without changing saved
        // preferences or registering a real login item.
        let previousArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = previousArguments
        if let enabled = previewSettingsEnabled {
            for key in ["statusAnimationsEnabled", "tokenConsumptionEffectEnabled", "completionSoundEnabled", "themeWatermarkEnabled"] {
                arguments["codexIsland.\(key)"] = enabled
            }
            arguments[TaskSoundPlayer.completionVolumeKey] = TaskSoundPlayer.defaultCompletionVolume
        }
        let hasPreviewOverrides = previewSettingsEnabled != nil
        if hasPreviewOverrides {
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        defer {
            if hasPreviewOverrides {
                UserDefaults.standard.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain)
            }
        }
        let viewModel = CodexStatusViewModel(initialSnapshot: snapshot)
        viewModel.isExpanded = expanded
        let page = initialPage ?? (initialIslandSettingsPresented ? .islandSettings : .dashboard)
        let renderedSize: CGSize
        if expanded {
            renderedSize = CGSize(
                width: size.width,
                height: IslandLayout.expandedBodyHeight(
                    for: page, isActivityChartExpanded: activityChartExpanded
                )
                    + IslandLayout.expandedHeaderHeight(forTopRegionHeight: displayGeometry.topRegionHeight)
            )
        } else {
            renderedSize = size
        }
        let displaySelection = IslandDisplaySelectionModel(
            initialPreference: .automatic,
            previewDisplays: [
                IslandDisplayDescriptor(
                    identifier: "preview-built-in",
                    name: "Built-in Retina Display",
                    isBuiltIn: true,
                    sortIndex: 0
                ),
                IslandDisplayDescriptor(
                    identifier: "preview-external",
                    name: "HP Z27s",
                    isBuiltIn: false,
                    sortIndex: 1
                )
            ]
        )
        let view = IslandView(
            viewModel: viewModel,
            displayGeometry: displayGeometry,
            displaySelection: displaySelection,
            configurationService: configurationService,
            navigation: IslandNavigation(page: page, activityChartExpanded: activityChartExpanded, defaults: nil),
            initialHoveredTokenThreadID: initialHoveredTokenThreadID,
            initialHoveredContextThreadID: initialHoveredContextThreadID,
            initialResetSummaryHover: initialResetSummaryHover,
            initialIslandSettingsPresented: initialIslandSettingsPresented,
            previewDisplayPickerPresentation: previewDisplayPickerPresentation,
            initialHoveredHeaderAction: initialHoveredHeaderAction,
            initialTokenConsumptionPhase: initialTokenConsumptionPhase,
            initialTokenChartRange: initialTokenChartRange,
            previewLanguagePreference: previewLanguagePreference,
            previewColorTheme: previewColorTheme,
            previewAgyUsage: previewAgyUsage,
            previewAgyLocalUsage: previewAgyLocalUsage,
            previewAgySessions: previewAgySessions,
            launchAtLoginBackend: LaunchAtLoginBackend(
                readStatus: { previewSettingsEnabled == true ? .enabled : .notRegistered },
                register: {},
                unregister: {}
            ),
            usesTimelineUpdates: false
        )
            .frame(width: renderedSize.width, height: renderedSize.height)
            .transaction { transaction in
                transaction.disablesAnimations = true
            }

        // Static dashboard cards render completely with ImageRenderer. AppKit
        // cacheDisplay can omit glyphs when many hidden preview windows follow
        // one another, so reserve hosting for pages with native controls.
        if page != .dashboard {
            try renderHostedView(view, size: renderedSize, scale: scale, to: url)
            return
        }

        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(renderedSize)
        renderer.scale = scale

        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw PreviewError.renderFailed
        }
        try png.write(to: url, options: .atomic)
    }

    private static let previewAgyUsage: AgyUsageState = {
        let weeklyReset = Date().addingTimeInterval(4 * 86_400).ISO8601Format()
        let fiveHourReset = Date().addingTimeInterval(90 * 60).ISO8601Format()
        let json = """
        [{"name":"Gemini Models","buckets":[
            {"name":"Weekly","window":"weekly","remaining_fraction":0.76,"reset_time":"\(weeklyReset)"},
            {"name":"Five hours","window":"5h","remaining_fraction":0.35,"reset_time":"\(fiveHourReset)"}
        ]}]
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return AgyUsageState(groups: try? decoder.decode([AgyQuotaGroup].self, from: Data(json.utf8)),
                             account: AgyAccount(email: "Daniel@example.test", plan: "Google AI Pro"))
    }()

    /// AppKit-backed scroll views and editable controls are omitted by
    /// ImageRenderer. Host the actual view hierarchy for these page previews.
    private static func renderHostedView<Content: View>(
        _ content: Content, size: CGSize, scale: CGFloat, to url: URL
    ) throws {
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: content)
        hosting.frame = frame
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()
        defer { window.close() }
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw PreviewError.renderFailed }
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PreviewError.renderFailed }
        try png.write(to: url, options: .atomic)
    }

    private enum PreviewError: LocalizedError {
        case renderFailed

        var errorDescription: String? {
            "无法渲染 x-island 预览图"
        }
    }
}

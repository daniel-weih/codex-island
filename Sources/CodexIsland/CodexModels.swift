import Foundation

typealias JSONObject = [String: Any]

enum CodexDisplayPolicy {
    static let recentThreadLimit = 3
    static let recentThreadFetchLimit = 12
    static let resetCreditExpiryWarningInterval: TimeInterval = 7 * 24 * 60 * 60

    static func combinedTodayTokens(codex: Int64?, agy: Int64?) -> Int64? {
        guard let codex, let agy else { return codex ?? agy }
        let (total, overflow) = codex.addingReportingOverflow(agy)
        return overflow ? .max : total
    }

    /// Keeps active work visible when the compact dashboard has fewer rows than
    /// the backing thread query. The input is already ordered by recency, so a
    /// stable partition preserves that order within both groups.
    static func visibleRecentThreads(from threads: [ThreadSummary]) -> [ThreadSummary] {
        let active = threads.filter {
            $0.executionState == .running || $0.executionState == .waitingForInput
        }
        let remaining = threads.filter {
            $0.executionState != .running && $0.executionState != .waitingForInput
        }
        return Array((active + remaining).prefix(recentThreadLimit))
    }

    static func shouldAnimateTokenConsumption(
        previous: Int64?,
        current: Int64?
    ) -> Bool {
        guard let previous, let current else { return false }
        return current > previous
    }

    static func updatedTokenConsumptionHighWater(
        previous: Int64?,
        current: Int64?
    ) -> Int64? {
        guard let current else { return previous }
        guard let previous else { return current }
        return max(previous, current)
    }

    static func hasResetCreditExpiringWithinWeek(
        _ summary: ResetCreditSummary,
        now: Date = Date()
    ) -> Bool {
        guard summary.availableCount > 0 else { return false }
        return summary.expirationDates.contains { expiration in
            isResetCreditExpiringWithinWeek(expiration, now: now)
        }
    }

    static func isResetCreditExpiringWithinWeek(
        _ expiration: Date,
        now: Date = Date()
    ) -> Bool {
        let interval = expiration.timeIntervalSince(now)
        return interval >= 0 && interval <= resetCreditExpiryWarningInterval
    }

    /// Produces a human-facing capacity warning rather than treating every
    /// above-average burst as an emergency. Remaining quota is the primary
    /// gate; projected runway only raises an alert once capacity is genuinely
    /// low enough that the user may need to change behavior.
    static func quotaConsumptionPace(
        window: RateLimitWindow?,
        now: Date = Date()
    ) -> QuotaConsumptionPaceAssessment? {
        guard let window,
              let durationMinutes = window.windowDurationMinutes,
              durationMinutes > 0,
              let resetsAt = window.resetsAt else {
            return nil
        }

        let duration = TimeInterval(durationMinutes) * 60
        let lastResetAt = resetsAt.addingTimeInterval(-duration)
        guard now >= lastResetAt, now < resetsAt else { return nil }

        let elapsedPercent = now.timeIntervalSince(lastResetAt) / duration * 100
        guard elapsedPercent > 0 else { return nil }
        let usedPercent = min(100, max(0, window.usedPercent))
        let remainingPercent = 100 - usedPercent
        let relativeDifferencePercent = (
            usedPercent / elapsedPercent - 1
        ) * 100
        let projectedUsedPercentAtReset = usedPercent / elapsedPercent * 100
        let projectedRemainingPercentAtReset = max(
            0,
            100 - projectedUsedPercentAtReset
        )
        let remainingCyclePercent = 100 - elapsedPercent
        let timeNeededPercentOfCycle = usedPercent > 0
            ? remainingPercent * elapsedPercent / usedPercent
            : .infinity
        let runwayCoverageRatio = remainingCyclePercent > 0
            ? timeNeededPercentOfCycle / remainingCyclePercent
            : .infinity
        let pace: QuotaConsumptionPace

        // Do not call a fresh-cycle burst an emergency while most capacity is
        // still available. Warning states require both low remaining quota and
        // insufficient projected runway, with a safety margin to avoid flapping.
        if remainingPercent <= 15, runwayCoverageRatio < 0.85 {
            pace = .critical
        } else if remainingPercent <= 25, runwayCoverageRatio < 0.5 {
            pace = .critical
        } else if remainingPercent <= 35, runwayCoverageRatio < 0.85 {
            pace = .warning
        } else if elapsedPercent >= 20,
                  projectedRemainingPercentAtReset >= 20 {
            pace = .slow
        } else {
            pace = .normal
        }

        return QuotaConsumptionPaceAssessment(
            pace: pace,
            usedPercent: usedPercent,
            remainingPercent: remainingPercent,
            elapsedPercent: elapsedPercent,
            relativeDifferencePercent: relativeDifferencePercent,
            projectedRemainingPercentAtReset: projectedRemainingPercentAtReset,
            runwayCoverageRatio: runwayCoverageRatio,
            lastResetAt: lastResetAt,
            nextResetAt: resetsAt
        )
    }

    static func quotaRemainingLevel(
        for remainingPercent: Double
    ) -> QuotaRemainingLevel {
        if remainingPercent <= 10 { return .critical }
        if remainingPercent <= 30 { return .warning }
        return .healthy
    }

    static func isFastServiceTier(_ serviceTier: String?) -> Bool {
        guard let normalized = serviceTier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() else {
            return false
        }
        return normalized == "priority" || normalized == "fast"
    }

    static func displayModelName(_ rawValue: String) -> String {
        let trimmedValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = trimmedValue.split(separator: "/").last.map(String.init) ?? trimmedValue
        var parts = slug.split(separator: "-", omittingEmptySubsequences: false)
            .map(String.init)
        if parts.first?.lowercased() == "gpt" {
            parts.removeFirst()
        }
        guard !parts.isEmpty else { return slug }
        return parts.map { part -> String in
            let lowercased = part.lowercased()
            if lowercased == "sol" { return "Sol" }
            if lowercased.first == "o", lowercased.dropFirst().first?.isNumber == true {
                return lowercased.uppercased()
            }
            guard let first = lowercased.first else { return part }
            if first.isNumber { return part }
            return first.uppercased() + lowercased.dropFirst()
        }
        .joined(separator: "-")
    }

    /// Returns tasks that have genuinely moved from running to completed.
    /// Missing, interrupted, failed, and already-idle tasks are intentionally
    /// excluded so startup and list reordering cannot trigger notifications.
    static func completedThreadIDs(
        previousStates: [String: ThreadExecutionState],
        currentThreads: [ThreadSummary]
    ) -> [String] {
        currentThreads.compactMap { thread in
            guard previousStates[thread.id] == .running,
                  thread.executionState == .idle else {
                return nil
            }
            return thread.id
        }
    }

    /// Returns tasks that have just paused for explicit user input.
    static func inputRequestedThreadIDs(
        previousStates: [String: ThreadExecutionState],
        currentThreads: [ThreadSummary]
    ) -> [String] {
        currentThreads.compactMap { thread in
            guard previousStates[thread.id] != .waitingForInput,
                  thread.executionState == .waitingForInput else {
                return nil
            }
            return thread.id
        }
    }

    /// Uses lowercase effort labels, folding historical `minimal` and `light`
    /// records into `low` and abbreviating extra high to keep rows compact.
    static func reasoningEffortLabel(_ rawValue: String) -> String {
        let normalized = rawValue.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).lowercased()
        switch normalized {
        case "minimal", "low", "light": return "low"
        case "medium": return "medium"
        case "high": return "high"
        case "xhigh", "extra-high", "extra_high", "extra high": return "xhigh"
        case "max": return "max"
        case "ultra": return "ultra"
        default: return normalized
        }
    }

    /// Keeps the expanded-header counters predictable and narrow. Scaled
    /// values omit the decimal once their displayed integer part is three
    /// digits; one- and two-digit values retain one decimal place.
    static func headerTokenCount(_ value: Int64) -> String {
        let clampedValue = max(0, value)
        let units: [(suffix: String, divisor: Double)] = [
            ("K", 1_000),
            ("M", 1_000_000),
            ("B", 1_000_000_000),
            ("T", 1_000_000_000_000),
            ("P", 1_000_000_000_000_000),
            ("E", 1_000_000_000_000_000_000)
        ]
        guard var unitIndex = units.lastIndex(where: {
            Double(clampedValue) >= $0.divisor
        }) else {
            return String(clampedValue)
        }

        var scaledValue = Double(clampedValue) / units[unitIndex].divisor
        var hidesFraction = headerTokenCountHidesFraction(scaledValue)
        let promotionThreshold = hidesFraction ? 999.5 : 999.95
        if scaledValue >= promotionThreshold, unitIndex < units.count - 1 {
            unitIndex += 1
            scaledValue = Double(clampedValue) / units[unitIndex].divisor
            hidesFraction = headerTokenCountHidesFraction(scaledValue)
        }
        return String(
            format: hidesFraction ? "%.0f%@" : "%.1f%@",
            scaledValue,
            units[unitIndex].suffix
        )
    }

    private static func headerTokenCountHidesFraction(
        _ scaledValue: Double
    ) -> Bool {
        scaledValue >= 99.95
    }

    /// Older account payloads report multiple Pro tiers as `pro`; a more
    /// specific Pro quota plan takes precedence over that generic value.
    static func subscriptionPlan(
        accountPlanType: String?,
        rateLimitPlanType: String?
    ) -> CodexSubscriptionPlan? {
        let accountPlan = normalizedPlanType(accountPlanType)
            .flatMap(CodexSubscriptionPlan.init(rawValue:))
        let quotaPlan = normalizedPlanType(rateLimitPlanType)
            .flatMap(CodexSubscriptionPlan.init(rawValue:))

        if accountPlan == .pro, let quotaPlan, quotaPlan.isPro {
            return quotaPlan
        }
        if let accountPlan, accountPlan != .unknown { return accountPlan }
        return quotaPlan == .unknown ? nil : quotaPlan
    }

    static func planBadgeLabel(
        accountPlanType: String?,
        rateLimitPlanType: String?
    ) -> String? {
        subscriptionPlan(
            accountPlanType: accountPlanType,
            rateLimitPlanType: rateLimitPlanType
        )?.badgeLabel
    }

    private static func normalizedPlanType(_ value: String?) -> String? {
        guard let normalized = value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !normalized.isEmpty else {
            return nil
        }
        return normalized
    }
}

/// PlanType values generated by Codex CLI 0.162.1, verified 2026-10-12.
enum CodexSubscriptionPlan: String, CaseIterable {
    case free, go, plus, pro, prolite, promax, team, business, enterprise, edu, unknown
    case businessPremium = "self_serve_business_prolite"
    case businessUsageBased = "self_serve_business_usage_based"
    case enterprise26 = "ent26"
    case enterpriseAutomation = "enterprise_cbp_automation"
    case enterpriseUsageBased = "enterprise_cbp_usage_based"
    case eduPlus = "edu_plus"
    case eduPro = "edu_pro"

    var isPro: Bool {
        self == .pro || self == .prolite || self == .promax
    }

    var displayName: String {
        switch self {
        case .free: return "Free"
        case .go: return "Go"
        case .plus: return "Plus"
        case .prolite: return "Pro 100"
        case .pro: return "Pro 200"
        case .promax: return "Pro 500"
        case .team: return "Team"
        case .businessPremium: return "Business Premium"
        case .business, .businessUsageBased: return "Business"
        case .enterprise, .enterprise26, .enterpriseUsageBased: return "Enterprise"
        case .enterpriseAutomation: return "Enterprise (Automation)"
        case .edu: return "Edu"
        case .eduPlus: return "Edu Plus"
        case .eduPro: return "Edu Pro"
        case .unknown: return "Unknown"
        }
    }

    var badgeLabel: String {
        switch self {
        case .businessPremium: return "BUSINESS+"
        case .enterpriseAutomation: return "ENTERPRISE"
        default: return displayName.uppercased()
        }
    }
}

enum CodexConnectionState: Equatable {
    case connecting
    case connected
    case disconnected(String?)

}

struct AccountSummary: Equatable {
    var authType: String?
    var planType: String?
    var requiresOpenAIAuth: Bool

    static let empty = AccountSummary(authType: nil, planType: nil, requiresOpenAIAuth: false)
}

struct RateLimitWindow: Equatable, Sendable {
    var usedPercent: Double
    var windowDurationMinutes: Int?
    var resetsAt: Date?

    var remainingPercent: Double {
        min(100, max(0, 100 - usedPercent))
    }
}

enum QuotaConsumptionPace: Equatable, Sendable {
    case slow
    case normal
    case warning
    case critical
}

enum QuotaRemainingLevel: Equatable, Sendable {
    case healthy
    case warning
    case critical
}

struct QuotaConsumptionPaceAssessment: Equatable, Sendable {
    var pace: QuotaConsumptionPace
    var usedPercent: Double
    var remainingPercent: Double
    var elapsedPercent: Double
    var relativeDifferencePercent: Double
    var projectedRemainingPercentAtReset: Double
    var runwayCoverageRatio: Double
    var lastResetAt: Date
    var nextResetAt: Date
}

struct RateLimitBucket: Equatable, Sendable {
    var id: String
    var name: String?
    var planType: String?
    var primary: RateLimitWindow?
    var secondary: RateLimitWindow?
    var reachedType: String?

    var displayWindows: [RateLimitWindow] {
        [primary, secondary].compactMap { $0 }.sorted {
            ($0.windowDurationMinutes ?? 0) > ($1.windowDurationMinutes ?? 0)
        }
    }
}

struct ResetCreditSummary: Equatable {
    var availableCount: Int
    var earliestExpiration: Date?
    var expirationDates: [Date] = []

    static let empty = ResetCreditSummary(
        availableCount: 0,
        earliestExpiration: nil,
        expirationDates: []
    )
}

struct UsageSummary: Equatable {
    var lifetimeTokens: Int64?
    var peakDailyTokens: Int64?
    var longestRunningTurnSeconds: Int?
    var currentStreakDays: Int?
    var longestStreakDays: Int?
    var dailyUsageBuckets: [DailyUsageBucket] = []

    static let empty = UsageSummary(
        lifetimeTokens: nil,
        peakDailyTokens: nil,
        longestRunningTurnSeconds: nil,
        currentStreakDays: nil,
        longestStreakDays: nil,
        dailyUsageBuckets: []
    )
}

struct DailyUsageBucket: Equatable, Identifiable, Sendable {
    var startDate: String
    var tokens: Int64

    var id: String { startDate }
}

struct HourlyUsageBucket: Equatable, Identifiable, Sendable {
    var hourStart: Date
    var tokens: Int64

    var id: Date { hourStart }
}

struct ProfileIdentitySummary: Equatable {
    var displayName: String?
    var avatarData: Data?

    static let empty = ProfileIdentitySummary(displayName: nil, avatarData: nil)
}

enum ThreadClientSource: String, Equatable, Sendable {
    case tui = "TUI"
    case app = "APP"

    var displayLabel: String { rawValue }
}

struct ThreadSummary: Equatable, Sendable {
    var id: String
    var title: String
    var status: String
    var clientSource: ThreadClientSource?
    var model: String?
    var reasoningEffort: String?
    var serviceTier: String?
    var serviceTierSource: ThreadServiceTierSource?
    var tokenUsage: ThreadTokenUsage?
    var executionState: ThreadExecutionState
    var cwd: String?
    var rolloutPath: String?
    var updatedAt: Date?
}

struct ThreadContextUsage: Equatable, Sendable {
    let used: Int64
    let capacity: Int64

    init?(used: Int64, capacity: Int64) {
        guard used >= 0, capacity > 0 else { return nil }
        self.used = used
        self.capacity = capacity
    }

    var isFull: Bool { used >= capacity }
    var usedFraction: Double { min(1, Double(used) / Double(capacity)) }

    var usedPercent: Int {
        if isFull { return 100 }
        return min(99, Int((usedFraction * 100).rounded()))
    }
}

struct ThreadTokenUsage: Equatable, Sendable {
    var inputTokens: Int64
    var cachedInputTokens: Int64
    var outputTokens: Int64
    var reasoningOutputTokens: Int64
    var totalTokens: Int64
    /// Tokens currently occupying the model context, as reported by the
    /// latest `last_token_usage` event. This is distinct from the cumulative
    /// task total above.
    var contextTokensUsed: Int64? = nil
    /// The model context capacity reported alongside the latest token count.
    var contextWindowTokens: Int64? = nil
    var contextWindow: ThreadContextUsage? {
        guard let used = contextTokensUsed, let capacity = contextWindowTokens else { return nil }
        return ThreadContextUsage(used: used, capacity: capacity)
    }

    var contextUsedPercent: Int? { contextWindow?.usedPercent }
}

enum ThreadExecutionState: Equatable, Sendable {
    case running
    case waitingForInput
    case idle
    case interrupted
    case failed
    case unknown
}

struct ThreadActivitySnapshot: Equatable, Sendable {
    var executionState: ThreadExecutionState
    var tokenUsage: ThreadTokenUsage?
    var updatedAt: Date
}

enum ThreadServiceTierSource: Equatable, Sendable {
    /// Persisted by the task itself, so this describes its recorded runtime state.
    case recorded
    /// Recorded by this thread's latest available model request.
    case runtimeLog
}

struct ThreadRuntimeSettings: Equatable, Sendable {
    var model: String?
    var reasoningEffort: String?
    var serviceTier: String?
    /// A recorded clear is different from an older/partial row omitting the field.
    var hasRecordedReasoningEffort: Bool

    init(model: String?, reasoningEffort: String?, serviceTier: String?,
         hasRecordedReasoningEffort: Bool? = nil) {
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.serviceTier = serviceTier
        self.hasRecordedReasoningEffort = hasRecordedReasoningEffort ?? (reasoningEffort != nil)
    }
}

struct ModelSummary: Equatable {
    var id: String
    var displayName: String
    var isDefault: Bool
}

struct CodexSnapshot: Equatable {
    var connection: CodexConnectionState
    var account: AccountSummary
    var rateLimit: RateLimitBucket?
    var resetCredits: ResetCreditSummary?
    var usage: UsageSummary
    var profileIdentity: ProfileIdentitySummary = .empty
    var recentThreads: [ThreadSummary]
    /// Token increments persisted by local CLI/App model calls today.
    /// `nil` means the local activity index has not been loaded yet.
    var todayThreadTokens: Int64? = nil
    /// Local model-call Token increments for the last 48 clock hours,
    /// including the current partial hour.
    var hourlyThreadTokens: [HourlyUsageBucket] = []
    /// Local message-level Token increments for the last 30 calendar days.
    var dailyThreadTokens: [DailyUsageBucket] = []
    /// Compact-island activity state. This intentionally differs from the
    /// expanded header's app-server connection indicator.
    var hasRunningSession: Bool = false
    var activeModel: ModelSummary?
    var lastUpdated: Date?
    var warning: String?

    static let initial = CodexSnapshot(
        connection: .connecting,
        account: .empty,
        rateLimit: nil,
        resetCredits: nil,
        usage: .empty,
        profileIdentity: .empty,
        recentThreads: [],
        todayThreadTokens: nil,
        hasRunningSession: false,
        activeModel: nil,
        lastUpdated: nil,
        warning: nil
    )
}

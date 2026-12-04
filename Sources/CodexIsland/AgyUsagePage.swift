import SwiftUI

struct AgyUsageState {
    var groups: [AgyQuotaGroup]?
    var account: AgyAccount?
    var quotaError: AgyQuotaError?
    var isRefreshingQuota = false

    var geminiGroup: AgyQuotaGroup? {
        groups?.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("gemini") }
    }

    var weeklyFraction: Double? { geminiGroup?.buckets.first { $0.window == "weekly" }?.fraction }
}

@MainActor
final class AgyUsageMonitor: ObservableObject {
    @Published private(set) var state = AgyUsageState()
    @Published private(set) var runningSessions: [AgyActivity.Session] = []
    @Published private(set) var localUsage = AgyLocalUsage()
    private let localReader = AgyLocalUsageReader()
    private var lastQuotaAttempt: Date?
    private var pendingRefresh: Task<Void, Never>?

    func pollActivity() async {
        while !Task.isCancelled {
            let running = await Task.detached(priority: .utility) { AgyActivity.activeSessions() }.value
            guard !Task.isCancelled else { return }
            if runningSessions != running { runningSessions = running }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func pollLocalUsage(scope: AgyLocalUsageReader.Scope) async {
        while !Task.isCancelled {
            var usage = await localReader.read(sessions: runningSessions, scope: scope)
            guard !Task.isCancelled else { return }
            if scope != .history { usage.history = localUsage.history }
            if scope == .today { usage.sessions = localUsage.sessions }
            if localUsage != usage { localUsage = usage }
            try? await Task.sleep(for: .seconds(scope == .today ? 1 : 2))
        }
    }

    func poll() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(300))
        }
    }

    func refresh() async {
        // Hovering in and out must not cancel or relaunch a slow account lookup.
        while let pendingRefresh { await pendingRefresh.value }
        guard !Task.isCancelled else { return }
        if let lastQuotaAttempt, Date().timeIntervalSince(lastQuotaAttempt) < 60 { return }
        state.isRefreshingQuota = true
        let request = Task {
            let result = await Task.detached(priority: .utility) {
                Result { try AgyUsageReader.readSnapshot() }
            }.value
            lastQuotaAttempt = Date()
            switch result {
            case .success(let snapshot):
                state = AgyUsageState(groups: snapshot.groups, account: snapshot.account)
            case .failure(let error):
                let quotaError = error as? AgyQuotaError ?? .unavailable
                state = AgyUsageState(
                    groups: quotaError == .unavailable ? state.groups : nil,
                    account: quotaError == .unavailable ? state.account : nil,
                    quotaError: quotaError
                )
            }
            pendingRefresh = nil
        }
        pendingRefresh = request
        await request.value
    }
}

struct GeminiAccountRow: View {
    let state: AgyUsageState
    let language: IslandInterfaceLanguage

    var body: some View {
        AccountSummaryRow(
            name: state.account?.name ?? "Gemini",
            badge: state.account?.plan
        ) {
            avatar
        } quota: {
            quota
                .padding(.leading, IslandLayout.metricCenterGutter)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("gemini-account")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Gemini")
    }

    private var avatar: some View {
        Image(systemName: "sparkle")
            .font(.system(size: 24, weight: .medium))
            .foregroundStyle(
                LinearGradient(
                    colors: [Color(red: 0.48, green: 0.78, blue: 1), Color(red: 0.65, green: 0.54, blue: 1)],
                    startPoint: .bottomLeading, endPoint: .topTrailing
                )
            )
            .frame(width: IslandLayout.accountAvatarSize, height: IslandLayout.accountAvatarSize)
            .background(Color(red: 0.07, green: 0.11, blue: 0.22), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.10), lineWidth: 1))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var quota: some View {
        if let group = state.geminiGroup {
            HStack(alignment: .top, spacing: 14) {
                quotaWindow(group.buckets.first { $0.window == "weekly" }, title: language.text("每周", "Weekly"))
                quotaWindow(group.buckets.first { $0.window == "5h" }, title: language.text("5 小时", "5 hours"))
            }
        } else {
            Text(quotaStatus)
                .font(.system(size: IslandTypography.body, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.52))
                .lineLimit(2)
        }
    }

    private var quotaStatus: String {
        switch state.quotaError {
        case .executableNotFound: return language.text("未找到 agy CLI", "agy CLI was not found")
        case .unsupportedCLI: return language.text("更新 agy CLI 后可查询额度", "Update agy CLI to view quota")
        case .unavailable: return language.text("额度读取失败", "Could not read quota")
        case nil:
            return state.isRefreshingQuota
                ? language.text("正在读取额度…", "Reading quota…")
                : language.text("暂无 Gemini 额度", "No Gemini quota available")
        }
    }

    private func quotaWindow(_ bucket: AgyQuotaBucket?, title: String) -> some View {
        AccountQuotaWindow(
            title: title,
            fraction: bucket?.fraction,
            detail: state.quotaError != nil ? language.text("上次额度", "Last known quota")
                : bucket.map { quotaResetLabel($0, language: language) } ?? language.text("暂无数据", "Unavailable"),
            rounding: bucket?.window == "weekly" ? .down : .toNearestOrEven
        )
    }
}

private func quotaResetLabel(_ bucket: AgyQuotaBucket, language: IslandInterfaceLanguage) -> String {
    if bucket.isDisabled { return language.text("未启用", "Unavailable") }
    guard let reset = bucket.resetsAt else { return language.text("重置时间未知", "Reset time unavailable") }
    let locale = Locale(identifier: language.text("zh_CN", "en_US"))
    let time = reset.formatted(Date.FormatStyle(locale: locale).month(.abbreviated).day().hour().minute())
    return language.text("\(time) 重置", "Resets \(time)")
}

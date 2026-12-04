import AppKit
import SwiftUI

private extension IslandInterfaceLanguage {
    func updateDate(_ date: Date) -> String {
        let locale = Locale(identifier: text("zh_CN", "en_US"))
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }
}

struct CodexConfigurationUpdateCard: View {
    @ObservedObject var service: CodexConfigurationService
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.accent.opacity(0.78))
                .frame(width: 30, height: 30)
                .background(theme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(language.text("模型评分与价格", "Model scores & prices"))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                Text(statusText)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(service.error == nil ? .white.opacity(0.28) : .orange)
                    .lineLimit(1)
                    .help(service.error ?? statusText)
            }
            Spacer(minLength: 0)
            Stepper(value: Binding(get: { service.intervalDays }, set: service.setIntervalDays), in: 1...365) {
                Text(language.text("每 \(service.intervalDays) 天", "Every \(service.intervalDays) days"))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit().foregroundStyle(.white.opacity(0.72))
            }
            .fixedSize()
            .accessibilityLabel(language.text("自动更新周期，天", "Automatic update interval, days"))
            .accessibilityIdentifier("model-update-interval")
            Button(action: service.updateNow) {
                Text(service.isRefreshing ? language.text("刷新中", "Refreshing") : language.text("立即刷新", "Refresh now"))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(theme.accent.opacity(service.isRefreshing ? 0.4 : 0.82))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(theme.accent.opacity(0.075), in: Capsule())
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(service.isRefreshing)
            .accessibilityIdentifier("refresh-model-data")
        }
        .padding(.horizontal, 9)
        .frame(height: IslandLayout.settingsRowHeight)
        .background(.white.opacity(0.028), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.065), lineWidth: 1 / max(1, displayScale)))
    }

    private var statusText: String {
        if service.isRefreshing { return language.text("正在更新…", "Updating…") }
        switch service.aaOnlyIssue {
        case .retained:
            return language.text("费率与目录已更新 · AA 待刷新", "Pricing & catalog updated · AA pending")
        case .incomplete:
            return language.text("AA 部分评分待同步", "Some AA scores pending")
        case nil: break
        }
        if service.error != nil { return language.text("更新异常 · 查看详情", "Update issue · See details") }
        return language.text("自动更新 · 不消耗额度", "Auto updates · No credit usage")
    }
}

private struct CodexModelInfoCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.07), lineWidth: 1))
    }
}

struct CodexModelInformationPage: View {
    @ObservedObject var service: CodexConfigurationService
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    let onBack: () -> Void
    @State private var showsUpdateDetails = false

    var body: some View {
        let olderModelIDs = service.configuration?.supersededModelIDs ?? []
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button(action: onBack) { Image(systemName: "chevron.left") }.buttonStyle(.plain)
                Text(language.text("模型评分与价格", "Model scores & prices")).fontWeight(.semibold).fixedSize()
                Button { showsUpdateDetails = true } label: {
                    Text(language.text("（自动同步、不消耗额度）", "(Auto sync, no credit usage)"))
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
                .help(language.text("查看更新详情", "View update details"))
                .accessibilityIdentifier("model-update-details")
                .background(IslandPopoverAnchor(isPresented: $showsUpdateDetails) {
                    updateDetails
                })
                Spacer()
            }
            .font(.system(size: 12))
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if service.isRefreshing {
                        Text(language.text("正在获取最新配置…", "Fetching latest configuration…")).foregroundStyle(theme.accent)
                    }
                    if let error = service.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                    CodexAAScoresSection(configuration: service.configuration, language: language)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(language.text("API 价格", "API pricing"))
                                .fontWeight(.semibold).fixedSize()
                            Text(language.text("（$ / 百万 Token）", "($ / 1M tokens)"))
                                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .help(language.text("标准文本费率。OpenAI 使用短上下文价格，Gemini 使用付费档价格。",
                                            "Standard text rates. OpenAI uses short-context pricing and Gemini uses the paid tier."))
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                            GridRow {
                                Text(language.text("模型", "Model"))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(language.text("输入", "Input")).gridColumnAlignment(.trailing)
                                Text(language.text("缓存命中", "Cache hit")).gridColumnAlignment(.trailing)
                                Text(language.text("输出", "Output")).gridColumnAlignment(.trailing)
                            }
                            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                            Divider().overlay(.white.opacity(0.08)).gridCellUnsizedAxes(.horizontal)
                            ForEach(service.configuration?.pricingModels ?? [], id: \.id) { model in
                                let isOlder = olderModelIDs.contains(model.id)
                                let rate = service.configuration?.rate(for: model.id)
                                GridRow {
                                    Text(model.displayName).lineLimit(1)
                                        .foregroundStyle(.white.opacity(isOlder ? 0.4 : 0.8))
                                        .help(model.displayName)
                                    priceCell(rate?.input, isOlder: isOlder)
                                    priceCell(rate?.cachedInput, isOlder: isOlder)
                                    priceCell(rate?.output, isOlder: isOlder)
                                }
                            }
                        }
                        if service.configuration?.catalog?.isEmpty != false {
                            Text(language.text("目录将在首次更新后显示", "Catalog appears after the first update")).foregroundStyle(.white.opacity(0.4))
                        }
                    }
                    .modifier(CodexModelInfoCardStyle())
                }.font(.system(size: 11))
            }
        }
        .foregroundStyle(.white.opacity(0.8))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
    private var updateDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(language.text("更新详情", "Update details")).fontWeight(.semibold)
            Text(language.text("自动同步 OpenAI 和 Google 的标准 API 价格、Codex 目录及 AA 评分，不调用模型。",
                               "Syncs OpenAI and Google Standard API prices, the Codex catalog and AA scores without model calls."))
                .foregroundStyle(.white.opacity(0.45)).fixedSize(horizontal: false, vertical: true)
            metadata(language.text("费率更新", "Pricing updated"), date(service.configuration?.pricingUpdatedAt))
            metadata(language.text("目录更新", "Catalog updated"), date(service.configuration?.catalogUpdatedAt))
            metadata(language.text("AA 更新", "AA updated"), date(service.configuration?.aaUpdatedAt))
            metadata(language.text("下次更新", "Next update"), date(service.nextUpdate))
            HStack {
                Link("OpenAI", destination: CodexConfigurationRefresh.openAIPricingURL)
                Link("Google", destination: CodexConfigurationRefresh.geminiPricingURL)
                Link("AA", destination: CodexArtificialAnalysis.modelsURL)
                Spacer()
                Button(language.text("显示配置文件", "Show configuration file")) {
                    NSWorkspace.shared.activateFileViewerSelecting([service.fileURL])
                }.buttonStyle(.plain)
            }.foregroundStyle(theme.accent)
        }
        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
        .padding(12).frame(width: 340)
        .background(Color(nsColor: NSColor(calibratedWhite: 0.065, alpha: 1)))
    }
    private func metadata(_ title: String, _ value: String) -> some View {
        HStack { Text(title).foregroundStyle(.white.opacity(0.5)); Spacer(); Text(value).monospacedDigit() }
    }
    private func priceCell(_ value: Double?, isOlder: Bool) -> some View {
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: Locale(identifier: "en_US"))
            .precision(.fractionLength(2...6))
        return Text(value.map { $0.formatted(format) } ?? "—").monospacedDigit()
            .font(.system(size: 10)).foregroundStyle(.white.opacity(isOlder ? 0.4 : 0.65))
            .frame(minWidth: 44, alignment: .trailing)
    }
    private func date(_ date: Date?) -> String {
        date.map(language.updateDate) ?? language.text("等待首次更新", "Awaiting first update")
    }
}

struct CodexAAScoresSection: View {
    let configuration: CodexModelConfiguration?
    let language: IslandInterfaceLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(language.text("AA 评分", "AA scores")).fontWeight(.semibold).fixedSize()
                Text(language.text("（\(aaIndexLabel)）", "(\(aaIndexLabel))"))
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1).layoutPriority(1)
                if let updated = configuration?.aaUpdatedAt {
                    let updateLabel = language.text("更新于 ", "Updated ") + language.updateDate(updated)
                    Text(updateLabel)
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                        .lineLimit(1).help(updateLabel)
                }
            }
            if !models.isEmpty {
                ViewThatFits(in: .horizontal) {
                    scoreTable
                    ScrollView(.horizontal) {
                        scoreTable.fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            if configuration?.catalog?.isEmpty != false {
                Text(language.text("目录将在首次更新后显示", "Catalog appears after the first update")).foregroundStyle(.white.opacity(0.4))
            }
        }
        .modifier(CodexModelInfoCardStyle())
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.8))
    }
    private var models: [CodexModelConfiguration.CatalogModel] { configuration?.aaModels ?? [] }

    private var efforts: [String] {
        let visibleIDs = Set(models.map(\.id))
        let entries = (configuration?.aaScores ?? []).filter { visibleIDs.contains($0.model) }
        let available = Set((models.flatMap(\.reasoningEfforts) + entries.map(\.effort))
            .filter { $0.lowercased() != "ultra" })
        let order = ["max", "xhigh", "high", "medium", "low", "minimal", "none"]
        return order.filter { available.contains($0) } + available.subtracting(order).sorted()
    }

    private var scoreTable: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow {
                Text(language.text("模型", "Model"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(efforts, id: \.self) { effort in
                    Text(effort).frame(minWidth: 30, alignment: .trailing)
                        .gridColumnAlignment(.trailing)
                }
            }
            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
            Divider().overlay(.white.opacity(0.08)).gridCellUnsizedAxes(.horizontal)
            ForEach(models, id: \.id) { model in
                GridRow {
                    Text(model.displayName).lineLimit(1)
                        .foregroundStyle(.white.opacity(0.8))
                        .help(model.displayName)
                    ForEach(efforts, id: \.self) { effort in
                        let value = score(model.id, effort: effort)
                        Text(value ?? "—").monospacedDigit()
                            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                            .accessibilityLabel(value ?? language.text("暂无评分", "No score"))
                    }
                }
            }
        }
    }

    private var aaIndexLabel: String {
        "Intelligence Index" + (configuration?.aaIndexVersion.map { " " + $0 } ?? "")
    }

    private func score(_ modelID: String, effort: String) -> String? {
        let value = configuration?.aaScores?.first { $0.model == modelID && $0.effort == effort }?.score
        return value.map { String(format: "%.1f", $0) }
    }
}

import Combine
import Foundation

enum IslandPage: String, Equatable {
    case dashboard, islandSettings, modelInformation

    var isModelInformationPage: Bool { self == .modelInformation }
}

@MainActor
final class IslandNavigation: ObservableObject {
    private static let activityChartKey = "codexIsland.activityChartExpanded"
    private static let agyActivityChartKey = "codexIsland.agyActivityChartExpanded"

    @Published private(set) var page: IslandPage
    @Published private(set) var isActivityChartExpanded: Bool
    private var returnPage: IslandPage = .dashboard
    private let defaults: UserDefaults?

    init(
        page: IslandPage = .dashboard,
        activityChartExpanded: Bool? = nil,
        defaults: UserDefaults? = .standard
    ) {
        self.page = page
        self.defaults = defaults
        if let activityChartExpanded {
            isActivityChartExpanded = activityChartExpanded
        } else {
            let codexChartWasOpen = defaults?.bool(forKey: Self.activityChartKey) == true
            let agyChartWasOpen = defaults?.bool(forKey: Self.agyActivityChartKey) == true
            isActivityChartExpanded = codexChartWasOpen || agyChartWasOpen
            if defaults?.object(forKey: Self.agyActivityChartKey) != nil {
                defaults?.set(isActivityChartExpanded, forKey: Self.activityChartKey)
                defaults?.removeObject(forKey: Self.agyActivityChartKey)
            }
        }
    }

    func toggleActivityChart() {
        isActivityChartExpanded.toggle()
        defaults?.set(isActivityChartExpanded, forKey: Self.activityChartKey)
    }

    func navigate(to page: IslandPage) {
        if page.isModelInformationPage && !self.page.isModelInformationPage {
            returnPage = self.page
        }
        self.page = page
    }

    func back() {
        page = page.isModelInformationPage ? returnPage : .dashboard
    }

    func toggleModelInformation() {
        if page.isModelInformationPage { back() }
        else { navigate(to: .modelInformation) }
    }

    func reset() {
        returnPage = .dashboard
        guard page != .dashboard else { return }
        page = .dashboard
    }
}

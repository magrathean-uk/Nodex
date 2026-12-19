import Foundation
import NodexCore

enum RootTab: Hashable, CaseIterable {
    case overview
    case network
    case services
    case docker
    case settings

    /// Titles and symbols come from NodexCore so the wording (Containers, with the runtime name in the detail) is tested.
    var destination: RootDestination {
        switch self {
        case .overview: .overview
        case .network: .network
        case .services: .services
        case .docker: .containers
        case .settings: .settings
        }
    }

    var title: String { destination.title }

    var systemImage: String { destination.systemImage }

    var refreshScope: AppViewModel.RefreshScope {
        switch self {
        case .overview:
            return .overview
        case .network:
            return .network
        case .services:
            return .services
        case .docker:
            return .docker
        case .settings:
            return .all
        }
    }

    static func fromIntentIdentifier(_ rawValue: String) -> RootTab {
        switch RootDestination(intentIdentifier: rawValue) {
        case .overview: .overview
        case .network: .network
        case .services: .services
        case .containers: .docker
        case .settings: .settings
        }
    }
}

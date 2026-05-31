import Foundation

enum RootTab: Hashable, CaseIterable {
    case overview
    case network
    case services
    case docker
    case settings

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .network: return "Network"
        case .services: return "Services"
        case .docker: return "Docker"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "house.fill"
        case .network: return "wave.3.right"
        case .services: return "gearshape.2.fill"
        case .docker: return "shippingbox.fill"
        case .settings: return "gearshape.fill"
        }
    }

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
        switch rawValue {
        case "network":
            return .network
        case "services":
            return .services
        case "docker":
            return .docker
        case "settings":
            return .settings
        default:
            return .overview
        }
    }
}

import Foundation

/// The five top-level destinations, with one title and one symbol each.
/// Containers is the navigation word; the runtime name (Docker or Podman) belongs in the detail.
public enum RootDestination: Hashable, CaseIterable, Sendable {
    case overview, network, services, containers, settings

    public var title: String {
        switch self {
        case .overview: "Overview"
        case .network: "Network"
        case .services: "Services"
        case .containers: "Containers"
        case .settings: "Settings"
        }
    }

    /// Distinct symbols: Services no longer shares the gear family with Settings.
    public var systemImage: String {
        switch self {
        case .overview: "house.fill"
        case .network: "wave.3.right"
        case .services: "switch.2"
        case .containers: "shippingbox.fill"
        case .settings: "gearshape.fill"
        }
    }

    /// Shortcut route identifiers keep their stored spelling ("docker" included).
    public init(intentIdentifier: String) {
        switch intentIdentifier {
        case "network": self = .network
        case "services": self = .services
        case "docker", "containers": self = .containers
        case "settings": self = .settings
        default: self = .overview
        }
    }
}

/// Busy state keyed by server and scope, so a refresh on one tab or server never shows a spinner on another.
public struct ScopedBusyTracker<Scope: Hashable & Sendable>: Equatable, Sendable {
    private struct Key: Hashable, Sendable {
        let server: UUID?
        let scope: Scope
    }
    private var busy: Set<Key> = []

    public init() {}

    /// Returns false when the same server and scope is already running.
    @discardableResult
    public mutating func begin(server: UUID?, scope: Scope) -> Bool {
        busy.insert(Key(server: server, scope: scope)).inserted
    }

    public mutating func end(server: UUID?, scope: Scope) {
        busy.remove(Key(server: server, scope: scope))
    }

    public func isBusy(server: UUID?, scope: Scope) -> Bool {
        busy.contains(Key(server: server, scope: scope))
    }

    public var isIdle: Bool { busy.isEmpty }
}

/// Overview reading order and width handling.
public enum OverviewSection: Hashable, CaseIterable, Sendable {
    case connection, exception, metrics, trend, storage, alerts, tools, fleet, footer
}

public enum OverviewColumns: Equatable, Sendable {
    case single
    case split(readings: Double, trends: Double)
}

public enum OverviewLayoutPolicy {
    public static let outerMargin: Double = 16
    public static let gutter: Double = 12
    public static let splitThreshold: Double = 600
    /// Share of the usable width given to readings: 248 of 556 at 600 pt.
    static let readingsShare: Double = 248.0 / 556.0

    /// Readings, trend, then storage and alerts, before routine tool and fleet detail.
    public static func order(hasException: Bool) -> [OverviewSection] {
        var sections: [OverviewSection] = [.connection]
        if hasException { sections.append(.exception) }
        sections += [.metrics, .trend, .storage, .alerts, .tools, .fleet, .footer]
        return sections
    }

    /// Two columns only when there is room and no control needs the full width (large text, long labels).
    public static func columns(contentWidth: Double, needsFullWidth: Bool) -> OverviewColumns {
        guard !needsFullWidth, contentWidth >= splitThreshold else { return .single }
        let usable = contentWidth - 2 * outerMargin - gutter
        let readings = (usable * readingsShare).rounded()
        return .split(readings: readings, trends: usable - readings)
    }
}

/// Chooses which generated icon raster to show: the smallest that covers the display size, so 88 to 90 pt
/// artwork is not upscaled from a small file; otherwise the largest available.
public enum AppIconRenditionPolicy {
    public struct Candidate: Equatable, Sendable {
        public let name: String
        public let pixelWidth: Int
        public init(name: String, pixelWidth: Int) {
            self.name = name
            self.pixelWidth = pixelWidth
        }
    }

    public static func best(from candidates: [Candidate], pointSize: Double, scale: Double) -> Candidate? {
        let usable = candidates.filter { $0.pixelWidth > 0 }
        let target = Int((pointSize * max(scale, 1)).rounded(.up))
        if let covering = usable.filter({ $0.pixelWidth >= target }).min(by: { $0.pixelWidth < $1.pixelWidth }) {
            return covering
        }
        return usable.max(by: { $0.pixelWidth < $1.pixelWidth })
    }
}

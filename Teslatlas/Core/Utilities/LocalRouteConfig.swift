import Foundation
import MapKit

struct LocalRouteRegionKey: Hashable, Sendable {
    let centerLat: Int
    let centerLon: Int
    let spanLat: Int
    let spanLon: Int
}

enum LocalRouteQuality: Sendable {
    case fast
    case full
}

struct LocalRouteRenderConfig: Sendable {
    let maxDrives: Int
    let maxPoints: Int
    let minDistanceMeters: Double
}

enum LocalRouteConfig {
    nonisolated static func limits(for span: MKCoordinateSpan) -> (maxDrives: Int, maxPoints: Int) {
        let delta = max(span.latitudeDelta, span.longitudeDelta)
        switch delta {
        case let value where value < 0.12:
            return (maxDrives: 160, maxPoints: 900)
        case let value where value < 0.2:
            return (maxDrives: 140, maxPoints: 750)
        case let value where value < 0.35:
            return (maxDrives: 120, maxPoints: 600)
        default:
            return (maxDrives: 100, maxPoints: 450)
        }
    }

    nonisolated static func minDistanceMeters(for span: MKCoordinateSpan) -> Double {
        let delta = max(span.latitudeDelta, span.longitudeDelta)
        let viewMeters = delta * 111_000.0
        let target = viewMeters / 160.0
        return min(1_500.0, max(5.0, target))
    }

    nonisolated static func minDistanceBucket(for meters: Double) -> Int {
        let bucket = Int((meters / 25.0).rounded()) * 25
        return max(25, bucket)
    }

    nonisolated static func regionKey(for region: MKCoordinateRegion) -> LocalRouteRegionKey {
        let delta = max(region.span.latitudeDelta, region.span.longitudeDelta)
        let step = max(0.02, delta / 6.0)
        let centerLat = Int((region.center.latitude / step).rounded())
        let centerLon = Int((region.center.longitude / step).rounded())
        let spanLat = Int((region.span.latitudeDelta / step).rounded())
        let spanLon = Int((region.span.longitudeDelta / step).rounded())
        return LocalRouteRegionKey(
            centerLat: centerLat,
            centerLon: centerLon,
            spanLat: spanLat,
            spanLon: spanLon
        )
    }

    nonisolated static func cacheKey(for key: LocalRouteRegionKey) -> String {
        "c\(key.centerLat)-\(key.centerLon)-s\(key.spanLat)-\(key.spanLon)"
    }

    nonisolated static func bounds(for region: MKCoordinateRegion, padding: Double = 1.35) -> GeoBounds {
        let latSpan = region.span.latitudeDelta * padding
        let lonSpan = region.span.longitudeDelta * padding
        let minLat = region.center.latitude - (latSpan / 2.0)
        let maxLat = region.center.latitude + (latSpan / 2.0)
        let minLon = region.center.longitude - (lonSpan / 2.0)
        let maxLon = region.center.longitude + (lonSpan / 2.0)
        return GeoBounds(minLatitude: minLat, maxLatitude: maxLat, minLongitude: minLon, maxLongitude: maxLon)
    }

    nonisolated static func renderConfig(
        for span: MKCoordinateSpan,
        spanDays: Int,
        quality: LocalRouteQuality
    ) -> LocalRouteRenderConfig {
        let base = limits(for: span)
        let delta = max(span.latitudeDelta, span.longitudeDelta)

        let scale: Double
        switch spanDays {
        case 0..<90:
            scale = 1.0
        case 90..<180:
            scale = 0.9
        case 180..<365:
            scale = 0.75
        default:
            scale = 0.65
        }

        let spanScale: Double
        switch delta {
        case let value where value > 0.9:
            spanScale = 0.65
        case let value where value > 0.6:
            spanScale = 0.78
        case let value where value > 0.35:
            spanScale = 0.9
        case let value where value > 0.2:
            spanScale = 1.0
        default:
            spanScale = 1.05
        }

        let combinedScale = scale * spanScale
        var maxDrives = max(40, Int(Double(base.maxDrives) * combinedScale))
        var maxPoints = max(240, Int(Double(base.maxPoints) * combinedScale))

        if spanDays >= 180 {
            if delta <= 0.2 {
                maxDrives = max(maxDrives, 180)
                maxPoints = max(maxPoints, 800)
            } else if delta <= 0.35 {
                maxDrives = max(maxDrives, 150)
                maxPoints = max(maxPoints, 700)
            } else if delta <= 0.6 {
                maxDrives = max(maxDrives, 130)
                maxPoints = max(maxPoints, 600)
            } else if delta <= 0.9 {
                maxDrives = max(maxDrives, 110)
                maxPoints = max(maxPoints, 520)
            }
        } else if spanDays >= 90 {
            if delta <= 0.2 {
                maxDrives = max(maxDrives, 160)
                maxPoints = max(maxPoints, 750)
            } else if delta <= 0.35 {
                maxDrives = max(maxDrives, 130)
                maxPoints = max(maxPoints, 650)
            }
        }

        var minDistanceMeters = minDistanceMeters(for: span)
        if spanDays >= 180 {
            if delta <= 0.2 {
                minDistanceMeters *= 0.75
            } else if delta <= 0.35 {
                minDistanceMeters *= 0.85
            } else if delta <= 0.6 {
                minDistanceMeters *= 0.95
            }
        } else if spanDays >= 90 {
            if delta <= 0.2 {
                minDistanceMeters *= 0.85
            } else if delta <= 0.35 {
                minDistanceMeters *= 0.92
            }
        }
        minDistanceMeters = max(60.0, minDistanceMeters)

        let fullConfig = LocalRouteRenderConfig(
            maxDrives: maxDrives,
            maxPoints: maxPoints,
            minDistanceMeters: minDistanceMeters
        )

        switch quality {
        case .full:
            return fullConfig
        case .fast:
            let driveScale = spanDays >= 180 ? 0.45 : 0.55
            let pointScale = spanDays >= 180 ? 0.45 : 0.6
            let minDistanceMultiplier = spanDays >= 180 ? 1.8 : 1.5
            let fastMaxDrives = max(30, Int(Double(fullConfig.maxDrives) * driveScale))
            let fastMaxPoints = max(200, Int(Double(fullConfig.maxPoints) * pointScale))
            let fastMinDistance = max(80.0, fullConfig.minDistanceMeters * minDistanceMultiplier)
            return LocalRouteRenderConfig(
                maxDrives: fastMaxDrives,
                maxPoints: fastMaxPoints,
                minDistanceMeters: fastMinDistance
            )
        }
    }
}

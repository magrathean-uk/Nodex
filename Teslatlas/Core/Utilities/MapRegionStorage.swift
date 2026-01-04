import Foundation
import MapKit

struct StoredMapRegion: Codable {
    let centerLat: Double
    let centerLon: Double
    let spanLat: Double
    let spanLon: Double
    let timestamp: TimeInterval
}

enum MapRegionStorage {
    static let tripsTraceScope = "trips.trace"
    static let defaultTTL: TimeInterval = 30 * 24 * 60 * 60

    static func save(
        region: MKCoordinateRegion,
        scope: String,
        carId: Int,
        spanDays: Int
    ) {
        guard region.span.latitudeDelta > 0, region.span.longitudeDelta > 0 else { return }
        let payload = StoredMapRegion(
            centerLat: region.center.latitude,
            centerLon: region.center.longitude,
            spanLat: region.span.latitudeDelta,
            spanLon: region.span.longitudeDelta,
            timestamp: Date().timeIntervalSince1970
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        UserDefaults.standard.set(data, forKey: key(scope: scope, carId: carId, spanDays: spanDays))
    }

    static func load(
        scope: String,
        carId: Int,
        spanDays: Int,
        ttl: TimeInterval = defaultTTL
    ) -> MKCoordinateRegion? {
        guard let data = UserDefaults.standard.data(forKey: key(scope: scope, carId: carId, spanDays: spanDays)),
              let payload = try? JSONDecoder().decode(StoredMapRegion.self, from: data) else {
            return nil
        }
        let age = Date().timeIntervalSince1970 - payload.timestamp
        guard age <= ttl else { return nil }
        let center = CLLocationCoordinate2D(latitude: payload.centerLat, longitude: payload.centerLon)
        let span = MKCoordinateSpan(latitudeDelta: payload.spanLat, longitudeDelta: payload.spanLon)
        return MKCoordinateRegion(center: center, span: span)
    }

    private static func key(scope: String, carId: Int, spanDays: Int) -> String {
        "mapRegion.\(scope).\(carId).\(spanDays)"
    }
}

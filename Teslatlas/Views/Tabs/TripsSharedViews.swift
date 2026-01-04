//
//  TripsSharedViews.swift
//  Teslatlas
//
//  Shared Trips tab views and helpers.
//

import SwiftUI
import Charts
import MapKit

// MARK: - Disabled Map View

struct TripsMapDisabledView: View {
    var body: some View {
        ContentUnavailableView(
            "Map view available up to 30 days",
            systemImage: "map",
            description: Text("Longer ranges are disabled to avoid draining the phone battery.")
        )
    }
}

// MARK: - Time Spent Chart

struct TimeSpentChart: View {
    let tripSummary: TripSummary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    var data: [(String, Double, Color)] {
        [
            (String(localized: "Driving", locale: AppLocalization.locale), tripSummary.totalDrivingSeconds, .drivingBlue),
            (String(localized: "AC Charging", locale: AppLocalization.locale), tripSummary.totalChargingACSeconds, .chargingGreen),
            (String(localized: "DC Charging", locale: AppLocalization.locale), tripSummary.totalChargingDCSeconds, .yellow),
            (String(localized: "Parked", locale: AppLocalization.locale), tripSummary.totalParkedSeconds, .parkedGray)
        ]
    }
    
    var body: some View {
        if data.allSatisfy({ $0.1 <= 0 }) {
            ContentUnavailableView("No Time Data", systemImage: "clock", description: Text("Drive and charge time will appear here after syncing."))
                .frame(height: 180)
        } else {
            Chart(data, id: \.0) { category, seconds, color in
                SectorMark(
                    angle: .value("Time", max(seconds, 0)),
                    innerRadius: .ratio(0.5),
                    angularInset: 2
                )
                .foregroundStyle(color)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.45), value: tripSummary.totalDrivingSeconds)
            .animation(reduceMotion ? nil : .snappy(duration: 0.45), value: tripSummary.totalChargingACSeconds)
            .animation(reduceMotion ? nil : .snappy(duration: 0.45), value: tripSummary.totalChargingDCSeconds)
            .animation(reduceMotion ? nil : .snappy(duration: 0.45), value: tripSummary.totalParkedSeconds)
        }
    }
}

struct TimeSpentLegend: View {
    let tripSummary: TripSummary
    
    private var totalSeconds: Double {
        tripSummary.totalDrivingSeconds + tripSummary.totalChargingACSeconds + tripSummary.totalChargingDCSeconds + tripSummary.totalParkedSeconds
    }
    
    var body: some View {
        VStack(spacing: 8) {
            TimeSpentRow(label: String(localized: "Driving", locale: AppLocalization.locale), seconds: tripSummary.totalDrivingSeconds, total: totalSeconds, color: .drivingBlue)
            TimeSpentRow(label: String(localized: "AC Charging", locale: AppLocalization.locale), seconds: tripSummary.totalChargingACSeconds, total: totalSeconds, color: .chargingGreen)
            TimeSpentRow(label: String(localized: "DC Charging", locale: AppLocalization.locale), seconds: tripSummary.totalChargingDCSeconds, total: totalSeconds, color: .yellow)
            TimeSpentRow(label: String(localized: "Parked", locale: AppLocalization.locale), seconds: tripSummary.totalParkedSeconds, total: totalSeconds, color: .parkedGray)
        }
    }
}

struct TimeSpentRow: View {
    let label: String
    let seconds: Double
    let total: Double
    let color: Color
    
    var percentage: Double {
        guard total > 0 else { return 0 }
        return (seconds / total) * 100.0
    }
    
    var body: some View {
        HStack {
            Circle()
                .fill(color)
                .frame(width: 12, height: 12)
            
            Text(label)
                .font(.subheadline)
            
            Spacer()
            
            Text(UnitsPreference.shared.formatDuration(seconds))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            
            Text(String(format: String(localized: "Percent One Decimal Parens", locale: AppLocalization.locale), locale: AppLocalization.locale, percentage))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - View Model

@MainActor
@Observable
class TripsViewModel {
    var tripSummary: TripSummary
    var locationStats: LocationStats
    var routeHighlight: String?
    private var updateToken = 0
    private var updateTask: Task<Void, Never>?
    
    init() {
        let now = Date()
        tripSummary = TripSummary(
            periodStart: now,
            periodEnd: now,
            totalDistanceKm: 0,
            totalDrivingSeconds: 0,
            totalChargingACSeconds: 0,
            totalChargingDCSeconds: 0,
            totalParkedSeconds: 0,
            avgSpeedKph: 0,
            avgSpeedExcludingBreaks: 0,
            netConsumptionWhPerKm: 0,
            grossConsumptionWhPerKm: 0,
            totalEnergyUsedKWh: 0,
            totalEnergyAddedKWh: 0,
            numberOfDrives: 0,
            numberOfCharges: 0
        )

        locationStats = LocationStats(
            numberOfAddresses: 0,
            numberOfCities: 0,
            numberOfStates: 0,
            numberOfCountries: 0,
            topCities: [],
            recentVisits: []
        )
        routeHighlight = nil
    }
    
    func update(drives: [DriveEntity], charges: [ChargeSessionEntity], car: CarEntity?, range: TripsTimeRange) {
        let now = Date()
        let cutoff: Date? = range.days.flatMap { days in
            Calendar.current.date(byAdding: .day, value: -days, to: now)
        }

        let filteredDrives = drives.filter { drive in
            guard let cutoff else { return true }
            return drive.startDate >= cutoff
        }
        let filteredCharges = charges.filter { charge in
            guard let cutoff else { return true }
            return charge.startDate >= cutoff
        }

        let periodStart = cutoff ?? [filteredDrives.last?.startDate, filteredCharges.last?.startDate].compactMap { $0 }.min() ?? now
        update(drives: filteredDrives, charges: filteredCharges, car: car, periodStart: periodStart, periodEnd: now)
    }

    func update(drives: [DriveEntity], charges: [ChargeSessionEntity], car: CarEntity?, periodStart: Date, periodEnd: Date) {
        updateTask?.cancel()
        updateToken &+= 1
        let token = updateToken

        let carEfficiencyWhPerKm = car?.efficiencyWhPerKm ?? 0
        let driveDomains = drives.map { $0.toDomain() }
        let chargeDomains = charges.map { $0.toDomain() }

        let locale = AppLocalization.locale
        updateTask = Task { [driveDomains, chargeDomains, locale] in
            let result = await Self.computeAsync(
                driveDomains: driveDomains,
                chargeDomains: chargeDomains,
                carEfficiencyWhPerKm: carEfficiencyWhPerKm,
                periodStart: periodStart,
                periodEnd: periodEnd,
                locale: locale
            )
            guard !Task.isCancelled, token == updateToken else { return }
            tripSummary = result.tripSummary
            locationStats = result.locationStats
            routeHighlight = result.routeHighlight
        }
    }

    private struct ComputationResult {
        let tripSummary: TripSummary
        let locationStats: LocationStats
        let routeHighlight: String?
    }

    private static func computeAsync(
        driveDomains: [Drive],
        chargeDomains: [ChargeSession],
        carEfficiencyWhPerKm: Double,
        periodStart: Date,
        periodEnd: Date,
        locale: Locale
    ) async -> ComputationResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = computeResult(
                    driveDomains: driveDomains,
                    chargeDomains: chargeDomains,
                    carEfficiencyWhPerKm: carEfficiencyWhPerKm,
                    periodStart: periodStart,
                    periodEnd: periodEnd,
                    locale: locale
                )
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func computeResult(
        driveDomains: [Drive],
        chargeDomains: [ChargeSession],
        carEfficiencyWhPerKm: Double,
        periodStart: Date,
        periodEnd: Date,
        locale: Locale
    ) -> ComputationResult {
        var totalDistanceKm = 0.0
        var totalDrivingSeconds = 0.0
        var totalEnergyUsedKWh = 0.0

        for drive in driveDomains {
            totalDistanceKm += drive.distanceKm
            totalDrivingSeconds += drive.durationSeconds
            let base = drive.energyUsedKWh ?? (carEfficiencyWhPerKm > 0 ? (drive.distanceKm * carEfficiencyWhPerKm) / 1000.0 : 0)
            totalEnergyUsedKWh += base
        }

        var totalChargingACSeconds = 0.0
        var totalChargingDCSeconds = 0.0
        var totalEnergyAddedKWh = 0.0

        for charge in chargeDomains {
            totalEnergyAddedKWh += charge.energyAddedKWh
            if charge.isDC {
                totalChargingDCSeconds += charge.durationSeconds
            } else {
                totalChargingACSeconds += charge.durationSeconds
            }
        }
        
        let avgSpeed = totalDrivingSeconds > 0 ? totalDistanceKm / (totalDrivingSeconds / 3600) : 0
        let netConsumption = totalDistanceKm > 0 ? (totalEnergyUsedKWh * 1000) / totalDistanceKm : 0
        let grossConsumption = totalDistanceKm > 0 ? (totalEnergyAddedKWh * 1000) / totalDistanceKm : 0

        let windowSeconds = max(0, periodEnd.timeIntervalSince(periodStart))
        let totalParkedSeconds = max(0, windowSeconds - totalDrivingSeconds - totalChargingACSeconds - totalChargingDCSeconds)
        
        let tripSummary = TripSummary(
            periodStart: periodStart,
            periodEnd: periodEnd,
            totalDistanceKm: totalDistanceKm,
            totalDrivingSeconds: totalDrivingSeconds,
            totalChargingACSeconds: totalChargingACSeconds,
            totalChargingDCSeconds: totalChargingDCSeconds,
            totalParkedSeconds: totalParkedSeconds,
            avgSpeedKph: avgSpeed,
            avgSpeedExcludingBreaks: avgSpeed,
            netConsumptionWhPerKm: netConsumption,
            grossConsumptionWhPerKm: grossConsumption,
            totalEnergyUsedKWh: totalEnergyUsedKWh,
            totalEnergyAddedKWh: totalEnergyAddedKWh,
            numberOfDrives: driveDomains.count,
            numberOfCharges: chargeDomains.count
        )
        
        var addressCount = 0
        var cities: Set<String> = []
        var states: Set<String> = []
        var countries: Set<String> = []
        var cityFrequency: [String: Int] = [:]

        for drive in driveDomains {
            for address in [drive.startAddress, drive.endAddress].compactMap({ $0 }) {
                addressCount += 1
                let components = parseAddress(address)
                if let state = components.state { states.insert(state) }
                if let country = components.country { countries.insert(country) }
            }
        }

        let sortedDrives = driveDomains.sorted { $0.startDate < $1.startDate }
        for index in 0..<sortedDrives.count {
            guard index + 1 < sortedDrives.count else { continue }
            let drive = sortedDrives[index]
            let nextStart = sortedDrives[index + 1].startDate
            let dwell = max(0, nextStart.timeIntervalSince(drive.endDate))
            guard dwell >= 3600 else { continue }
            guard let endAddress = drive.endAddress else { continue }
            let components = parseAddress(endAddress)
            guard let city = components.city else { continue }
            cities.insert(city)
            cityFrequency[city, default: 0] += 1
        }

        let topCities = cityFrequency
            .sorted { $0.value > $1.value }
            .map { CityCount(city: $0.key, count: $0.value) }

        let visits: [LocationVisit] = driveDomains.prefix(8).map { drive in
            let address = drive.startAddress ?? String(localized: "Unknown", locale: locale)
            let parsed = drive.startAddress.map(parseAddress) ?? (city: nil, state: nil, country: nil)
            return LocationVisit(
                id: UUID(),
                timestamp: drive.startDate,
                carId: drive.carId,
                address: drive.startGeofence ?? address,
                geofence: drive.startGeofence,
                city: parsed.city,
                state: parsed.state,
                country: parsed.country,
                latitude: nil,
                longitude: nil
            )
        }

        let locationStats = LocationStats(
            numberOfAddresses: addressCount,
            numberOfCities: cities.count,
            numberOfStates: states.count,
            numberOfCountries: countries.count,
            topCities: topCities,
            recentVisits: visits
        )
        
        let routeHighlight: String?
        if let latest = driveDomains.first {
            let start = latest.startGeofence ?? latest.startAddress ?? String(localized: "Start", locale: locale)
            let end = latest.endGeofence ?? latest.endAddress ?? String(localized: "End", locale: locale)
            routeHighlight = "\(start) \(AppLocalization.directionalArrow) \(end)"
        } else {
            routeHighlight = nil
        }

        return ComputationResult(
            tripSummary: tripSummary,
            locationStats: locationStats,
            routeHighlight: routeHighlight
        )
    }

    private nonisolated static func parseAddress(_ address: String) -> (city: String?, state: String?, country: String?) {
        let parts = address
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return (nil, nil, nil) }

        let country = parts.last ?? ""
        let countryLower = country.lowercased()
        let countryValue: String? = country.isEmpty ? nil : country
        let isUK = countryLower.contains("united kingdom")
            || countryLower.contains("great britain")
            || countryLower == "uk"
            || countryLower == "gb"
            || countryLower.contains("england")
            || countryLower.contains("scotland")
            || countryLower.contains("wales")
            || countryLower.contains("northern ireland")
        if parts.count >= 4 {
            let state = isUK ? nil : parts[parts.count - 2]
            let city = parts[parts.count - 3]
            return (city, state, countryValue)
        }
        if parts.count == 3 {
            // common: road, city, country
            return (parts[1], nil, countryValue)
        }
        if parts.count == 2 {
            return (parts[0], nil, countryValue)
        }
        return (parts[0], nil, countryValue)
    }
}

// MARK: - Trips Raw Routes Map

struct TripsRawRoutesMap: View {
    let drives: [DriveEntity]
    @State private var position: MapCameraPosition = .automatic
    @State private var polylines: [MKPolyline] = []
    @State private var lastFittedKey: Int?
    @State private var rebuildTask: Task<Void, Never>?
    @State private var hasUserInteracted = false
    @State private var mapSpan = MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)
    @State private var isInteracting = false

    private var maxRenderedRoutes: Int {
        let delta = max(mapSpan.latitudeDelta, mapSpan.longitudeDelta)
        switch delta {
        case let value where value > 8.0:
            return 120
        case let value where value > 4.0:
            return 200
        case let value where value > 1.5:
            return 320
        case let value where value > 0.7:
            return 480
        default:
            return 600
        }
    }

    private var lineWidth: CGFloat {
        let delta = max(mapSpan.latitudeDelta, mapSpan.longitudeDelta)
        switch delta {
        case let value where value > 8.0:
            return 2.0
        case let value where value > 4.0:
            return 2.6
        case let value where value > 1.5:
            return 3.1
        case let value where value > 0.7:
            return 3.6
        default:
            return 4.0
        }
    }

    private var drivesKey: Int {
        var hasher = Hasher()
        hasher.combine(maxRenderedRoutes)
        for drive in drives.prefix(maxRenderedRoutes) {
            hasher.combine(drive.id)
            hasher.combine(drive.encodedPolyline?.count ?? 0)
        }
        return hasher.finalize()
    }

    var body: some View {
        Map(position: $position) {
            if !isInteracting {
                ForEach(polylines.indices, id: \.self) { idx in
                    MapPolyline(polylines[idx])
                        .stroke(
                            Color.blue.opacity(0.4),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                        )
                }
            }
        }
        .onMapCameraChange(frequency: .continuous) { _ in
            if !isInteracting {
                isInteracting = true
            }
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            hasUserInteracted = true
            isInteracting = false
            mapSpan = context.region.span
        }
        .task(id: drivesKey) {
            rebuildTask?.cancel()
            let task = Task { await rebuildOverlays() }
            rebuildTask = task
            await task.value
        }
        .clipped()
    }

    @MainActor
    private func rebuildOverlays() async {
        guard !Task.isCancelled else { return }
        let inputs: [(Int, String)] = drives
            .prefix(maxRenderedRoutes)
            .compactMap { drive in
                guard let data = drive.encodedPolyline,
                      let encoded = String(data: data, encoding: .utf8),
                      !encoded.isEmpty else { return nil }
                return (drive.id, encoded)
            }

        guard !inputs.isEmpty else {
            polylines = []
            return
        }

        let decoded = await Task.detached(priority: .utility) {
            inputs.compactMap { _, encoded -> MKPolyline? in
                let points = Drive.decodePolylinePoints(encoded)
                guard points.count > 1 else { return nil }
                let coords = points.map { CLLocationCoordinate2D(latitude: $0.x, longitude: $0.y) }
                return MKPolyline(coordinates: coords, count: coords.count)
            }
        }.value

        guard !Task.isCancelled else { return }
        polylines = decoded

        let unionRect = decoded.reduce(MKMapRect.null) { rect, polyline in
            rect.isNull ? polyline.boundingMapRect : rect.union(polyline.boundingMapRect)
        }

        guard !unionRect.isNull, lastFittedKey != drivesKey else { return }
        if !hasUserInteracted {
            withAnimation(.easeInOut) {
                position = .rect(unionRect)
            }
        }
        lastFittedKey = drivesKey
    }
}

// MARK: - Trips Year Trace Map

struct TripsRangeTraceMap: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    let from: Date
    let to: Date
    let onLoadingChange: ((UUID, Bool) -> Void)?
    let onSegmentsReady: ((UUID, Int) -> Void)?

    @State private var cameraTargetRect: MKMapRect?
    @State private var routeSegments: [AggregatedRouteSegment] = []
    @State private var mapSpan: MKCoordinateSpan
    @State private var lineScale: CGFloat = 1.0
    @State private var lodTask: Task<Void, Never>?
    @State private var hasFittedCamera = false
    @State private var localPolylines: [MKPolyline] = []
    @State private var localTask: Task<Void, Never>?
    @State private var fastLocalTask: Task<Void, Never>?
    @State private var prefetchTask: Task<Void, Never>?
    @State private var saveRegionTask: Task<Void, Never>?
    @State private var localRegionKey: LocalRouteRegionKey?
    @State private var isInteracting = false
    @State private var lastLocalRoutesUpdate: Date = .distantPast
    @State private var localOverlayQuality: LocalRouteQuality = .full
    @State private var hasPrefetchedSavedRegion = false
    @State private var hasAppliedSavedRegion = false
    private let spanDays: Int
    private var selectedCarId: Int {
        UserDefaults.standard.integer(forKey: "selectedCarId")
    }

    init(
        from: Date,
        to: Date,
        onLoadingChange: ((UUID, Bool) -> Void)?,
        onSegmentsReady: ((UUID, Int) -> Void)?
    ) {
        self.from = from
        self.to = to
        self.onLoadingChange = onLoadingChange
        self.onSegmentsReady = onSegmentsReady
        let days = max(1, Calendar.current.dateComponents([.day], from: from, to: to).day ?? 0)
        spanDays = days
        let initialDelta: CLLocationDegrees
        switch days {
        case 0..<90:
            initialDelta = 1.0
        case 90..<180:
            initialDelta = 4.0
        case 180..<365:
            initialDelta = 6.0
        default:
            initialDelta = 9.0
        }
        _mapSpan = State(initialValue: MKCoordinateSpan(latitudeDelta: initialDelta, longitudeDelta: initialDelta))
    }

    private var localZoomThreshold: Double {
        switch spanDays {
        case 0..<60:
            return 1.8
        case 60..<180:
            return 1.5
        default:
            return 1.2
        }
    }

    private var showLocalRoutes: Bool {
        max(mapSpan.latitudeDelta, mapSpan.longitudeDelta) <= localZoomThreshold
    }

    private var showGlobalRoutes: Bool {
        if showLocalRoutes {
            return localPolylines.isEmpty
        }
        return true
    }

    private var showLocalOverlay: Bool {
        showLocalRoutes && !localPolylines.isEmpty
    }

    private var localLineWidth: CGFloat {
        let delta = max(mapSpan.latitudeDelta, mapSpan.longitudeDelta)
        switch delta {
        case let value where value < 0.12:
            return 5.2
        case let value where value < 0.2:
            return 4.6
        case let value where value < 0.3:
            return 4.1
        default:
            return 3.7
        }
    }

    var body: some View {
        TripsMKMapView(
            cameraTargetRect: cameraTargetRect,
            routeSegments: showGlobalRoutes ? routeSegments : [],
            localPolylines: localPolylines,
            onCameraChange: { region in
                isInteracting = false
                mapSpan = region.span
                scheduleLodUpdate()
                scheduleRegionPersistence(region: region)
                scheduleLocalRoutesUpdate(region: region)
            }
        )
        .task(id: "\(from.timeIntervalSince1970)-\(to.timeIntervalSince1970)") {
            await load()
        }
    }

    @MainActor
    private func load() async {
        guard let syncManager = appEnvironment.syncManager else { return }

        hasAppliedSavedRegion = false
        applySavedRegionIfAvailable()
        prefetchSavedRegionIfNeeded()

        let loadId = UUID()
        await Task.yield()

        let config = lodConfig(for: mapSpan, spanDays: spanDays)
        lineScale = config.lineScale
        let carId = UserDefaults.standard.integer(forKey: "selectedCarId")
        let cacheKey = TraceRenderCacheKey(
            carId: carId,
            from: from,
            to: to,
            gridMeters: config.gridMeters,
            maxSegments: config.maxSegments
        )
        if let cached = await TraceRenderCache.shared.value(for: cacheKey) {
            routeSegments = cached.segments
            onSegmentsReady?(loadId, cached.segments.count)
            fitCamera(using: cached.unionRect)
            return
        }
        onLoadingChange?(loadId, true)
        defer { onLoadingChange?(loadId, false) }
        do {
            let segments = try await syncManager.fetchDrivingTraceSegments(
                from: from,
                to: to,
                gridMeters: config.gridMeters,
                maxSegments: config.maxSegments
            )
            if !hasAppliedSavedRegion {
                hasFittedCamera = false
            }
            let renderData = await Task.detached(priority: .utility) { [segments] in
                buildRenderData(from: segments)
            }.value
            if !renderData.segments.isEmpty || routeSegments.isEmpty {
                routeSegments = renderData.segments
            }
            await TraceRenderCache.shared.store(renderData, for: cacheKey)
            onSegmentsReady?(loadId, renderData.segments.count)
            fitCamera(using: renderData.unionRect)
        } catch {
            if routeSegments.isEmpty {
                onSegmentsReady?(loadId, 0)
            } else {
                onSegmentsReady?(loadId, routeSegments.count)
            }
        }
    }

    @MainActor
    private func fitCamera(using unionRect: MKMapRect) {
        guard !unionRect.isNull else { return }
        guard !hasFittedCamera else { return }
        cameraTargetRect = unionRect
        hasFittedCamera = true
    }

    @MainActor
    private func applySavedRegionIfAvailable() {
        guard !hasFittedCamera else { return }
        guard let savedRegion = MapRegionStorage.load(
            scope: MapRegionStorage.tripsTraceScope,
            carId: selectedCarId,
            spanDays: spanDays
        ) else { return }
        let rect = mapRect(for: savedRegion)
        guard !rect.isNull else { return }
        mapSpan = savedRegion.span
        cameraTargetRect = rect
        hasFittedCamera = true
        hasAppliedSavedRegion = true
    }

    @MainActor
    private func prefetchSavedRegionIfNeeded() {
        guard !hasPrefetchedSavedRegion else { return }
        guard appEnvironment.hasCompletedOnboarding else { return }
        guard let savedRegion = MapRegionStorage.load(
            scope: MapRegionStorage.tripsTraceScope,
            carId: selectedCarId,
            spanDays: spanDays
        ) else { return }
        hasPrefetchedSavedRegion = true
        prefetchTask?.cancel()

        let regions = neighboringRegions(for: savedRegion)
        let fullConfig = LocalRouteConfig.renderConfig(
            for: savedRegion.span,
            spanDays: spanDays,
            quality: .full
        )
        let fastConfig = LocalRouteConfig.renderConfig(
            for: savedRegion.span,
            spanDays: spanDays,
            quality: .fast
        )
        let fromDate = from
        let toDate = to
        let syncManager = appEnvironment.syncManager
        prefetchTask = Task(priority: .utility) {
            guard let syncManager else { return }
            await prefetchLocalRoutes(
                syncManager: syncManager,
                regions: regions,
                from: fromDate,
                to: toDate,
                fullConfig: fullConfig,
                fastConfig: fastConfig
            )
        }
    }

    private func scheduleRegionPersistence(region: MKCoordinateRegion) {
        saveRegionTask?.cancel()
        let regionCopy = region
        let carId = selectedCarId
        let spanDays = spanDays
        saveRegionTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            MapRegionStorage.save(
                region: regionCopy,
                scope: MapRegionStorage.tripsTraceScope,
                carId: carId,
                spanDays: spanDays
            )
        }
    }

    private func neighboringRegions(for region: MKCoordinateRegion) -> [MKCoordinateRegion] {
        let latStep = region.span.latitudeDelta * 0.65
        let lonStep = region.span.longitudeDelta * 0.65
        let offsets: [(Double, Double)] = [
            (0.0, 0.0),
            (latStep, 0.0),
            (-latStep, 0.0),
            (0.0, lonStep),
            (0.0, -lonStep)
        ]
        var regions: [MKCoordinateRegion] = []
        var seen: Set<LocalRouteRegionKey> = []
        for (latOffset, lonOffset) in offsets {
            let lat = min(85.0, max(-85.0, region.center.latitude + latOffset))
            let lon = min(180.0, max(-180.0, region.center.longitude + lonOffset))
            let candidate = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                span: region.span
            )
            let key = LocalRouteConfig.regionKey(for: candidate)
            if seen.insert(key).inserted {
                regions.append(candidate)
            }
        }
        return regions
    }

    private func mapRect(for region: MKCoordinateRegion) -> MKMapRect {
        let halfLat = region.span.latitudeDelta / 2.0
        let halfLon = region.span.longitudeDelta / 2.0
        let topLeft = CLLocationCoordinate2D(
            latitude: region.center.latitude + halfLat,
            longitude: region.center.longitude - halfLon
        )
        let bottomRight = CLLocationCoordinate2D(
            latitude: region.center.latitude - halfLat,
            longitude: region.center.longitude + halfLon
        )
        let a = MKMapPoint(topLeft)
        let b = MKMapPoint(bottomRight)
        let minX = min(a.x, b.x)
        let minY = min(a.y, b.y)
        let maxX = max(a.x, b.x)
        let maxY = max(a.y, b.y)
        return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func prefetchLocalRoutes(
        syncManager: SyncManager,
        regions: [MKCoordinateRegion],
        from: Date,
        to: Date,
        fullConfig: LocalRouteRenderConfig,
        fastConfig: LocalRouteRenderConfig
    ) async {
        guard let firstRegion = regions.first else { return }
        await prefetchLocalRouteRender(
            syncManager: syncManager,
            region: firstRegion,
            from: from,
            to: to,
            config: fastConfig
        )
        await prefetchLocalRouteRender(
            syncManager: syncManager,
            region: firstRegion,
            from: from,
            to: to,
            config: fullConfig
        )
        for region in regions.dropFirst() {
            if Task.isCancelled { return }
            await prefetchLocalRouteRender(
                syncManager: syncManager,
                region: region,
                from: from,
                to: to,
                config: fastConfig
            )
            await Task.yield()
        }
    }

    private func prefetchLocalRouteRender(
        syncManager: SyncManager,
        region: MKCoordinateRegion,
        from: Date,
        to: Date,
        config: LocalRouteRenderConfig
    ) async {
        let bounds = LocalRouteConfig.bounds(for: region).clamped()
        let regionKey = LocalRouteConfig.regionKey(for: region)
        let cacheKey = LocalRouteConfig.cacheKey(for: regionKey)
        _ = try? await syncManager.fetchLocalRouteRender(
            from: from,
            to: to,
            bounds: bounds,
            maxDrives: config.maxDrives,
            maxPoints: config.maxPoints,
            regionKey: cacheKey,
            minDistanceMeters: config.minDistanceMeters
        )
    }

    private func scheduleLodUpdate() {
        lodTask?.cancel()
        let span = mapSpan
        let task = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                lineScale = lodConfig(for: span, spanDays: spanDays).lineScale
            }
        }
        lodTask = task
    }

    @MainActor
    private func scheduleLocalRoutesUpdate(region: MKCoordinateRegion) {
        guard !isInteracting else { return }
        guard showLocalRoutes else {
            localTask?.cancel()
            fastLocalTask?.cancel()
            localRegionKey = nil
            localPolylines = []
            localOverlayQuality = .full
            return
        }
        let now = Date()
        // OPTIMIZED: Reduced throttle intervals for faster response
        // Old: 1.2s/0.7s, New: 0.4s/0.25s (60% reduction)
        let minInterval: TimeInterval = spanDays >= 180 ? 0.4 : 0.25
        let fastMinInterval = minInterval * 0.35
        let elapsed = now.timeIntervalSince(lastLocalRoutesUpdate)
        let throttleDelay = max(0.0, minInterval - elapsed)
        let fastThrottleDelay = max(0.0, fastMinInterval - elapsed)
        let key = LocalRouteConfig.regionKey(for: region)
        if key == localRegionKey, !localPolylines.isEmpty, localOverlayQuality == .full { return }
        lastLocalRoutesUpdate = now
        localRegionKey = key
        localTask?.cancel()
        fastLocalTask?.cancel()

        let bounds = LocalRouteConfig.bounds(for: region).clamped()
        let fullConfig = LocalRouteConfig.renderConfig(
            for: region.span,
            spanDays: spanDays,
            quality: .full
        )
        let fastConfig = LocalRouteConfig.renderConfig(
            for: region.span,
            spanDays: spanDays,
            quality: .fast
        )
        let cacheKey = LocalRouteConfig.cacheKey(for: key)
        // OPTIMIZED: Reduced base delays for faster UI response
        // Old: 0.9s/0.45s, New: 0.15s/0.08s (83% reduction)
        let baseDelay: TimeInterval = spanDays >= 180 ? 0.15 : 0.08
        let fastBaseDelay: TimeInterval = spanDays >= 180 ? 0.05 : 0.03
        let fullDelay: UInt64 = UInt64((baseDelay + throttleDelay) * 1_000_000_000)
        let fastDelay: UInt64 = UInt64((fastBaseDelay + fastThrottleDelay) * 1_000_000_000)
        let fastTask = Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: fastDelay)
            guard !Task.isCancelled else { return }
            await loadLocalRoutes(
                bounds: bounds,
                regionKey: key,
                cacheKey: cacheKey,
                config: fastConfig,
                quality: .fast,
                allowRefresh: false
            )
        }
        let fullTask = Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: fullDelay)
            guard !Task.isCancelled else { return }
            await loadLocalRoutes(
                bounds: bounds,
                regionKey: key,
                cacheKey: cacheKey,
                config: fullConfig,
                quality: .full,
                allowRefresh: true
            )
        }
        fastLocalTask = fastTask
        localTask = fullTask
    }

    private func loadLocalRoutes(
        bounds: GeoBounds,
        regionKey: LocalRouteRegionKey,
        cacheKey: String,
        config: LocalRouteRenderConfig,
        quality: LocalRouteQuality,
        allowRefresh: Bool
    ) async {
        guard let syncManager = appEnvironment.syncManager else { return }
        do {
            let canLoad = await MainActor.run { !isInteracting && localRegionKey == regionKey }
            guard canLoad else { return }
            let result = try await syncManager.fetchLocalRouteRender(
                from: from,
                to: to,
                bounds: bounds,
                maxDrives: config.maxDrives,
                maxPoints: config.maxPoints,
                regionKey: cacheKey,
                minDistanceMeters: config.minDistanceMeters
            )
            if Task.isCancelled { return }
            let polylines = await Task.detached(priority: .utility) {
                buildLocalPolylines(from: result.polylines)
            }.value
            await MainActor.run {
                guard !isInteracting, localRegionKey == regionKey else { return }
                if quality == .fast, localOverlayQuality == .full, !localPolylines.isEmpty {
                    return
                }
                localPolylines = polylines
                localOverlayQuality = quality
            }
            if allowRefresh, result.needsRefresh {
                await refreshLocalRoutes(
                    bounds: bounds,
                    regionKey: regionKey,
                    cacheKey: cacheKey,
                    config: config
                )
            }
        } catch {
            await MainActor.run {
                guard localRegionKey == regionKey else { return }
                if localOverlayQuality != .full {
                    localPolylines = []
                }
            }
        }
    }

    private func refreshLocalRoutes(
        bounds: GeoBounds,
        regionKey: LocalRouteRegionKey,
        cacheKey: String,
        config: LocalRouteRenderConfig
    ) async {
        guard let syncManager = appEnvironment.syncManager else { return }
        if Task.isCancelled { return }
        let canLoad = await MainActor.run { !isInteracting && localRegionKey == regionKey }
        guard canLoad else { return }
        let result = try? await syncManager.fetchLocalRouteRender(
            from: from,
            to: to,
            bounds: bounds,
            maxDrives: config.maxDrives,
            maxPoints: config.maxPoints,
            regionKey: cacheKey,
            minDistanceMeters: config.minDistanceMeters,
            forceRefresh: true
        )
        guard let result else { return }
        if Task.isCancelled { return }
        let polylines = await Task.detached(priority: .utility) {
            buildLocalPolylines(from: result.polylines)
        }.value
        await MainActor.run {
            guard !isInteracting, localRegionKey == regionKey else { return }
            localPolylines = polylines
            localOverlayQuality = .full
        }
    }

    private nonisolated func buildRenderData(from segments: [TraceSegment]) -> RouteRenderData {
        guard !segments.isEmpty else { return RouteRenderData(segments: [], unionRect: .null) }
        let counts = segments.map(\.count)
        let maxCount = counts.max() ?? 1
        let minCount = counts.min() ?? 1
        let logMax = log(Double(maxCount))
        let logMin = log(Double(minCount))
        let logRange = max(0.0001, logMax - logMin)
        let bucketCount = 6

        var buckets = Array(repeating: [BucketSegment](), count: bucketCount)
        for segment in segments {
            let clampedCount = max(1, segment.count)
            let normalized = (log(Double(clampedCount)) - logMin) / logRange
            let bucketIndex = min(bucketCount - 1, max(0, Int(normalized * Double(bucketCount))))
            let start = CLLocationCoordinate2D(latitude: segment.startLatitude, longitude: segment.startLongitude)
            let end = CLLocationCoordinate2D(latitude: segment.endLatitude, longitude: segment.endLongitude)
            buckets[bucketIndex].append(
                BucketSegment(start: start, end: end, startKey: PointKey(start), endKey: PointKey(end))
            )
        }

        var renderSegments: [AggregatedRouteSegment] = []
        renderSegments.reserveCapacity(max(1, segments.count / 3))
        var bounds: MKMapRect = .null

        for index in 0..<bucketCount {
            let bucketSegments = buckets[index]
            guard !bucketSegments.isEmpty else { continue }
            let t = (Double(index) + 0.5) / Double(bucketCount)
            let width = CGFloat(4.8 + (t * 8.0))
            let opacity = 0.32 + (t * 0.5)
            let polylines = buildPolylines(from: bucketSegments)
            for polyline in polylines {
                renderSegments.append(
                    AggregatedRouteSegment(id: UUID(), polyline: polyline, lineWidth: width, opacity: opacity)
                )
                bounds = bounds.isNull ? polyline.boundingMapRect : bounds.union(polyline.boundingMapRect)
            }
        }

        return RouteRenderData(segments: renderSegments, unionRect: paddedRect(for: bounds))
    }

    private nonisolated func buildLocalPolylines(from paths: [[CLLocationCoordinate2D]]) -> [MKPolyline] {
        guard !paths.isEmpty else { return [] }
        var polylines: [MKPolyline] = []
        polylines.reserveCapacity(paths.count)
        for coords in paths where coords.count > 1 {
            polylines.append(MKPolyline(coordinates: coords, count: coords.count))
        }
        return polylines
    }

    private nonisolated func buildPolylines(from segments: [BucketSegment]) -> [MKPolyline] {
        guard !segments.isEmpty else { return [] }
        let maxPointsPerLine = 600
        var outgoing: [PointKey: [Int]] = [:]
        var incomingCount: [PointKey: Int] = [:]
        outgoing.reserveCapacity(max(1, segments.count / 3))
        for (index, segment) in segments.enumerated() {
            outgoing[segment.startKey, default: []].append(index)
            incomingCount[segment.endKey, default: 0] += 1
        }
        var used = Array(repeating: false, count: segments.count)
        var polylines: [MKPolyline] = []
        polylines.reserveCapacity(max(1, segments.count / 6))

        func popNext(from key: PointKey) -> Int? {
            guard var list = outgoing[key] else { return nil }
            while let last = list.last {
                list.removeLast()
                if used[last] { continue }
                outgoing[key] = list
                return last
            }
            outgoing[key] = list
            return nil
        }

        func appendLine(_ coords: [CLLocationCoordinate2D]) {
            guard coords.count > 1 else { return }
            polylines.append(MKPolyline(coordinates: coords, count: coords.count))
        }

        func buildPath(startIndex: Int) {
            var coords: [CLLocationCoordinate2D] = []
            coords.reserveCapacity(64)
            var currentIndex = startIndex
            while true {
                if used[currentIndex] { break }
                used[currentIndex] = true
                let segment = segments[currentIndex]
                if coords.isEmpty {
                    coords.append(segment.start)
                }
                coords.append(segment.end)
                if coords.count >= maxPointsPerLine {
                    appendLine(coords)
                    coords = [segment.end]
                }
                guard let nextIndex = popNext(from: segment.endKey) else { break }
                currentIndex = nextIndex
            }
            appendLine(coords)
        }

        for (index, segment) in segments.enumerated() {
            if used[index] { continue }
            if (incomingCount[segment.startKey] ?? 0) == 0 {
                buildPath(startIndex: index)
            }
        }

        for index in segments.indices {
            if used[index] { continue }
            buildPath(startIndex: index)
        }

        return polylines
    }

    private nonisolated func paddedRect(for rect: MKMapRect) -> MKMapRect {
        guard !rect.isNull else { return rect }
        let minMapWidthMeters: Double = 12_000
        let center = MKMapPoint(x: rect.midX, y: rect.midY)
        let width = max(rect.size.width * 1.25, minMapWidthMeters)
        let height = max(rect.size.height * 1.25, minMapWidthMeters)
        return MKMapRect(
            x: center.x - width / 2,
            y: center.y - height / 2,
            width: width,
            height: height
        )
    }

    private func lodConfig(
        for span: MKCoordinateSpan,
        spanDays: Int
    ) -> (gridMeters: Double, maxSegments: Int, lineScale: CGFloat) {
        let delta = max(span.latitudeDelta, span.longitudeDelta)
        let base: (gridMeters: Double, maxSegments: Int, lineScale: CGFloat)
        switch delta {
        case let value where value > 10.0:
            base = (gridMeters: 1_600, maxSegments: 3_200, lineScale: 0.92)
        case let value where value > 6.0:
            base = (gridMeters: 800, maxSegments: 6_000, lineScale: 1.02)
        case let value where value > 3.0:
            base = (gridMeters: 600, maxSegments: 8_500, lineScale: 1.1)
        case let value where value > 1.5:
            base = (gridMeters: 400, maxSegments: 11_000, lineScale: 1.18)
        case let value where value > 0.7:
            base = (gridMeters: 250, maxSegments: 14_000, lineScale: 1.26)
        case let value where value > 0.35:
            base = (gridMeters: 150, maxSegments: 16_000, lineScale: 1.34)
        default:
            base = (gridMeters: 80, maxSegments: 20_000, lineScale: 1.4)
        }
        let rangeScale: CGFloat
        switch spanDays {
        case 0..<90:
            rangeScale = 1.0
        case 90..<180:
            rangeScale = 0.98
        case 180..<365:
            rangeScale = 0.92
        default:
            rangeScale = 0.88
        }
        return (gridMeters: base.gridMeters, maxSegments: base.maxSegments, lineScale: base.lineScale * rangeScale)
    }
}

// MARK: - Route Aggregation

struct AggregatedRouteSegment: Identifiable {
    let id: UUID
    let polyline: MKPolyline
    let lineWidth: CGFloat
    let opacity: Double
}

struct RouteRenderData {
    let segments: [AggregatedRouteSegment]
    let unionRect: MKMapRect
}

private struct TraceRenderCacheKey: Hashable {
    let carId: Int
    let fromDay: Int
    let toDay: Int
    let gridMeters: Int
    let maxSegments: Int

    init(carId: Int, from: Date, to: Date, gridMeters: Double, maxSegments: Int) {
        self.carId = carId
        self.fromDay = Int(floor(from.timeIntervalSince1970 / 86_400.0))
        self.toDay = Int(floor(to.timeIntervalSince1970 / 86_400.0))
        self.gridMeters = Int(gridMeters.rounded())
        self.maxSegments = maxSegments
    }

    var fileName: String {
        "trace-render-\(carId)-\(fromDay)-\(toDay)-\(gridMeters)-\(maxSegments).json"
    }
}

@MainActor
private final class TraceRenderCache {
    static let shared = TraceRenderCache()
    private var entries: [TraceRenderCacheKey: (data: RouteRenderData, timestamp: Date)] = [:]
    private var order: [TraceRenderCacheKey] = []
    private let maxEntries = 6
    private let ttl: TimeInterval = 8 * 60
    private let diskTTL: TimeInterval = 30 * 24 * 60 * 60
    private let maxDiskBytes: Int64 = 1_024 * 1_024 * 1_024

    func value(for key: TraceRenderCacheKey) async -> RouteRenderData? {
        if let entry = entries[key] {
            if Date().timeIntervalSince(entry.timestamp) <= ttl {
                touch(key)
                return entry.data
            }
            removeValue(for: key)
        }

        if let entry = await loadFromDisk(for: key) {
            entries[key] = entry
            touch(key)
            pruneIfNeeded()
            return entry.data
        }
        return nil
    }

    func store(_ data: RouteRenderData, for key: TraceRenderCacheKey) async {
        entries[key] = (data, Date())
        touch(key)
        pruneIfNeeded()
        await storeToDisk(data, for: key)
        await pruneDiskIfNeeded()
    }

    private func removeValue(for key: TraceRenderCacheKey) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    private func touch(_ key: TraceRenderCacheKey) {
        order.removeAll { $0 == key }
        order.insert(key, at: 0)
    }

    private func pruneIfNeeded() {
        while order.count > maxEntries {
            if let last = order.last {
                entries[last] = nil
                order.removeLast()
            } else {
                break
            }
        }
    }

    nonisolated private struct TraceRenderSegmentPayload: Codable, Sendable {
        let encodedPolyline: String
        let lineWidth: Double
        let opacity: Double
    }

    nonisolated private struct TraceRenderRectPayload: Codable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    nonisolated private struct TraceRenderCachePayload: Codable, Sendable {
        let carId: Int
        let fromDay: Int
        let toDay: Int
        let gridMeters: Int
        let maxSegments: Int
        let segments: [TraceRenderSegmentPayload]
        let unionRect: TraceRenderRectPayload
        let createdAt: TimeInterval
    }

    private func cacheDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = base.appendingPathComponent("teslatlas-trace-render-cache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private func fileURL(for key: TraceRenderCacheKey) -> URL? {
        cacheDirectory()?.appendingPathComponent(key.fileName)
    }

    private func loadFromDisk(for key: TraceRenderCacheKey) async -> (data: RouteRenderData, timestamp: Date)? {
        guard let url = fileURL(for: key) else { return nil }
        let payload: TraceRenderCachePayload? = await Task.detached(priority: .utility) { () -> TraceRenderCachePayload? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(TraceRenderCachePayload.self, from: data)
        }.value
        guard let payload else { return nil }

        let createdAt = Date(timeIntervalSince1970: payload.createdAt)
        if Date().timeIntervalSince(createdAt) > diskTTL {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        let segments = decodeSegments(payload.segments)
        guard !segments.isEmpty else { return nil }
        let rect = MKMapRect(
            x: payload.unionRect.x,
            y: payload.unionRect.y,
            width: payload.unionRect.width,
            height: payload.unionRect.height
        )
        return (RouteRenderData(segments: segments, unionRect: rect), createdAt)
    }

    private func storeToDisk(_ data: RouteRenderData, for key: TraceRenderCacheKey) async {
        guard let url = fileURL(for: key) else { return }
        let payload = TraceRenderCachePayload(
            carId: key.carId,
            fromDay: key.fromDay,
            toDay: key.toDay,
            gridMeters: key.gridMeters,
            maxSegments: key.maxSegments,
            segments: encodeSegments(data.segments),
            unionRect: TraceRenderRectPayload(
                x: data.unionRect.origin.x,
                y: data.unionRect.origin.y,
                width: data.unionRect.size.width,
                height: data.unionRect.size.height
            ),
            createdAt: Date().timeIntervalSince1970
        )

        let encoded = try? JSONEncoder().encode(payload)
        guard let encoded else { return }
        _ = await Task.detached(priority: .utility) {
            try? encoded.write(to: url, options: [.atomic])
        }.value
    }

    private func encodeSegments(_ segments: [AggregatedRouteSegment]) -> [TraceRenderSegmentPayload] {
        segments.compactMap { segment in
            guard let encoded = encodePolyline(segment.polyline) else { return nil }
            return TraceRenderSegmentPayload(
                encodedPolyline: encoded,
                lineWidth: Double(segment.lineWidth),
                opacity: segment.opacity
            )
        }
    }

    private func decodeSegments(_ segments: [TraceRenderSegmentPayload]) -> [AggregatedRouteSegment] {
        segments.compactMap { payload in
            let coords = Drive.decodePolyline(payload.encodedPolyline)
            guard coords.count > 1 else { return nil }
            let polyline = MKPolyline(coordinates: coords, count: coords.count)
            return AggregatedRouteSegment(
                id: UUID(),
                polyline: polyline,
                lineWidth: CGFloat(payload.lineWidth),
                opacity: payload.opacity
            )
        }
    }

    private func encodePolyline(_ polyline: MKPolyline) -> String? {
        let count = polyline.pointCount
        guard count > 1 else { return nil }
        var coords = [CLLocationCoordinate2D](repeating: .init(), count: count)
        polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
        let encoded = Drive.encodePolyline(coords)
        return encoded.isEmpty ? nil : encoded
    }

    private func pruneDiskIfNeeded() async {
        guard let directory = cacheDirectory() else { return }
        await pruneCacheDirectory(directory, maxBytes: maxDiskBytes)
    }
}

private func pruneCacheDirectory(_ directory: URL, maxBytes: Int64) async {
    _ = await Task.detached(priority: .utility) {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, date: Date, size: Int64)] = []
        var total: Int64 = 0
        entries.reserveCapacity(urls.count)

        for url in urls {
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.totalFileAllocatedSize
                             ?? values?.fileAllocatedSize
                             ?? values?.fileSize
                             ?? 0)
            let date = values?.contentModificationDate ?? Date.distantPast
            total += size
            entries.append((url: url, date: date, size: size))
        }

        guard total > maxBytes else { return }
        let sorted = entries.sorted { $0.date < $1.date }
        var running = total
        for entry in sorted {
            try? fileManager.removeItem(at: entry.url)
            running -= entry.size
            if running <= maxBytes { break }
        }
    }.value
}

nonisolated private struct BucketSegment: Sendable {
    let start: CLLocationCoordinate2D
    let end: CLLocationCoordinate2D
    let startKey: PointKey
    let endKey: PointKey
}

nonisolated private struct PointKey: Hashable, Sendable {
    let lat: Int
    let lon: Int

    nonisolated init(_ coordinate: CLLocationCoordinate2D) {
        lat = Int((coordinate.latitude * 1_000_000).rounded())
        lon = Int((coordinate.longitude * 1_000_000).rounded())
    }
}

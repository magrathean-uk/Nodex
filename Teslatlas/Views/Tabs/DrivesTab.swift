//
//  DrivesTab.swift
//  Teslatlas
//
//  Drives tab with filtering and drive details

import SwiftUI
import SwiftData
import MapKit

struct DrivesTab: View {
    @Environment(AppEnvironment.self) var appEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    
    @State private var selectedTimeRange: TimeRange = .sevenDays
    @State private var isAutoRefreshing = false
    @AppStorage("selectedCarId") private var selectedCarIdRaw: Int = 0
    
    enum TimeRange: String, CaseIterable {
        case oneDay = "1d"
        case sevenDays = "7d"
        case thirtyDays = "30d"
        case sixMonths = "6m"
        case oneYear = "1y"
        
        var displayName: String {
            switch self {
            case .oneDay: return String(localized: "1 Day", locale: AppLocalization.locale)
            case .sevenDays: return String(localized: "7 Days", locale: AppLocalization.locale)
            case .thirtyDays: return String(localized: "30 Days", locale: AppLocalization.locale)
            case .sixMonths: return String(localized: "6 Months", locale: AppLocalization.locale)
            case .oneYear: return String(localized: "1 Year", locale: AppLocalization.locale)
            }
        }
        
        var days: Int? {
            switch self {
            case .oneDay: return 1
            case .sevenDays: return 7
            case .thirtyDays: return 30
            case .sixMonths: return 180
            case .oneYear: return 365
            }
        }
    }

    private var availableTimeRanges: [TimeRange] {
        return [.oneDay, .sevenDays, .thirtyDays, .sixMonths, .oneYear]
    }
    
    private var rangeStartDate: Date? {
        guard let days = selectedTimeRange.days else { return nil }
        let calendar = Calendar.current
        let anchor = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .day, value: -days, to: anchor)
    }
    
    var body: some View {
        NavigationStack {
            ZStack {
                // Background gradient
                BackgroundGradient.driving

                drivesScrollContent
            }
            .navigationTitle("Drives")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Int.self) { driveId in
                DriveDetailView(driveId: driveId)
            }
            .task {
                await triggerInitialSyncIfStale()
            }
            .onChange(of: selectedTimeRange) { oldValue, newValue in
                if newValue == .oneYear || newValue == .sixMonths {
                    Task {
                        let daysBack = newValue == .sixMonths ? 180 : 365
                        try? await appEnvironment.syncManager?.ensureHistory(daysBack: daysBack)
                    }
                }
            }
        }
    }

    private var drivesScrollContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                FloatingHeaderBar {
                    TimeRangeSelector(
                        selection: $selectedTimeRange,
                        ranges: availableTimeRanges,
                        label: { $0.displayName },
                    onSelect: handleTimeRangeSelection,
                    fullWidth: true,
                    prefersSegmented: true
                )
            }

            DrivesRangeContent(
                startDate: rangeStartDate,
                selectedTimeRange: selectedTimeRange,
                selectedCarId: selectedCarId,
                isSyncing: isAutoRefreshing
            )
            .id(selectedTimeRange)
        }
    }
    .hapticRefreshable {
        do {
            try await appEnvironment.syncManager?.syncRecentData()
        } catch {
                appEnvironment.setError(error)
            }
        }
    }

    private var selectedCarId: Int? {
        selectedCarIdRaw > 0 ? selectedCarIdRaw : nil
    }

    private func handleTimeRangeSelection(_ range: TimeRange) {
        selectedTimeRange = range
    }
}

private struct DrivesRangeContent: View {
    let startDate: Date?
    let selectedTimeRange: DrivesTab.TimeRange
    let selectedCarId: Int?
    let isSyncing: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Query private var driveEntities: [DriveEntity]
    @Query private var chargeEntities: [ChargeSessionEntity]
    @State private var driveTotals = DriveTotals()
    @State private var totalEnergyAdded: Double = 0

    init(startDate: Date?, selectedTimeRange: DrivesTab.TimeRange, selectedCarId: Int?, isSyncing: Bool) {
        self.startDate = startDate
        self.selectedTimeRange = selectedTimeRange
        self.selectedCarId = selectedCarId
        self.isSyncing = isSyncing

        if let startDate, let selectedCarId {
            _driveEntities = Query(
                filter: #Predicate<DriveEntity> { $0.startDate >= startDate && $0.carId == selectedCarId },
                sort: \.startDate,
                order: .reverse
            )
            _chargeEntities = Query(
                filter: #Predicate<ChargeSessionEntity> { $0.startDate >= startDate && $0.carId == selectedCarId },
                sort: \.startDate,
                order: .reverse
            )
        } else if let startDate {
            _driveEntities = Query(
                filter: #Predicate<DriveEntity> { $0.startDate >= startDate },
                sort: \.startDate,
                order: .reverse
            )
            _chargeEntities = Query(
                filter: #Predicate<ChargeSessionEntity> { $0.startDate >= startDate },
                sort: \.startDate,
                order: .reverse
            )
        } else if let selectedCarId {
            _driveEntities = Query(
                filter: #Predicate<DriveEntity> { $0.carId == selectedCarId },
                sort: \.startDate,
                order: .reverse
            )
            _chargeEntities = Query(
                filter: #Predicate<ChargeSessionEntity> { $0.carId == selectedCarId },
                sort: \.startDate,
                order: .reverse
            )
        } else {
            _driveEntities = Query(sort: \.startDate, order: .reverse)
            _chargeEntities = Query(sort: \.startDate, order: .reverse)
        }
    }

    private var driveRowStyle: DriveRowStyle {
        if driveEntities.count > 250 { return .plain }
        return .glass
    }

    private var totalsKey: Int {
        var hasher = Hasher()
        hasher.combine(driveEntities.count)
        hasher.combine(driveEntities.first?.id ?? 0)
        hasher.combine(driveEntities.last?.id ?? 0)
        hasher.combine(chargeEntities.count)
        hasher.combine(chargeEntities.first?.id ?? 0)
        hasher.combine(chargeEntities.last?.id ?? 0)
        return hasher.finalize()
    }

    var body: some View {
        let avgConsumption = driveTotals.distance > 0 ? (driveTotals.energy * 1000) / driveTotals.distance : 0

        VStack(spacing: 16) {
            LazyVGrid(columns: TileGridLayout.columns(for: horizontalSizeClass), spacing: TileGridLayout.spacing) {
                SquareMetricTile(
                    title: "Total Distance",
                    value: UnitsPreference.shared.formatDistance(driveTotals.distance)
                )
                .staggeredReveal(index: 0, trigger: selectedTimeRange)

                SquareMetricTile(
                    title: "Driving Time",
                    value: UnitsPreference.shared.formatDuration(driveTotals.duration)
                )
                .staggeredReveal(index: 1, trigger: selectedTimeRange)

                SquareMetricTile(
                    title: "Energy Added",
                    value: UnitsPreference.shared.formatEnergy(totalEnergyAdded)
                )
                .staggeredReveal(index: 2, trigger: selectedTimeRange)

                SquareMetricTile(
                    title: "Energy Used",
                    value: UnitsPreference.shared.formatEnergy(driveTotals.energy),
                    subtitle: avgConsumption > 0 ? UnitsPreference.shared.formatEfficiency(avgConsumption) : nil,
                    subtitleIsVerbatim: true
                )
                .staggeredReveal(index: 3, trigger: selectedTimeRange)
            }
            .tileDebugGridWidth()
            .padding(.horizontal, TileGridLayout.horizontalPadding)
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 12) {
                Text(
                    String(
                        format: String(localized: "Recent Drives (%lld)", locale: AppLocalization.locale),
                        locale: AppLocalization.locale,
                        Int64(driveEntities.count)
                    )
                )
                    .font(.headline)
                    .padding(.horizontal)

                if driveEntities.isEmpty {
                    if isSyncing {
                        ShimmerCardPlaceholder(lineCount: 3, minHeight: 140, isActive: true)
                            .padding(.horizontal)
                            .padding(.top, AppSpacing.sectionSpacing)
                    } else {
                        ContentUnavailableView(
                            String(localized: "No Drives Found", locale: AppLocalization.locale),
                            systemImage: "car.circle",
                            description: Text("Try adjusting the time range or refreshing data.")
                        )
                        .padding(.top, AppSpacing.sectionSpacing)
                    }
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(driveEntities, id: \.id) { drive in
                            NavigationLink(value: drive.id) {
                                DriveRowView(drive: drive, style: driveRowStyle)
                                    .driveRowContainer(style: driveRowStyle)
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal)
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
        .padding(.bottom)
        .padding(.bottom, AppSpacing.sectionSpacing)
        .task(id: totalsKey) {
            updateTotals()
        }
    }

    private func updateTotals() {
        var totals = DriveTotals()
        for drive in driveEntities {
            totals.distance += drive.distanceKm
            totals.duration += drive.durationSeconds
            totals.energy += drive.energyUsedKWh ?? 0
        }
        driveTotals = totals
        totalEnergyAdded = chargeEntities.reduce(0) { $0 + $1.energyAddedKWh }
    }

    private struct DriveTotals {
        var distance: Double = 0
        var duration: Double = 0
        var energy: Double = 0
    }
}

// MARK: - Helpers

extension DrivesTab {
    private func triggerInitialSyncIfStale() async {
        guard !isAutoRefreshing else { return }
        isAutoRefreshing = true
        defer { isAutoRefreshing = false }
        
        let lastSync = UserDefaults.standard.object(forKey: "lastSyncDate") as? Date
        let thirtyMinutesAgo = Calendar.current.date(byAdding: .minute, value: -30, to: Date()) ?? .distantPast
        
        // Pull when never synced or stale
        if lastSync == nil || lastSync! < thirtyMinutesAgo {
            do {
                try await appEnvironment.syncManager?.syncRecentData()
            } catch {
                appEnvironment.setError(error)
            }
        }
    }
}

// MARK: - Drive Row View

enum DriveRowStyle {
    case glass
    case plain
}

private struct DriveRowContainer: ViewModifier {
    let style: DriveRowStyle

    func body(content: Content) -> some View {
        switch style {
        case .glass:
            content.glassCard(padding: 12)
        case .plain:
            content
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                        .fill(Color(.secondarySystemBackground).opacity(0.7))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                        .strokeBorder(.primary.opacity(0.06))
                )
        }
    }
}

private extension View {
    func driveRowContainer(style: DriveRowStyle) -> some View {
        modifier(DriveRowContainer(style: style))
    }
}

struct DriveRowView: View {
    let drive: DriveEntity
    let style: DriveRowStyle

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealTrailing = false

    private var locationFont: Font {
        .subheadline.weight(.semibold)
    }

    private var metaFont: Font {
        horizontalSizeClass == .compact ? .caption2 : .caption
    }

    private var statFont: Font {
        horizontalSizeClass == .compact ? .caption2 : .caption
    }

    private var mapIconSize: CGFloat {
        horizontalSizeClass == .compact ? 36 : 44
    }

    private var mapIconFont: Font {
        horizontalSizeClass == .compact ? .title3 : .title2
    }
    
    var body: some View {
        HStack(spacing: horizontalSizeClass == .compact ? 10 : 12) {
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(locationFont)
                            .flipsForRightToLeftLayoutDirection(true)
                        Text(Drive.compactLocationName(geofence: drive.startGeofence, address: drive.startAddress))
                            .font(locationFont)
                            .lineLimit(2)
                            .allowsTightening(true)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.right.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(locationFont)
                            .flipsForRightToLeftLayoutDirection(true)
                        Text(Drive.compactLocationName(geofence: drive.endGeofence, address: drive.endAddress))
                            .font(locationFont)
                            .lineLimit(2)
                            .allowsTightening(true)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                
                Text(drive.startDate, format: .dateTime.locale(AppLocalization.locale).month(.abbreviated).day().hour().minute())
                    .font(metaFont)
                    .foregroundStyle(.secondary)
                
                HStack(spacing: horizontalSizeClass == .compact ? 10 : 12) {
                    DriveStatLabel(text: UnitsPreference.shared.formatDistance(drive.distanceKm), systemImage: "road.lanes")
                    DriveStatLabel(text: UnitsPreference.shared.formatDuration(drive.durationSeconds), systemImage: "clock")
                    if let efficiency = drive.efficiencyWhPerKm, efficiency > 0 {
                        DriveStatLabel(text: UnitsPreference.shared.formatEfficiency(efficiency), systemImage: "bolt")
                    }
                    if let startSoc = drive.startSoc, let endSoc = drive.endSoc {
                        Text(
                            String(
                                format: String(localized: "Percent Range", locale: AppLocalization.locale),
                                locale: AppLocalization.locale,
                                startSoc,
                                endSoc
                            )
                        )
                            .font(statFont)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.1))
                            .clipShape(Capsule())
                    }
                }
                .font(statFont)
                .foregroundStyle(.secondary)
            }
            
            Spacer()

            HStack(spacing: horizontalSizeClass == .compact ? 8 : 10) {
                Image(systemName: "map.fill")
                    .font(mapIconFont)
                    .foregroundStyle(.blue)
                    .frame(width: mapIconSize, height: mapIconSize)
                    .background(Color.blue.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))

                // Efficiency bar
                if style == .glass, let efficiency = drive.efficiencyWhPerKm, efficiency > 0 {
                    EfficiencyBar(efficiency: efficiency, baseline: 200)
                }
            }
            .opacity(revealTrailing ? 1 : 0)
            .offset(x: revealTrailing ? 0 : 12)
            .scaleEffect(revealTrailing ? 1 : 0.95)
            .animation(reduceMotion ? nil : .snappy(duration: 0.35, extraBounce: 0.1), value: revealTrailing)
        }
        .padding(.vertical, 4)
        .onAppear {
            if reduceMotion {
                revealTrailing = true
            } else {
                withAnimation(.snappy(duration: 0.35, extraBounce: 0.1)) {
                    revealTrailing = true
                }
            }
        }
    }
}

private struct DriveStatLabel: View {
    let text: String
    let systemImage: String

    var body: some View {
        let numericValue = Double(text.filter("0123456789.".contains)) ?? 0
        HStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .allowsTightening(true)
                .contentTransition(.numericText(value: numericValue))
                .animation(.snappy, value: text)
        }
    }
}

// MARK: - Efficiency Bar

struct EfficiencyBar: View {
    let efficiency: Double
    let baseline: Double
    
    var body: some View {
        let ratio = efficiency / baseline
        let color = Color.efficiencyColor(for: efficiency, baseline: baseline)
        
        VStack(spacing: 4) {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    Spacer()
                    
                    Rectangle()
                        .fill(color)
                        .frame(height: geometry.size.height * min(ratio, 2.0) / 2.0)
                }
            }
            .frame(width: 8, height: 40)
            .background(Color.secondary.opacity(0.2))
            .clipShape(Capsule())
            
            Text(String(format: String(localized: "Percent Whole", locale: AppLocalization.locale), locale: AppLocalization.locale, (1.0 / ratio) * 100))
                .font(.caption2)
                .foregroundStyle(color)
                .contentTransition(.numericText(value: (1.0 / ratio) * 100))
                .animation(.snappy, value: ratio)
        }
    }
}

// MARK: - Drive Detail View

struct DriveDetailView: View {
    @Environment(AppEnvironment.self) var appEnvironment
    @Query private var driveEntities: [DriveEntity]
    let driveId: Int
    @Namespace private var mapTransition
    @State private var position: MapCameraPosition = .automatic
    @State private var routeCoordinates: [CLLocationCoordinate2D] = []
    @State private var routePolyline: MKPolyline?
    @State private var isLoadingRoute = false
    @State private var showFullScreenMap = false

    init(driveId: Int) {
        self.driveId = driveId
        _driveEntities = Query(filter: #Predicate { $0.id == driveId })
    }

    private var drive: DriveEntity? { driveEntities.first }
    private var mapTransitionId: String { "drive-map-\(driveId)" }
    
    var body: some View {
        ZStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Map View
                    ZStack(alignment: .topTrailing) {
                        mapContent(lineWidth: 4)
                            .matchedGeometryEffect(id: mapTransitionId, in: mapTransition)
                            .allowsHitTesting(false)

                        Button {
                            openFullScreenMap()
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .flipsForRightToLeftLayoutDirection(true)
                                .padding(10)
                                .background(.ultraThinMaterial)
                                .clipShape(Circle())
                        }
                        .padding(10)
                    }
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        openFullScreenMap()
                    }
                    .padding(.horizontal)
                    .task(id: driveId) {
                        await loadRouteIfNeeded()
                    }
                    .onChange(of: drive?.encodedPolyline) { _, _ in
                        Task { await decodeRouteFromStore() }
                    }
                    
                    // Summary Card
                    GlassCard {
                        let distanceValue = drive?.distanceKm ?? 0
                        let durationValue = drive?.durationSeconds ?? 0
                        let speedValue = drive?.avgSpeedKph ?? 0
                        let energyValue = drive?.energyUsedKWh ?? 0
                        let efficiencyValue = drive?.efficiencyWhPerKm ?? 0

                        VStack(spacing: 16) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(LocalizedStringKey("Distance"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(UnitsPreference.shared.formatDistance(distanceValue))
                                        .font(.headline)
                                        .contentTransition(.numericText(value: distanceValue))
                                        .animation(.snappy, value: distanceValue)
                                }
                                
                                Spacer()
                                
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(LocalizedStringKey("Duration"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(UnitsPreference.shared.formatDuration(durationValue))
                                        .font(.headline)
                                        .contentTransition(.numericText(value: durationValue))
                                        .animation(.snappy, value: durationValue)
                                }
                                
                                Spacer()
                                
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(LocalizedStringKey("Avg Speed"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(UnitsPreference.shared.formatSpeed(speedValue))
                                        .font(.headline)
                                        .contentTransition(.numericText(value: speedValue))
                                        .animation(.snappy, value: speedValue)
                                }
                            }
                            
                            Divider()
                            
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(LocalizedStringKey("Energy Used"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(UnitsPreference.shared.formatEnergy(energyValue))
                                        .font(.headline)
                                        .contentTransition(.numericText(value: energyValue))
                                        .animation(.snappy, value: energyValue)
                                }
                                
                                Spacer()
                                
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(LocalizedStringKey("Efficiency"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(UnitsPreference.shared.formatEfficiency(efficiencyValue))
                                        .font(.headline)
                                        .contentTransition(.numericText(value: efficiencyValue))
                                        .animation(.snappy, value: efficiencyValue)
                                }
                                
                                Spacer()
                                
                                if let temp = drive?.outsideTempAvgC {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(LocalizedStringKey("Avg Temp"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(UnitsPreference.shared.formatTemperature(temp))
                                            .font(.headline)
                                            .contentTransition(.numericText(value: temp))
                                            .animation(.snappy, value: temp)
                                    }
                                }
                            }
                            
                            if let start = drive?.startSoc, let end = drive?.endSoc {
                                Divider()
                                
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(LocalizedStringKey("Start SoC"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(String(format: String(localized: "Percent Value", locale: AppLocalization.locale), locale: AppLocalization.locale, start))
                                            .font(.headline)
                                            .contentTransition(.numericText(value: Double(start)))
                                            .animation(.snappy, value: start)
                                    }
                                    
                                    Spacer()
                                    
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(LocalizedStringKey("End SoC"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(String(format: String(localized: "Percent Value", locale: AppLocalization.locale), locale: AppLocalization.locale, end))
                                            .font(.headline)
                                            .contentTransition(.numericText(value: Double(end)))
                                            .animation(.snappy, value: end)
                                    }
                                    
                                    Spacer()
                                    
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(LocalizedStringKey("Used"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(String(format: String(localized: "Percent Value", locale: AppLocalization.locale), locale: AppLocalization.locale, start - end))
                                            .font(.headline)
                                            .contentTransition(.numericText(value: Double(start - end)))
                                            .animation(.snappy, value: start - end)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical)
            }
        }
        .navigationTitle(drive.map { Drive.compactLocationName(geofence: $0.startGeofence, address: $0.startAddress) + " " + AppLocalization.directionalArrow + " " + Drive.compactLocationName(geofence: $0.endGeofence, address: $0.endAddress) } ?? String(localized: "Drive", locale: AppLocalization.locale))
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showFullScreenMap, onDismiss: {
            appEnvironment.startPostMapWarmup(forceWhenMapVisible: true)
        }) {
            DriveFullScreenMapView(
                driveId: driveId,
                routePolyline: routePolyline,
                routeCoordinates: routeCoordinates,
                isLoadingRoute: isLoadingRoute,
                position: $position,
                onClose: {
                    showFullScreenMap = false
                }
            )
        }
    }

    @ViewBuilder
    private func mapContent(lineWidth: CGFloat) -> some View {
        if let routePolyline {
            Map(position: $position) {
                MapPolyline(routePolyline)
                    .stroke(.blue, lineWidth: lineWidth)

                if let start = routeCoordinates.first {
                    Annotation("", coordinate: start) {
                        Circle().fill(.green).frame(width: 10, height: 10)
                    }
                }
                if let end = routeCoordinates.last {
                    Annotation("", coordinate: end) {
                        Circle().fill(.red).frame(width: 10, height: 10)
                    }
                }
            }
            .allowsHitTesting(false)
        } else if isLoadingRoute {
            VStack(spacing: 12) {
                FancyProgressBar(style: .indeterminate)
                    .frame(height: 10)
                    .frame(maxWidth: 220)
                Text(LocalizedStringKey("Loading route"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.05))
        } else {
            ContentUnavailableView(
                String(localized: "No Route Yet", locale: AppLocalization.locale),
                systemImage: "map",
                description: Text("Pull to refresh, or we’ll fetch the route when available.")
            )
        }
    }

    @MainActor
    private func loadRouteIfNeeded() async {
        guard let drive else { return }
        if drive.encodedPolyline != nil {
            await decodeRouteFromStore()
            return
        }
        guard !isLoadingRoute else { return }
        isLoadingRoute = true
        defer { isLoadingRoute = false }

        await appEnvironment.syncManager?.ensurePolylines(forDriveIds: [driveId], maxPoints: 900)
        await decodeRouteFromStore()
    }

    @MainActor
    private func decodeRouteFromStore() async {
        guard let data = drive?.encodedPolyline,
              let encoded = String(data: data, encoding: .utf8),
              !encoded.isEmpty else {
            routeCoordinates = []
            routePolyline = nil
            return
        }

        let coordinates = await Task.detached(priority: .utility) {
            Drive.decodePolyline(encoded)
        }.value
        routeCoordinates = coordinates

        guard coordinates.count > 1 else {
            routePolyline = nil
            return
        }
        let polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
        routePolyline = polyline
        position = .rect(polyline.boundingMapRect)
    }

    private func openFullScreenMap() {
        withAnimation(.snappy(duration: 0.35)) {
            showFullScreenMap = true
        }
    }
}

#Preview {
    DrivesTab()
}

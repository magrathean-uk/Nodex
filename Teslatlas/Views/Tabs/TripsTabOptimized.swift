//
//  TripsTabOptimized.swift
//  Teslatlas
//
//  Predicate-backed Trips tab (avoids in-memory filtering).
//

import SwiftUI
import SwiftData

struct TripsTabOptimized: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTimeRange: TripsTimeRange = .thirtyDays
    @AppStorage("selectedCarId") private var selectedCarIdRaw: Int = 0
    @State private var refreshToken = UUID()
    private let availableTimeRanges: [TripsTimeRange] = [.oneDay, .sevenDays, .thirtyDays, .sixMonths, .oneYear]

    private var rangeStartDate: Date? {
        guard let days = selectedTimeRange.days else { return nil }
        let calendar = Calendar.current
        let anchor = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .day, value: -days, to: anchor)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                BackgroundGradient.driving

                ScrollView {
                    VStack(spacing: 16) {
                        FloatingHeaderBar {
                            TimeRangeSelector(
                                selection: $selectedTimeRange,
                                ranges: availableTimeRanges,
                                label: { $0.displayName },
                                onSelect: { selectedTimeRange = $0 },
                                fullWidth: true,
                                prefersSegmented: true
                            )
                        }

                        TripsOptimizedRangeContent(
                            startDate: rangeStartDate,
                            selectedTimeRange: selectedTimeRange,
                            refreshToken: refreshToken,
                            selectedCarId: selectedCarId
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
                    refreshToken = UUID()
                }
            }
            .navigationTitle(LocalizedStringKey("Trips"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var selectedCarId: Int? {
        selectedCarIdRaw > 0 ? selectedCarIdRaw : nil
    }

}

private struct TripsOptimizedRangeContent: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let startDate: Date?
    let selectedTimeRange: TripsTimeRange
    let refreshToken: UUID
    let selectedCarId: Int?

    @Query private var driveEntities: [DriveEntity]
    @Query private var chargeEntities: [ChargeSessionEntity]
    @Query private var cars: [CarEntity]

    @State private var viewModel = TripsViewModel()
    @State private var showFullScreenMap = false
    @State private var isLoadingRangeData = false
    @State private var rangeLoadingText: String?
    @State private var routesProgress: Double = 0.0
    @State private var isCachingRoutes = false
    @State private var routeRenderIds: [Int] = []
    @State private var isTraceMapLoading = false
    @State private var traceLoadingText: String?
    @State private var activeTraceLoadId: UUID?
    @State private var traceSegmentsReady = false
    @State private var loadingDrawerVisible = false
    @State private var loadingDrawerTask: Task<Void, Never>?
    @State private var loadingDrawerStart: Date?
    @State private var rangeEndDate = Date()
    @State private var lastRefreshDate: Date?
    @State private var lastRefreshSignature: String?

    init(startDate: Date?, selectedTimeRange: TripsTimeRange, refreshToken: UUID, selectedCarId: Int?) {
        self.startDate = startDate
        self.selectedTimeRange = selectedTimeRange
        self.refreshToken = refreshToken
        self.selectedCarId = selectedCarId

        _cars = Query(sort: \.id)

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

    private var currentCar: CarEntity? {
        if let selectedCarId {
            return cars.first(where: { $0.id == selectedCarId })
        }
        return cars.first
    }

    private var periodStart: Date {
        if let startDate { return startDate }
        return [driveEntities.last?.startDate, chargeEntities.last?.startDate].compactMap { $0 }.min() ?? Date()
    }

    private var periodEnd: Date { rangeEndDate }

    private var usesRoutesMap: Bool {
        selectedTimeRange == .oneDay || selectedTimeRange == .sevenDays || selectedTimeRange == .thirtyDays
    }

    private var usesTraceMap: Bool {
        selectedTimeRange == .sixMonths || selectedTimeRange == .oneYear
    }

    private var isMapOverlayDisabled: Bool { false }

    private var animationTrigger: String {
        "\(selectedTimeRange.rawValue)-\(refreshToken.uuidString)"
    }

    private var routesToRender: [DriveEntity] {
        let maxCount = maxRoutesCount
        guard maxCount > 0 else { return [] }
        return Array(driveEntities.prefix(maxCount))
    }

    private var maxRoutesCount: Int {
        switch selectedTimeRange {
        case .oneDay: return 30
        case .sevenDays: return 80
        case .thirtyDays: return 120
        case .sixMonths, .oneYear: return 0
        }
    }

    private var drivesForMap: [DriveEntity] {
        let ids = Set(routeRenderIds)
        if ids.isEmpty {
            return routesToRender
        }
        return driveEntities.filter { ids.contains($0.id) }
    }

    private var drivesInSelectedRange: [DriveEntity] {
        return driveEntities.filter { drive in
            drive.startDate >= periodStart && drive.startDate <= periodEnd
        }
    }

    private var loadingProgress: Double? {
        guard usesRoutesMap, isCachingRoutes else { return nil }
        return routesProgress
    }

    private var showLoadingDrawer: Bool {
        if isLoadingRangeData { return true }
        if usesTraceMap && !traceSegmentsReady { return true }
        return isTraceMapLoading
    }

    var body: some View {
        let base = AnyView(
            VStack(spacing: 0) {
                contentStack
            }
        )
        let disabled = AnyView(base.disabled(loadingDrawerVisible))
        let overlayed = AnyView(
            disabled.overlay {
                if loadingDrawerVisible {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                }
            }
        )
        let tasked = AnyView(
            overlayed.task(id: "\(selectedTimeRange.rawValue)-\(refreshToken.uuidString)") {
                await refreshRangeData()
            }
        )
        let appeared = AnyView(tasked.onAppear { recalc() })
        let driveChanged = AnyView(
            appeared.onChange(of: driveEntities) { _, _ in
                recalc()
                updateRoutesProgress()
            }
        )
        let chargeChanged = AnyView(driveChanged.onChange(of: chargeEntities) { _, _ in recalc() })
        let rangeLoadingChanged = AnyView(
            chargeChanged.onChange(of: isLoadingRangeData) { _, _ in
                updateLoadingDrawerVisibility()
            }
        )
        let traceLoadingChanged = AnyView(
            rangeLoadingChanged.onChange(of: isTraceMapLoading) { _, _ in
                updateLoadingDrawerVisibility()
            }
        )
        let traceSegmentsChanged = AnyView(
            traceLoadingChanged.onChange(of: traceSegmentsReady) { _, _ in
                updateLoadingDrawerVisibility()
            }
        )
        return AnyView(
            traceSegmentsChanged.fullScreenCover(isPresented: $showFullScreenMap, onDismiss: {
                appEnvironment.startPostMapWarmup(forceWhenMapVisible: true)
            }) {
                let rangeName = selectedTimeRange.displayName
                TripsFullScreenRoutesView(
                    title: String(format: String(localized: "Trips %@", locale: AppLocalization.locale), locale: AppLocalization.locale, rangeName),
                    drives: drivesInSelectedRange,
                    from: periodStart,
                    to: periodEnd,
                    useTraceMap: usesTraceMap,
                    isOverlayDisabled: isMapOverlayDisabled,
                    routesMaxPoints: {
                        switch selectedTimeRange {
                        case .oneDay: return 3500
                        case .sevenDays: return 6000
                        case .thirtyDays: return 9000
                        case .sixMonths: return 1200
                        case .oneYear: return 600
                        }
                    }()
                )
            }
        )
    }

    private var contentStack: AnyView {
        AnyView(
            ZStack(alignment: .top) {
                tripsContent
                if loadingDrawerVisible {
                    LoadingDrawer(
                        title: traceLoadingText ?? rangeLoadingText ?? "Updating",
                        subtitle: nil,
                        progress: isLoadingRangeData ? loadingProgress : nil
                    )
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: loadingDrawerVisible)
        )
    }

    private var tripsContent: AnyView {
        AnyView(
            VStack(spacing: 24) {
                routesCard
                    .staggeredReveal(index: 0, trigger: animationTrigger)
                metricsGrid
                    .staggeredReveal(index: 1, trigger: animationTrigger)
                timeSpentCard
                    .staggeredReveal(index: 2, trigger: animationTrigger)
                energySummaryCard
                    .staggeredReveal(index: 3, trigger: animationTrigger)
                TripsLocationCountsCard(locationStats: viewModel.locationStats, animationTrigger: selectedTimeRange)
                    .staggeredReveal(index: 4, trigger: animationTrigger)
                    .padding(.horizontal)
            }
            .padding(.top, 8)
            .padding(.bottom)
            .padding(.bottom, AppSpacing.sectionSpacing)
        )
    }

    private var routesCard: some View {
        TripsRoutesCard(
            usesRoutesMap: usesRoutesMap,
            usesTraceMap: usesTraceMap,
            drives: drivesForMap,
            from: periodStart,
            to: periodEnd,
            isOverlayDisabled: isMapOverlayDisabled,
            isLoading: isLoadingRangeData || isTraceMapLoading,
            mapNotice: nil,
            onTraceLoadingChange: { loadId, isLoading in
                if isLoading {
                    activeTraceLoadId = loadId
                    traceSegmentsReady = false
                    traceLoadingText = traceLoadingTitle(for: selectedTimeRange)
                    isTraceMapLoading = true
                } else {
                    guard activeTraceLoadId == loadId else { return }
                    isTraceMapLoading = false
                    traceLoadingText = nil
                }
            },
            onTraceSegmentsReady: { loadId, _ in
                if activeTraceLoadId == nil {
                    activeTraceLoadId = loadId
                }
                guard activeTraceLoadId == loadId else { return }
                traceSegmentsReady = true
                isTraceMapLoading = false
                traceLoadingText = nil
            },
            onOpenFullScreen: { showFullScreenMap = true }
        )
        .padding(.horizontal)
    }

    private var metricsGrid: some View {
        LazyVGrid(columns: TileGridLayout.columns(for: horizontalSizeClass), spacing: TileGridLayout.spacing) {
            SquareMetricTile(
                title: "Total Distance",
                value: UnitsPreference.shared.formatDistance(viewModel.tripSummary.totalDistanceKm)
            )
            .staggeredReveal(index: 0, trigger: selectedTimeRange)

            SquareMetricTile(
                title: "Driving Time",
                value: UnitsPreference.shared.formatDuration(viewModel.tripSummary.totalDrivingSeconds)
            )
            .staggeredReveal(index: 1, trigger: selectedTimeRange)

            SquareMetricTile(
                title: "Net Consumption",
                value: UnitsPreference.shared.formatEfficiency(viewModel.tripSummary.netConsumptionWhPerKm)
            )
            .staggeredReveal(index: 2, trigger: selectedTimeRange)

            SquareMetricTile(
                title: "Gross Consumption",
                value: UnitsPreference.shared.formatEfficiency(viewModel.tripSummary.grossConsumptionWhPerKm)
            )
            .staggeredReveal(index: 3, trigger: selectedTimeRange)
        }
        .tileDebugGridWidth()
        .padding(.horizontal, TileGridLayout.horizontalPadding)
    }

    private var timeSpentCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Time Spent")
                .font(.headline)

            TimeSpentChart(tripSummary: viewModel.tripSummary)
                .frame(height: 250)

            TimeSpentLegend(tripSummary: viewModel.tripSummary)
        }
        .glassCard()
        .padding(.horizontal)
    }

    private var energySummaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Energy Summary")
                .font(.headline)

            VStack(spacing: 12) {
                HStack {
                    Text("Energy Used")
                    Spacer()
                    Text(UnitsPreference.shared.formatEnergy(viewModel.tripSummary.totalEnergyUsedKWh))
                        .fontWeight(.semibold)
                }

                HStack {
                    Text("Energy Added")
                    Spacer()
                    Text(UnitsPreference.shared.formatEnergy(viewModel.tripSummary.totalEnergyAddedKWh))
                        .fontWeight(.semibold)
                }

                HStack {
                    Text("Avg Consumption")
                    Spacer()
                    Text(UnitsPreference.shared.formatEfficiency(viewModel.tripSummary.netConsumptionWhPerKm))
                        .fontWeight(.semibold)
                }

                Divider()

                HStack {
                    Text("Drives")
                    Spacer()
                    Text(verbatim: String(viewModel.tripSummary.numberOfDrives))
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Charges")
                    Spacer()
                    Text(verbatim: String(viewModel.tripSummary.numberOfCharges))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .glassCard()
        .padding(.horizontal)
    }

    @MainActor
    private func recalc() {
        viewModel.update(
            drives: driveEntities,
            charges: chargeEntities,
            car: currentCar,
            periodStart: periodStart,
            periodEnd: periodEnd
        )
    }

    private func refreshRangeData() async {
        let now = Date()
        let rangeStart = startDate ?? .distantPast
        let signature = "\(selectedTimeRange.rawValue)-\(selectedCarId ?? 0)-\(Int(rangeStart.timeIntervalSince1970))"

        if let lastRefreshDate,
           lastRefreshSignature == signature,
           now.timeIntervalSince(lastRefreshDate) < 300 {
            await MainActor.run {
                recalc()
            }
            return
        }

        await MainActor.run {
            isLoadingRangeData = true
            rangeLoadingText = selectedTimeRange == .oneYear ? "Fetching 1 year" : "Refreshing"
            isCachingRoutes = false
            rangeEndDate = now
            traceSegmentsReady = !usesTraceMap
        }

        defer {
            Task { @MainActor in
                isLoadingRangeData = false
                rangeLoadingText = nil
                isCachingRoutes = false
            }
        }

        do {
            if selectedTimeRange == .oneYear || selectedTimeRange == .sixMonths {
                let daysBack = selectedTimeRange == .sixMonths ? 180 : 365
                try await appEnvironment.syncManager?.ensureHistory(daysBack: daysBack)
            }
            try await appEnvironment.syncManager?.refreshSnapshot(from: rangeStart, to: now)
        } catch {
            // Keep cached data if offline / error.
        }

        await MainActor.run {
            recalc()
            lastRefreshDate = now
            lastRefreshSignature = signature
        }

        guard usesRoutesMap else {
            await MainActor.run { routeRenderIds = [] }
            return
        }

        await MainActor.run {
            rangeLoadingText = "Caching routes"
            isCachingRoutes = true
            routesProgress = 0.0
            updateRoutesProgress()
        }

        let ids = await fetchRouteDriveIds(limit: maxRoutesCount, startDate: startDate)
        await MainActor.run {
            routeRenderIds = ids
            updateRoutesProgress()
        }
        if !ids.isEmpty {
            let maxPoints: Int
            switch selectedTimeRange {
            case .oneDay: maxPoints = 3500
            case .sevenDays: maxPoints = 6000
            case .thirtyDays: maxPoints = 9000
            case .sixMonths: maxPoints = 1200
            case .oneYear: maxPoints = 600
            }
            await appEnvironment.syncManager?.ensurePolylines(forDriveIds: ids, maxPoints: maxPoints)
        }

        await MainActor.run {
            updateRoutesProgress()
        }
    }

    @MainActor
    private func updateRoutesProgress() {
        let drives = drivesForMap
        let total = drives.count
        guard total > 0 else {
            routesProgress = 0.0
            return
        }
        let loaded = drives.filter { $0.encodedPolyline != nil }.count
        routesProgress = Double(loaded) / Double(total)
    }

    private func traceLoadingTitle(for range: TripsTimeRange) -> String {
        switch range {
        case .sixMonths:
            return "Loading 6-month map"
        case .oneYear:
            return "Loading 1-year map"
        default:
            return "Loading map"
        }
    }

    private func fetchRouteDriveIds(limit: Int, startDate: Date?) async -> [Int] {
        guard limit > 0 else { return [] }
        let context = appEnvironment.persistence.newBackgroundContext()
        var descriptor = FetchDescriptor<DriveEntity>(
            sortBy: [SortDescriptor(\.startDate, order: .reverse)]
        )
        if let startDate {
            descriptor.predicate = #Predicate { $0.startDate >= startDate }
        }
        descriptor.fetchLimit = limit
        return (try? context.fetch(descriptor).map(\.id)) ?? []
    }

    @MainActor
    private func updateLoadingDrawerVisibility() {
        loadingDrawerTask?.cancel()
        let shouldShow = showLoadingDrawer
        if shouldShow {
            loadingDrawerStart = Date()
            let task = Task {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard showLoadingDrawer else { return }
                    loadingDrawerVisible = true
                }
            }
            loadingDrawerTask = task
        } else {
            let elapsed = Date().timeIntervalSince(loadingDrawerStart ?? Date())
            let minVisible: TimeInterval = 1.2
            let delay = max(0, minVisible - elapsed)
            let task = Task {
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !showLoadingDrawer else { return }
                    loadingDrawerVisible = false
                }
            }
            loadingDrawerTask = task
        }
    }
}

private struct TripsRoutesCard: View {
    let usesRoutesMap: Bool
    let usesTraceMap: Bool
    let drives: [DriveEntity]
    let from: Date
    let to: Date
    let isOverlayDisabled: Bool
    let isLoading: Bool
    let mapNotice: String?
    let onTraceLoadingChange: ((UUID, Bool) -> Void)?
    let onTraceSegmentsReady: ((UUID, Int) -> Void)?
    let onOpenFullScreen: () -> Void
    private var shouldShowFullScreen: Bool {
        if isOverlayDisabled { return false }
        if usesRoutesMap { return !drives.isEmpty }
        if usesTraceMap { return true }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Routes")
                    .font(.headline)
                Spacer()
            }

            if let mapNotice {
                Text(LocalizedStringKey(mapNotice))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Group {
                if isOverlayDisabled {
                    TripsMapDisabledView()
                        .frame(height: 220)
                } else if usesRoutesMap {
                    if drives.isEmpty {
                        if isLoading {
                            ShimmerCardPlaceholder(lineCount: 3, minHeight: 140, isActive: true)
                                .frame(height: 140)
                        } else {
                            ContentUnavailableView(
                                "No Routes Yet",
                                systemImage: "map",
                                description: Text("Routes will appear after your next sync.")
                            )
                            .frame(height: 140)
                        }
                    } else {
                        TripsRawRoutesMap(drives: drives)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
                            .allowsHitTesting(false)
                    }
                } else if usesTraceMap {
                    TripsRangeTraceMap(
                        from: from,
                        to: to,
                        onLoadingChange: onTraceLoadingChange,
                        onSegmentsReady: onTraceSegmentsReady
                    )
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if shouldShowFullScreen {
                    Button(action: onOpenFullScreen) {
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
            }
            .overlay {
                if shouldShowFullScreen {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onOpenFullScreen)
                }
            }

        }
        .glassCard()
    }
}

private struct TripsLocationCountsCard: View {
    let locationStats: LocationStats
    let animationTrigger: TripsTimeRange
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Locations")
                .font(.headline)

            LazyVGrid(columns: TileGridLayout.columns(for: horizontalSizeClass), spacing: TileGridLayout.spacing) {
                SquareMetricTile(title: "Countries", value: "\(locationStats.numberOfCountries)")
                    .staggeredReveal(index: 0, trigger: animationTrigger)
                SquareMetricTile(title: "Cities", value: "\(locationStats.numberOfCities)")
                    .staggeredReveal(index: 1, trigger: animationTrigger)
                SquareMetricTile(title: "Regions", value: "\(locationStats.numberOfStates)")
                    .staggeredReveal(index: 2, trigger: animationTrigger)
                SquareMetricTile(title: "Addresses", value: "\(locationStats.numberOfAddresses)")
                    .staggeredReveal(index: 3, trigger: animationTrigger)
            }
            .tileDebugGridWidth()
        }
    }
}

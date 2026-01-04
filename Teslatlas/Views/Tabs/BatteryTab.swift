//
//  BatteryTab.swift
//  Teslatlas
//
//  Battery health and charging analytics tab

import SwiftUI
import SwiftData
import Charts

struct BatteryTab: View {
    @Environment(AppEnvironment.self) var appEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    
    @State private var selectedTimeRange: TimeRange = .sevenDays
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

    private var chargeWindowStartDate: Date? {
        return rangeStartDate
    }
    
    var body: some View {
        NavigationStack {
            ZStack {
                // Background gradient
                BackgroundGradient.driving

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

                        BatteryRangeContent(
                            startDate: rangeStartDate,
                            chargeWindowStartDate: chargeWindowStartDate,
                            selectedCarId: selectedCarId,
                            isSyncing: false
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
            .navigationTitle(LocalizedStringKey("Battery"))
            .navigationBarTitleDisplayMode(.inline)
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

    private var selectedCarId: Int? {
        selectedCarIdRaw > 0 ? selectedCarIdRaw : nil
    }
    
    private func handleTimeRangeSelection(_ range: TimeRange) {
        selectedTimeRange = range
    }
}

private struct ChargeSummary {
    let charges: [ChargeSession]
    let stats: ChargingStats
}

private struct BatteryRangeContent: View {
    let startDate: Date?
    let chargeWindowStartDate: Date?
    let selectedCarId: Int?
    let isSyncing: Bool

    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Query private var cars: [CarEntity]
    @Query private var chargeEntities: [ChargeSessionEntity]
    @Query private var snapshots: [BatteryHealthSnapshotEntity]
    @State private var chargeSummary = ChargeSummary(
        charges: [],
        stats: ChargingStats(
            numberOfCharges: 0,
            totalEnergyAddedKWh: 0,
            acEnergyKWh: 0,
            dcEnergyKWh: 0,
            acDurationSeconds: 0,
            dcDurationSeconds: 0
        )
    )
    @State private var chargeFilter: ChargeFilter = .all
    @State private var lastLocationRefreshKey: Int?
    @State private var isRefreshingLocations = false
    @State private var summaryRefreshNonce = 0

    private enum ChargeFilter: String, CaseIterable, Identifiable {
        case all
        case ac
        case dc

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .all:
                return String(localized: "All", locale: AppLocalization.locale)
            case .ac:
                return String(localized: "AC", locale: AppLocalization.locale)
            case .dc:
                return String(localized: "DC", locale: AppLocalization.locale)
            }
        }
    }

    init(startDate: Date?, chargeWindowStartDate: Date?, selectedCarId: Int?, isSyncing: Bool) {
        self.startDate = startDate
        self.chargeWindowStartDate = chargeWindowStartDate
        self.selectedCarId = selectedCarId
        self.isSyncing = isSyncing

        _cars = Query(sort: \.id)

        if let chargeWindowStartDate {
            _chargeEntities = Query(
                filter: #Predicate<ChargeSessionEntity> { $0.startDate >= chargeWindowStartDate },
                sort: \.startDate,
                order: .reverse
            )
        } else {
            _chargeEntities = Query(sort: \.startDate, order: .reverse)
        }

        if let startDate {
            _snapshots = Query(
                filter: #Predicate<BatteryHealthSnapshotEntity> { $0.timestamp >= startDate },
                sort: \.timestamp,
                order: .reverse
            )
        } else {
            _snapshots = Query(sort: \.timestamp, order: .reverse)
        }
    }

    private var currentCar: CarEntity? {
        if let selectedCarId {
            return cars.first(where: { $0.id == selectedCarId })
        }
        return cars.first
    }
    private var latestSnapshot: BatteryHealthSnapshotEntity? {
        guard let selectedCarId else { return snapshots.first }
        return snapshots.first(where: { $0.carId == selectedCarId })
    }

    private var summaryKey: Int {
        var hasher = Hasher()
        hasher.combine(chargeEntities.count)
        hasher.combine(chargeEntities.first?.id ?? 0)
        hasher.combine(chargeEntities.last?.id ?? 0)
        hasher.combine(selectedCarId ?? 0)
        hasher.combine(summaryRefreshNonce)
        return hasher.finalize()
    }

    private var animationTrigger: Int {
        var hasher = Hasher()
        hasher.combine(summaryKey)
        hasher.combine(latestSnapshot?.timestamp.timeIntervalSince1970 ?? 0)
        hasher.combine(selectedCarId ?? 0)
        return hasher.finalize()
    }

    private var filteredCharges: [ChargeSession] {
        switch chargeFilter {
        case .all:
            return chargeSummary.charges
        case .ac:
            return chargeSummary.charges.filter { $0.isDC == false }
        case .dc:
            return chargeSummary.charges.filter { $0.isDC }
        }
    }

    private var hasUnknownLocations: Bool {
        chargeEntities.contains { entity in
            if let selectedCarId, entity.carId != selectedCarId { return false }
            let geofence = (entity.geofence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let location = (entity.locationName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let address = (entity.address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return geofence.isEmpty && location.isEmpty && address.isEmpty
        }
    }

    private var locationRefreshKey: Int {
        var hasher = Hasher()
        hasher.combine(chargeWindowStartDate?.timeIntervalSince1970 ?? 0)
        hasher.combine(selectedCarId ?? 0)
        hasher.combine(hasUnknownLocations)
        return hasher.finalize()
    }

    private var locationRefreshStartDate: Date? {
        if let chargeWindowStartDate { return chargeWindowStartDate }
        let filtered = chargeEntities.filter { selectedCarId == nil || $0.carId == selectedCarId }
        return filtered.last?.startDate
    }

    var body: some View {
        let summary = chargeSummary

        VStack(spacing: 24) {
            if let snapshot = latestSnapshot, let car = currentCar {
                BatteryHealthSection(snapshot: snapshot, car: car)
                    .staggeredReveal(index: 0, trigger: animationTrigger)
            } else {
                if isSyncing {
                    ShimmerCardPlaceholder(lineCount: 3, minHeight: 140, isActive: true)
                        .padding(.horizontal, TileGridLayout.horizontalPadding)
                } else {
                    Text(LocalizedStringKey("No Battery Data Available"))
                        .glassCard()
                }
            }

            ChargingStatsSection(
                stats: summary.stats,
                nominalCapacity: currentCar?.originalBatteryCapacity ?? 75,
                animationTrigger: summaryKey
            )
            .staggeredReveal(index: 1, trigger: animationTrigger)

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(LocalizedStringKey("Energy Split"))
                        .font(.headline)

                    ACDCPieChart(acValue: summary.stats.acEnergyKWh, dcValue: summary.stats.dcEnergyKWh, type: "kWh")
                        .frame(height: 200)
                }
                .glassCard()
                .staggeredReveal(index: 2, trigger: animationTrigger)

                VStack(alignment: .leading, spacing: 12) {
                    Text(LocalizedStringKey("Duration Split"))
                        .font(.headline)

                    ACDCPieChart(acValue: summary.stats.acDurationSeconds / 3600, dcValue: summary.stats.dcDurationSeconds / 3600, type: "h")
                        .frame(height: 200)
                }
                .glassCard()
                .staggeredReveal(index: 3, trigger: animationTrigger)
            }
            .padding(.horizontal)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(
                        String(
                            format: String(localized: "Recent Charges (%lld)", locale: AppLocalization.locale),
                            Int64(filteredCharges.count)
                        )
                    )
                    .font(.headline)

                    Spacer()

                    Picker("", selection: $chargeFilter) {
                        ForEach(ChargeFilter.allCases) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(maxWidth: 220)
                    .labelsHidden()
                }

                if filteredCharges.isEmpty {
                    if isSyncing {
                        ShimmerCardPlaceholder(lineCount: 4, minHeight: 160, isActive: true)
                    } else {
                        ContentUnavailableView(
                            String(localized: "No Charges", locale: AppLocalization.locale),
                            systemImage: "bolt.slash.fill",
                            description: Text("Charging sessions will appear here")
                        )
                    }
                } else {
                    ForEach(filteredCharges) { charge in
                        NavigationLink {
                            ChargeDetailView(charge: charge)
                        } label: {
                            ChargeRowView(charge: charge)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .glassCard()
            .staggeredReveal(index: 4, trigger: animationTrigger)
            .padding(.horizontal)
        }
        .padding(.top, 8)
        .padding(.bottom)
        .task(id: summaryKey) {
            updateChargeSummary()
        }
        .task(id: locationRefreshKey) {
            await refreshChargeLocationsIfNeeded()
        }
    }

    private func updateChargeSummary() {
        var charges: [ChargeSession] = []
        charges.reserveCapacity(chargeEntities.count)

        var totalAdded = 0.0
        var acEnergy = 0.0
        var dcEnergy = 0.0
        var acDuration = 0.0
        var dcDuration = 0.0

        for entity in chargeEntities {
            let domain = entity.toDomain()
            if let selectedCarId, domain.carId != selectedCarId { continue }
            charges.append(domain)
            totalAdded += domain.energyAddedKWh
            if domain.isDC {
                dcEnergy += domain.energyAddedKWh
                dcDuration += domain.durationSeconds
            } else {
                acEnergy += domain.energyAddedKWh
                acDuration += domain.durationSeconds
            }
        }

        let stats = ChargingStats(
            numberOfCharges: charges.count,
            totalEnergyAddedKWh: totalAdded,
            acEnergyKWh: acEnergy,
            dcEnergyKWh: dcEnergy,
            acDurationSeconds: acDuration,
            dcDurationSeconds: dcDuration
        )

        chargeSummary = ChargeSummary(charges: charges, stats: stats)
    }

    private func refreshChargeLocationsIfNeeded() async {
        guard !isRefreshingLocations else { return }
        guard hasUnknownLocations else { return }
        guard let fromDate = locationRefreshStartDate else { return }
        guard lastLocationRefreshKey != locationRefreshKey else { return }
        guard let syncManager = appEnvironment.syncManager else { return }

        isRefreshingLocations = true
        lastLocationRefreshKey = locationRefreshKey
        defer { isRefreshingLocations = false }

        do {
            try await syncManager.refreshChargeLocations(from: fromDate, to: Date())
            summaryRefreshNonce += 1
        } catch {
            appEnvironment.setError(error)
        }
    }
}

// MARK: - Scroll Offset Preference Key

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Battery Health Section

struct BatteryHealthSection: View {
    let snapshot: BatteryHealthSnapshotEntity
    let car: CarEntity

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    
    private var distanceUnitLabel: String {
        UnitsPreference.shared.distanceUnit == .kilometers ? "km" : "mi"
    }
    
    private var nominalCapacity: Double {
        car.originalBatteryCapacity ?? snapshot.nominalKWh
    }

    private var healthRatio: Double {
        guard nominalCapacity > 0 else { return snapshot.capacityRatio }
        return min(1.1, snapshot.usableKWh / nominalCapacity)
    }

    private var rangeLostKm: Double {
        max(0, snapshot.rangeLostKm)
    }
    
    var body: some View {
        VStack(spacing: 16) {
            Text("Battery Health")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            LazyVGrid(columns: TileGridLayout.columns(for: horizontalSizeClass), spacing: TileGridLayout.spacing) {
                SquareMetricTile(
                    title: "Capacity Original",
                    value: UnitsPreference.shared.formatEnergy(nominalCapacity)
                )

                SquareMetricTile(
                    title: "Capacity Now",
                    value: UnitsPreference.shared.formatEnergy(snapshot.usableKWh)
                )
                SquareMetricTile(
                    title: "Health",
                    value: String(format: String(localized: "Percent One Decimal", locale: AppLocalization.locale), locale: AppLocalization.locale, healthRatio * 100)
                )
                SquareMetricTile(
                    title: "Range Lost",
                    value: UnitsPreference.shared.formatDistance(rangeLostKm)
                )
                SquareMetricTile(
                    title: "State of Charge",
                    value: String(format: String(localized: "Percent Value", locale: AppLocalization.locale), locale: AppLocalization.locale, car.batteryLevel),
                    subtitle: snapshot.maxRangeKm > 0
                    ? String(
                        format: String(localized: "Max %@", locale: AppLocalization.locale),
                        UnitsPreference.shared.formatDistance(snapshot.maxRangeKm)
                    )
                    : nil,
                    subtitleIsVerbatim: true
                )
                SquareMetricTile(
                    title: "Stored Energy",
                    value: UnitsPreference.shared.formatEnergy((snapshot.usableKWh * Double(car.batteryLevel)) / 100.0)
                )
            }
            .tileDebugGridWidth()

        }
        .padding(.horizontal, TileGridLayout.horizontalPadding)
    }
}

// MARK: - Charging Stats Section

struct ChargingStatsSection: View {
    let stats: ChargingStats
    let nominalCapacity: Double?
    let animationTrigger: Int

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    
    var body: some View {
        VStack(spacing: 16) {
            Text("Charging Stats")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            
            LazyVGrid(columns: TileGridLayout.columns(for: horizontalSizeClass), spacing: TileGridLayout.spacing) {
                SquareMetricTile(
                    title: "Charge Count",
                    value: "\(stats.numberOfCharges)"
                )
                .staggeredReveal(index: 0, trigger: animationTrigger)
                
                SquareMetricTile(
                    title: "Energy Added",
                    value: UnitsPreference.shared.formatEnergy(stats.totalEnergyAddedKWh)
                )
                .staggeredReveal(index: 1, trigger: animationTrigger)
                
                SquareMetricTile(
                    title: "AC Energy",
                    value: UnitsPreference.shared.formatEnergy(stats.acEnergyKWh)
                )
                .staggeredReveal(index: 2, trigger: animationTrigger)
                
                SquareMetricTile(
                    title: "DC Energy",
                    value: UnitsPreference.shared.formatEnergy(stats.dcEnergyKWh)
                )
                .staggeredReveal(index: 3, trigger: animationTrigger)
                
                SquareMetricTile(
                    title: "Cycles",
                    value: cyclesText
                )
                .staggeredReveal(index: 4, trigger: animationTrigger)
                
                SquareMetricTile(
                    title: "Avg Time",
                    value: String(format: String(localized: "%.1fh", locale: AppLocalization.locale), locale: AppLocalization.locale, averageChargeHours)
                )
                .staggeredReveal(index: 5, trigger: animationTrigger)
            }
            .tileDebugGridWidth()
        }
        .padding(.horizontal, TileGridLayout.horizontalPadding)
    }
    
    private var averageChargeHours: Double {
        guard stats.numberOfCharges > 0 else { return 0 }
        return (stats.acDurationSeconds + stats.dcDurationSeconds) / Double(stats.numberOfCharges) / 3600
    }
    
    private var cyclesText: String {
        guard let capacity = nominalCapacity, capacity > 0 else { return "-" }
        return String(format: "%.1f", locale: AppLocalization.locale, stats.totalEnergyAddedKWh / capacity)
    }
}

// MARK: - AC DC Pie Chart

private struct ACDCLegendItem: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)

            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .allowsTightening(true)
        }
        .font(.caption2)
        .foregroundStyle(color)
    }
}

struct ACDCPieChart: View {
    let acValue: Double
    let dcValue: Double
    let type: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    var body: some View {
        VStack {
            Chart {
                SectorMark(
                    angle: .value("AC", acValue),
                    innerRadius: .ratio(0.5),
                    angularInset: 2
                )
                .foregroundStyle(Color.acChargeBlue)
                
                SectorMark(
                    angle: .value("DC", dcValue),
                    innerRadius: .ratio(0.5),
                    angularInset: 2
                )
                .foregroundStyle(Color.dcChargeRed)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.45), value: acValue)
            .animation(reduceMotion ? nil : .snappy(duration: 0.45), value: dcValue)
            
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    ACDCLegendItem(color: .acChargeBlue, text: String(format: String(localized: "AC %.1f %@", locale: AppLocalization.locale), locale: AppLocalization.locale, acValue, type))
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ACDCLegendItem(color: .dcChargeRed, text: String(format: String(localized: "DC %.1f %@", locale: AppLocalization.locale), locale: AppLocalization.locale, dcValue, type))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ACDCLegendItem(color: .acChargeBlue, text: String(format: String(localized: "AC %.1f %@", locale: AppLocalization.locale), locale: AppLocalization.locale, acValue, type))
                    ACDCLegendItem(color: .dcChargeRed, text: String(format: String(localized: "DC %.1f %@", locale: AppLocalization.locale), locale: AppLocalization.locale, dcValue, type))
                }
            }
        }
    }
}

// MARK: - Charge Row View

struct ChargeRowView: View {
    let charge: ChargeSession
    
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(charge.displayLocation)
                    .font(.headline)
                
                Text(charge.startDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocalization.locale)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                HStack(spacing: 8) {
                    Text(charge.chargeType)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(charge.isDC ? Color.dcChargeRed : Color.acChargeBlue)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    
                    Text(charge.durationFormatted)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 4) {
                Text(UnitsPreference.shared.formatEnergy(charge.energyAddedKWh))
                    .font(.headline)
                
                if let startSoc = charge.startSoc, let endSoc = charge.endSoc {
                    Text(
                        String(
                            format: String(localized: "Percent Range", locale: AppLocalization.locale),
                            locale: AppLocalization.locale,
                            startSoc,
                            endSoc
                        )
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

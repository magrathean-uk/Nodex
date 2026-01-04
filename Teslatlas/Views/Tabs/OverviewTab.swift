//
//  OverviewTab.swift
//  Teslatlas
//
//  Overview tab showing car status and 24h activity

import SwiftUI
import SwiftData
import Charts

struct OverviewTab: View {
    @Environment(AppEnvironment.self) var appEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query(sort: \CarEntity.id) private var cars: [CarEntity]
    @Query(sort: \VehicleProfile.updatedAt, order: .reverse) private var vehicleProfiles: [VehicleProfile]
    @Query(sort: \BatteryHealthSnapshotEntity.timestamp, order: .reverse) private var snapshots: [BatteryHealthSnapshotEntity]
    @Query private var recentDrives: [DriveEntity]
    @Query private var recentCharges: [ChargeSessionEntity]
    @AppStorage("selectedCarId") private var selectedCarIdRaw: Int = 0
    @AppStorage("overviewDataRange") private var overviewDataRangeRaw: String = UnitsPreference.OverviewDataRange.twentyFourHours.rawValue

    init() {
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? .distantPast
        _recentDrives = Query(
            filter: #Predicate<DriveEntity> { $0.startDate >= cutoff },
            sort: \.startDate,
            order: .reverse
        )
        _recentCharges = Query(
            filter: #Predicate<ChargeSessionEntity> { $0.startDate >= cutoff },
            sort: \.startDate,
            order: .reverse
        )
    }
    
    var body: some View {
        NavigationStack {
            ZStack {
                BackgroundGradient.driving
                
                if let car = activeCar {
                    ScrollView {
                        VStack(spacing: 20) {
                            // Car Status Card
                            CarStatusCard(car: car, profile: vehicleProfiles.first)
                                .staggeredReveal(index: 0, trigger: overviewAnimationKey)
                                .transition(.scale(scale: 0.9, anchor: .center).combined(with: .opacity))
                            
                            // Quick Metrics Row
                            LazyVGrid(columns: TileGridLayout.columns(for: horizontalSizeClass), spacing: TileGridLayout.spacing) {
                                SquareMetricTile(
                                    title: "Today Distance",
                                    value: UnitsPreference.shared.formatDistance(calculateTodayDistance())
                                )
                                .staggeredReveal(index: 1, trigger: overviewAnimationKey)
                                
                                SquareMetricTile(
                                    title: "Today Energy",
                                    value: UnitsPreference.shared.formatEnergy(calculateTodayEnergy())
                                )
                                .staggeredReveal(index: 2, trigger: overviewAnimationKey)
                                
                                SquareMetricTile(
                                    title: "Latest Drive",
                                    value: filteredRecentDrives.first.map { UnitsPreference.shared.formatDistance($0.distanceKm) } ?? "-"
                                )
                                .staggeredReveal(index: 3, trigger: overviewAnimationKey)
                                
                                SquareMetricTile(
                                    title: "Latest Charge",
                                    value: filteredRecentCharges.first.map { UnitsPreference.shared.formatEnergy($0.energyAddedKWh) } ?? "-"
                                )
                                .staggeredReveal(index: 4, trigger: overviewAnimationKey)
                            }
                            .tileDebugGridWidth()
                            .padding(.horizontal, TileGridLayout.horizontalPadding)

                            OverviewActivityCard(drives: filteredRecentDrives, range: overviewDataRange)
                                .staggeredReveal(index: 5, trigger: overviewAnimationKey)
                                .padding(.horizontal, TileGridLayout.horizontalPadding)
                        }
                        .padding(.vertical)
                        .padding(.bottom, AppSpacing.sectionSpacing)
                    }
                } else {
                    ContentUnavailableView(
                        "No Car Found",
                        systemImage: "car.circle.slash",
                        description: Text("Please configure your connection in Settings")
                    )
                }
            }
            .navigationTitle(LocalizedStringKey("Overview"))
            .navigationBarTitleDisplayMode(.inline)
            .hapticRefreshable {
                do {
                    try await appEnvironment.syncManager?.syncRecentData()
                } catch {
                    appEnvironment.setError(error)
                }
            }
            .task(id: activeCar?.id) {
                await refreshFirmwareIfNeeded()
            }
            .onAppear {
                reconcileSelectedCarId()
            }
            .onChange(of: cars.map(\.id)) { _, _ in
                reconcileSelectedCarId()
            }
        }
    }

    private var selectedCarId: Int? {
        selectedCarIdRaw > 0 ? selectedCarIdRaw : nil
    }

    private var overviewDataRange: UnitsPreference.OverviewDataRange {
        UnitsPreference.OverviewDataRange(rawValue: overviewDataRangeRaw) ?? .twentyFourHours
    }

    private var overviewAnimationKey: String {
        "\(overviewDataRangeRaw)-\(activeCar?.id ?? 0)"
    }

    private var overviewRangeStart: Date {
        let now = Date()
        let calendar = Calendar.current
        switch overviewDataRange {
        case .twentyFourHours:
            return calendar.date(byAdding: .hour, value: -24, to: now) ?? now
        case .sevenDays:
            let today = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: -6, to: today) ?? today
        case .thirtyDays:
            let today = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: -29, to: today) ?? today
        }
    }

    private var activeCar: CarEntity? {
        if let selectedCarId, let match = cars.first(where: { $0.id == selectedCarId }) {
            return match
        }
        return cars.first
    }

    private var filteredRecentDrives: [DriveEntity] {
        let cutoff = overviewRangeStart
        let drives = recentDrives.filter { $0.startDate >= cutoff }
        guard let activeCarId = activeCar?.id else { return drives }
        return drives.filter { $0.carId == activeCarId }
    }

    private var filteredRecentCharges: [ChargeSessionEntity] {
        let cutoff = overviewRangeStart
        let charges = recentCharges.filter { $0.startDate >= cutoff }
        guard let activeCarId = activeCar?.id else { return charges }
        return charges.filter { $0.carId == activeCarId }
    }
    
    // MARK: - Helpers
    
    func calculateTodayDistance() -> Double {
        let startOfDay = Calendar.current.startOfDay(for: Date())
        return filteredRecentDrives
            .filter { $0.startDate >= startOfDay }
            .reduce(0) { $0 + $1.distanceKm }
    }
    
    func calculateTodayEnergy() -> Double {
        let startOfDay = Calendar.current.startOfDay(for: Date())
        return filteredRecentDrives
            .filter { $0.startDate >= startOfDay }
            .reduce(0) { $0 + ($1.energyUsedKWh ?? 0) }
    }

    private func refreshFirmwareIfNeeded() async {
        guard let car = activeCar else { return }
        let trimmed = car.firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard trimmed.isEmpty else { return }
        await appEnvironment.syncManager?.refreshCarStatus(for: car.id)
    }

    private func reconcileSelectedCarId() {
        guard let activeCarId = activeCar?.id else { return }
        if selectedCarIdRaw != activeCarId {
            selectedCarIdRaw = activeCarId
        }
    }
}

// MARK: - Overview Activity

private struct ActivityDistancePoint: Identifiable {
    let id: Date
    let bucket: Date
    let distanceKm: Double
}

struct OverviewActivityCard: View {
    let drives: [DriveEntity]
    let range: UnitsPreference.OverviewDataRange

    private var points: [ActivityDistancePoint] {
        let calendar = Calendar.current
        switch range {
        case .twentyFourHours:
            let now = Date()
            let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
            let start = calendar.date(byAdding: .hour, value: -23, to: hourStart) ?? hourStart
            let hours = (0..<24).compactMap { calendar.date(byAdding: .hour, value: $0, to: start) }

            let totalsByHour: [Date: Double] = drives.reduce(into: [:]) { acc, drive in
                guard drive.startDate >= start else { return }
                guard let bucket = calendar.dateInterval(of: .hour, for: drive.startDate)?.start else { return }
                acc[bucket, default: 0] += drive.distanceKm
            }

            return hours.map { hour in
                ActivityDistancePoint(id: hour, bucket: hour, distanceKm: totalsByHour[hour, default: 0])
            }
        case .sevenDays, .thirtyDays:
            let dayCount = range == .sevenDays ? 7 : 30
            let today = calendar.startOfDay(for: Date())
            let start = calendar.date(byAdding: .day, value: -(dayCount - 1), to: today) ?? today
            let days = (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }

            let totalsByDay: [Date: Double] = drives.reduce(into: [:]) { acc, drive in
                guard drive.startDate >= start else { return }
                let day = calendar.startOfDay(for: drive.startDate)
                acc[day, default: 0] += drive.distanceKm
            }

            return days.map { day in
                ActivityDistancePoint(id: day, bucket: day, distanceKm: totalsByDay[day, default: 0])
            }
        }
    }

    private var totalKm: Double { points.reduce(0) { $0 + $1.distanceKm } }
    private var rangeTitle: String { range.displayName }
    private var xUnit: Calendar.Component { range == .twentyFourHours ? .hour : .day }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(rangeTitle)
                    .font(.headline)
                Spacer()
                Text(UnitsPreference.shared.formatDistance(totalKm))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Chart(points) { point in
                BarMark(
                    x: .value(String(localized: "Day", locale: AppLocalization.locale), point.bucket, unit: xUnit),
                    y: .value(String(localized: "Distance", locale: AppLocalization.locale), point.distanceKm)
                )
                .foregroundStyle(Color.blue.opacity(0.85))
                .cornerRadius(4)
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                switch range {
                case .twentyFourHours:
                    AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                        if let date = value.as(Date.self) {
                            AxisValueLabel(
                                date.formatted(.dateTime.locale(AppLocalization.locale).hour(.defaultDigits(amPM: .abbreviated)))
                            )
                        }
                    }
                case .sevenDays:
                    AxisMarks(values: .stride(by: .day)) { value in
                        if let date = value.as(Date.self) {
                            AxisValueLabel(date.formatted(.dateTime.locale(AppLocalization.locale).weekday(.narrow)))
                        }
                    }
                case .thirtyDays:
                    AxisMarks(values: .stride(by: .day, count: 5)) { value in
                        if let date = value.as(Date.self) {
                            AxisValueLabel(date.formatted(.dateTime.locale(AppLocalization.locale).month(.abbreviated).day()))
                        }
                    }
                }
            }
            .frame(height: 120)
        }
        .glassCard()
    }
}

// MARK: - Helper Extensions

// MARK: - Subviews

struct CarStatusCard: View {
    let car: CarEntity
    let profile: VehicleProfile?

    private var vehicleTitle: String {
        if let profile {
            return "\(profile.modelDisplay) \(profile.year)"
        }
        return car.model
    }

    private var vehicleSubtitle: String? {
        guard let profile else { return nil }
        return profile.trimDisplay
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(car.name)
                        .font(.title2.bold())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vehicleTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                            .allowsTightening(true)
                        if let vehicleSubtitle {
                            Text(vehicleSubtitle)
                                .font(.subheadline)
                                .lineLimit(1)
                                .minimumScaleFactor(0.9)
                                .allowsTightening(true)
                        }
                    }
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: String(localized: "Percent Value", locale: AppLocalization.locale), locale: AppLocalization.locale, car.batteryLevel))
                    .font(.largeTitle.bold())
                    .foregroundStyle(.green)
                    .contentTransition(.numericText(value: Double(car.batteryLevel)))
                    .animation(.snappy, value: car.batteryLevel)
            }
            
            Divider()
            
            HStack {
                StatusGridItem(label: UnitsPreference.shared.distanceUnit == .kilometers ? "Odometer" : "Mileage", value: UnitsPreference.shared.formatDistance(car.odometerKm))
                Divider().frame(height: 24)
                StatusGridItem(label: "Version", value: firmwareDisplayValue)
                Divider().frame(height: 24)
                StatusGridItem(label: "Charging", value: car.isCharging ? String(localized: "Yes", locale: AppLocalization.locale) : String(localized: "No", locale: AppLocalization.locale))
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)
        .padding(.horizontal)
    }

    private var firmwareDisplayValue: String {
        let trimmed = car.firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "—" : trimmed
    }
}

struct StatusGridItem: View {
    let label: String
    let value: String
    
    var body: some View {
        let numericValue = Double(value.filter("0123456789.".contains)) ?? 0
        VStack(spacing: 4) {
            Text(value)
                .font(.system(.headline, design: .rounded))
                .fontWeight(.bold)
                .foregroundStyle(.primary)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .contentTransition(.numericText(value: numericValue))
                .animation(.snappy, value: value)
            
            Text(LocalizedStringKey(label))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct CircularGaugeView: View {
    let value: Double
    let maxValue: Double
    let label: String
    let subLabel: String
    
    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.2), lineWidth: 16)
            
            Circle()
                .trim(from: 0, to: value / maxValue)
                .stroke(
                    AngularGradient(
                        colors: [.green, .blue],
                        center: .center,
                        startAngle: .degrees(-90),
                        endAngle: .degrees(270)
                    ),
                    style: StrokeStyle(lineWidth: 16, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            
            VStack {
                Text(LocalizedStringKey(label))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                Text(LocalizedStringKey(subLabel))
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
    }
}

struct ChargeLevelChart: View {
    let dataPoints: [(Date, Double)]

    private var plottedPoints: [(Date, Double)] {
        SeriesDownsampler.minMaxTimeSeries(dataPoints, maxPoints: 220)
    }
    
    var body: some View {
        if plottedPoints.isEmpty {
            ContentUnavailableView(
                "No Data",
                systemImage: "chart.line.downtrend.xyaxis",
                description: Text("Battery history will appear here")
            )
        } else {
            Chart(plottedPoints, id: \.0) { date, level in
                LineMark(
                    x: .value("Time", date),
                    y: .value("Battery", level)
                )
                .foregroundStyle(Color.chargingGreen)
                
                AreaMark(
                    x: .value("Time", date),
                    y: .value("Battery", level)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.chargingGreen.opacity(0.3), Color.chargingGreen.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .chartYAxis {
                AxisMarks(position: .leading)
            }
        }
    }
}

struct StateTimelineView: View {
    let segments: [StateSegment]
    
    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(segments) { segment in
                    Rectangle()
                        .fill(colorForState(segment.state))
                        .frame(width: widthForSegment(segment, totalWidth: geometry.size.width))
                }
            }
        }
        .frame(height: 40)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
    }
    
    private func widthForSegment(_ segment: StateSegment, totalWidth: CGFloat) -> CGFloat {
        let totalDuration = segments.reduce(0) { $0 + $1.durationSeconds }
        guard totalDuration > 0 else { return 0 }
        return totalWidth * (segment.durationSeconds / totalDuration)
    }
    
    private func colorForState(_ state: CarStatus.State) -> Color {
        switch state {
        case .driving: return .drivingBlue
        case .charging, .supercharging: return .chargingGreen
        case .parked, .online: return .superchargingPurple
        case .asleep, .offline, .suspended: return .parkedGray
        }
    }
}

struct StateTimelineLegend: View {
    let segments: [StateSegment]
    
    var body: some View {
        VStack(spacing: 8) {
            ForEach(groupedSegments, id: \.state) { item in
                HStack {
                    Circle()
                        .fill(colorForState(item.state))
                        .frame(width: 12, height: 12)
                    
                    Text(LocalizedStringKey(item.state.rawValue.capitalized))
                        .font(.caption)
                    
                    Spacer()
                    
                    Text(String(format: String(localized: "Percent One Decimal", locale: AppLocalization.locale), locale: AppLocalization.locale, item.percentage))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
    
    private var groupedSegments: [(state: CarStatus.State, percentage: Double)] {
        let totalDuration = segments.reduce(0) { $0 + $1.durationSeconds }
        guard totalDuration > 0 else { return [] }
        
        var grouped: [CarStatus.State: Double] = [:]
        for segment in segments {
            grouped[segment.state, default: 0] += segment.durationSeconds
        }
        
        return grouped.map { (state: $0.key, percentage: ($0.value / totalDuration) * 100) }
            .sorted { $0.percentage > $1.percentage }
    }
    
    private func colorForState(_ state: CarStatus.State) -> Color {
        switch state {
        case .driving: return .drivingBlue
        case .charging, .supercharging: return .chargingGreen
        case .parked, .online: return .superchargingPurple
        case .asleep, .offline, .suspended: return .parkedGray
        }
    }
}

import SwiftUI
import Charts

struct ChargeDetailView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let charge: ChargeSession

    @State private var samples: [ChargeSample] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            BackgroundGradient.charging

            ScrollView {
                VStack(spacing: AppSpacing.sectionSpacing) {
                    headerCard
                    metricsGrid
                    chargeCurveSection
                    sessionDetailsSection
                }
                .padding(.vertical)
            }
        }
        .navigationTitle(LocalizedStringKey("Charge Details"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: charge.id) {
            await loadSamples()
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(charge.displayLocation)
                .font(.title3.bold())

            Text(dateRangeText)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text(charge.isDC ? "DC Fast Charge" : "AC Charge")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(charge.isDC ? Color.dcChargeRed : Color.acChargeBlue)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())

                Text(charge.durationFormatted)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .glassPill(padding: 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .padding(.horizontal)
    }

    private var metricsGrid: some View {
        LazyVGrid(columns: TileGridLayout.columns(for: horizontalSizeClass), spacing: TileGridLayout.spacing) {
            SquareMetricTile(
                title: "Energy Added",
                value: UnitsPreference.shared.formatEnergy(charge.energyAddedKWh)
            )

            SquareMetricTile(
                title: "Duration",
                value: charge.durationFormatted,
                subtitleIsVerbatim: true
            )

            SquareMetricTile(
                title: "SOC",
                value: socRangeText,
                subtitleIsVerbatim: true
            )

            SquareMetricTile(
                title: "Peak Power",
                value: formatPower(peakPower)
            )

            SquareMetricTile(
                title: "Avg Power",
                value: formatPower(averagePower)
            )

            SquareMetricTile(
                title: "Outside Temp",
                value: formatTemperature(outsideTempAverage)
            )
        }
        .tileDebugGridWidth()
        .padding(.horizontal, TileGridLayout.horizontalPadding)
    }

    private var chargeCurveSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Charging Curve")
                .font(.headline)

            if isLoading {
                ShimmerCardPlaceholder(lineCount: 4, minHeight: 200, isActive: true)
            } else if let errorMessage {
                ContentUnavailableView(
                    String(localized: "Charge data unavailable", locale: AppLocalization.locale),
                    systemImage: "bolt.slash",
                    description: Text(errorMessage)
                )
            } else if samples.isEmpty {
                ContentUnavailableView(
                    String(localized: "No Charge Samples", locale: AppLocalization.locale),
                    systemImage: "chart.line.downtrend.xyaxis",
                    description: Text("Charging details will appear here")
                )
            } else {
                ChargePowerChart(samples: samples, startDate: charge.startDate, endDate: charge.endDate)
                    .frame(height: 220)

                if samples.contains(where: { $0.batteryLevel != nil }) {
                    ChargeSOCChart(samples: samples, startDate: charge.startDate, endDate: charge.endDate)
                        .frame(height: 140)
                }

                ChargeTimeBoundsView(startDate: charge.startDate, endDate: charge.endDate)

                HeaterTimelineRow(segments: heaterSegments)
            }
        }
        .glassCard()
        .padding(.horizontal)
    }

    private var sessionDetailsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Session Details")
                .font(.headline)

            ChargeDetailRow(label: "Start", value: formattedDate(charge.startDate))
            ChargeDetailRow(label: "End", value: formattedDate(charge.endDate))
            ChargeDetailRow(label: "Energy Added", value: UnitsPreference.shared.formatEnergy(charge.energyAddedKWh))

            if let energyUsed = charge.energyUsedKWh {
                ChargeDetailRow(label: "Energy Used", value: UnitsPreference.shared.formatEnergy(energyUsed))
            }

            if let startSoc = charge.startSoc {
                ChargeDetailRow(label: "Start SOC", value: "\(startSoc)%")
            }

            if let endSoc = charge.endSoc {
                ChargeDetailRow(label: "End SOC", value: "\(endSoc)%")
            }

            if let usableSoc = lastSample?.usableBatteryLevel {
                ChargeDetailRow(label: "Usable SOC", value: "\(usableSoc)%")
            }

            if let idealRange = lastSample?.idealRangeKm {
                ChargeDetailRow(label: "Ideal Range", value: UnitsPreference.shared.formatDistance(idealRange))
            }

            if let ratedRange = lastSample?.ratedRangeKm {
                ChargeDetailRow(label: "Rated Range", value: UnitsPreference.shared.formatDistance(ratedRange))
            }

            if let rate = charge.chargeRateKmPerHour {
                ChargeDetailRow(label: "Charge Rate", value: UnitsPreference.shared.formatSpeed(rate))
            }

            if let maxPower = peakPower {
                ChargeDetailRow(label: "Peak Power", value: formatPower(maxPower))
            }

            if let averagePower {
                ChargeDetailRow(label: "Average Power", value: formatPower(averagePower))
            }

            if let avgVoltage {
                ChargeDetailRow(label: "Voltage", value: String(format: "%.0f V", locale: AppLocalization.locale, avgVoltage))
            }

            if let avgCurrent {
                ChargeDetailRow(label: "Current", value: String(format: "%.0f A", locale: AppLocalization.locale, avgCurrent))
            }

            if let avgPilotCurrent {
                ChargeDetailRow(label: "Pilot Current", value: String(format: "%.0f A", locale: AppLocalization.locale, avgPilotCurrent))
            }

            if let phaseText {
                ChargeDetailRow(label: "Phases", value: phaseText)
            }

            if let cableText {
                ChargeDetailRow(label: "Cable", value: cableText)
            }

            if let fastChargerText {
                ChargeDetailRow(label: "Fast Charger", value: fastChargerText)
            }

            ChargeDetailRow(label: "Battery Heating", value: heaterStatusText, secondary: heaterStatusDetail)

            if let outsideTempAverage {
                ChargeDetailRow(label: "Outside Temp", value: formatTemperature(outsideTempAverage))
            }
        }
        .glassCard()
        .padding(.horizontal)
    }

    private var dateRangeText: String {
        let formatter = DateIntervalFormatter()
        formatter.locale = AppLocalization.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: charge.startDate, to: charge.endDate)
    }

    private var socRangeText: String {
        guard let start = charge.startSoc, let end = charge.endSoc else { return "-" }
        return "\(start)% -> \(end)%"
    }

    private var peakPower: Double? {
        let sampleMax = samples.compactMap(\.chargerPowerKw).max()
        return sampleMax ?? charge.maxChargerPowerKW
    }

    private var lastSample: ChargeSample? {
        samples.last
    }

    private var averagePower: Double? {
        average(samples.compactMap(\.chargerPowerKw))
    }

    private var avgVoltage: Double? {
        average(samples.compactMap(\.chargerVoltage))
    }

    private var avgCurrent: Double? {
        average(samples.compactMap(\.chargerActualCurrent))
    }

    private var avgPilotCurrent: Double? {
        average(samples.compactMap(\.chargerPilotCurrent))
    }

    private var outsideTempAverage: Double? {
        if let temp = charge.tempC { return temp }
        return average(samples.compactMap(\.outsideTempC))
    }

    private var phaseText: String? {
        let phases = samples.compactMap(\.chargerPhases)
        guard !phases.isEmpty else { return nil }
        let counts = phases.reduce(into: [:]) { counts, value in
            counts[value, default: 0] += 1
        }
        let preferred = counts.max(by: { $0.value < $1.value })?.key
        guard let preferred else { return nil }
        return preferred == 1 ? "1 phase" : "\(preferred) phases"
    }

    private var cableText: String? {
        samples.first(where: { ($0.chargeCable ?? "").isEmpty == false })?.chargeCable
    }

    private var fastChargerText: String? {
        guard !samples.isEmpty else { return nil }
        let brand = samples.first(where: { ($0.fastChargerBrand ?? "").isEmpty == false })?.fastChargerBrand
        let type = samples.first(where: { ($0.fastChargerType ?? "").isEmpty == false })?.fastChargerType
        if let brand, let type { return "\(brand) \(type)" }
        if let brand { return brand }
        if let type { return type }
        if samples.contains(where: { $0.fastChargerPresent == true }) { return "Present" }
        return charge.isDC ? "Unknown" : nil
    }

    private var heaterStatusText: String {
        guard !samples.isEmpty else { return "-" }
        let heaterFlags = samples.map { sample in
            (sample.batteryHeaterOn == true) || (sample.batteryHeater == true)
        }
        let onCount = heaterFlags.filter { $0 }.count
        guard onCount > 0 else { return "Off" }
        let percentage = Int((Double(onCount) / Double(max(1, heaterFlags.count))) * 100.0)
        return "On (\(percentage)%)"
    }

    private var heaterStatusDetail: String? {
        let limited = samples.contains { sample in
            (sample.batteryHeaterNoPower == true) || (sample.notEnoughPowerToHeat == true)
        }
        return limited ? "Power limited" : nil
    }

    private func formatPower(_ value: Double?) -> String {
        guard let value else { return "-" }
        return String(format: "%.0f kW", locale: AppLocalization.locale, value)
    }

    private func formatTemperature(_ value: Double?) -> String {
        guard let value else { return "-" }
        return UnitsPreference.shared.formatTemperature(value)
    }

    private func formattedDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocalization.locale))
    }

    private func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private func loadSamples() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        guard let syncManager = appEnvironment.syncManager else {
            errorMessage = String(localized: "No connection configured", locale: AppLocalization.locale)
            return
        }

        do {
            let result = try await syncManager.fetchChargeSamples(for: charge.id)
            samples = result.sorted { $0.timestamp < $1.timestamp }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var heaterSegments: [HeaterSegment] {
        guard !samples.isEmpty else { return [] }
        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        let start = charge.startDate
        let end = max(charge.endDate, start)

        let initialSample = sorted.first(where: { $0.timestamp >= start }) ?? sorted[0]
        var currentState = isHeaterOn(initialSample)
        var cursor = start

        var segments: [HeaterSegment] = []
        for sample in sorted {
            let time = sample.timestamp
            if time < start { continue }
            if time > end { break }
            let state = isHeaterOn(sample)
            if state != currentState {
                let duration = time.timeIntervalSince(cursor)
                if duration > 0 {
                    segments.append(HeaterSegment(isOn: currentState, durationSeconds: duration))
                }
                currentState = state
                cursor = time
            }
        }

        let finalDuration = end.timeIntervalSince(cursor)
        if finalDuration > 0 {
            segments.append(HeaterSegment(isOn: currentState, durationSeconds: finalDuration))
        }

        return segments
    }

    private func isHeaterOn(_ sample: ChargeSample) -> Bool {
        (sample.batteryHeaterOn == true) || (sample.batteryHeater == true)
    }
}

private struct ChargePowerChart: View {
    let samples: [ChargeSample]
    let startDate: Date
    let endDate: Date

    private var powerSeries: [(Date, Double)] {
        var raw = samples.compactMap { sample -> (Date, Double)? in
            guard let power = sample.chargerPowerKw else { return nil }
            return (sample.timestamp, power)
        }
        raw.sort { $0.0 < $1.0 }
        if let first = raw.first, first.0 > startDate {
            raw.insert((startDate, first.1), at: 0)
        }
        if let last = raw.last, last.0 < endDate {
            raw.append((endDate, last.1))
        }
        return SeriesDownsampler.minMaxTimeSeries(raw, maxPoints: 220)
    }

    var body: some View {
        Chart {
            ForEach(powerSeries, id: \.0) { date, power in
                LineMark(
                    x: .value("Time", date),
                    y: .value("Power", power)
                )
                .foregroundStyle(Color.chargingGreen)
                .interpolationMethod(.catmullRom)

                AreaMark(
                    x: .value("Time", date),
                    y: .value("Power", power)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.chargingGreen.opacity(0.35), Color.chargingGreen.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.catmullRom)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading)
        }
        .chartXScale(domain: startDate...endDate)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                if let date = value.as(Date.self) {
                    AxisValueLabel(
                        date.formatted(.dateTime.locale(AppLocalization.locale).hour().minute())
                    )
                }
            }
        }
    }
}

private struct ChargeSOCChart: View {
    let samples: [ChargeSample]
    let startDate: Date
    let endDate: Date

    private var socSeries: [(Date, Double)] {
        var raw = samples.compactMap { sample -> (Date, Double)? in
            guard let soc = sample.batteryLevel else { return nil }
            return (sample.timestamp, Double(soc))
        }
        raw.sort { $0.0 < $1.0 }
        if let first = raw.first, first.0 > startDate {
            raw.insert((startDate, first.1), at: 0)
        }
        if let last = raw.last, last.0 < endDate {
            raw.append((endDate, last.1))
        }
        return SeriesDownsampler.minMaxTimeSeries(raw, maxPoints: 220)
    }

    var body: some View {
        Chart {
            ForEach(socSeries, id: \.0) { date, soc in
                LineMark(
                    x: .value("Time", date),
                    y: .value("SOC", soc)
                )
                .foregroundStyle(Color.acChargeBlue)
                .interpolationMethod(.catmullRom)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading)
        }
        .chartXScale(domain: startDate...endDate)
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
    }
}

private struct ChargeDetailRow: View {
    let label: String
    let value: String
    var secondary: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(label))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .font(.subheadline.weight(.semibold))
                if let secondary {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ChargeTimeBoundsView: View {
    let startDate: Date
    let endDate: Date

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Start")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(startDate.formatted(.dateTime.locale(AppLocalization.locale).hour().minute()))
                    .font(.caption.weight(.semibold))
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text("End")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(endDate.formatted(.dateTime.locale(AppLocalization.locale).hour().minute()))
                    .font(.caption.weight(.semibold))
            }
        }
    }
}

private struct HeaterTimelineRow: View {
    let segments: [HeaterSegment]

    private var hasHeaterOn: Bool {
        segments.contains { $0.isOn }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Battery Heater")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(hasHeaterOn ? "On" : "Off")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(hasHeaterOn ? Color.dcChargeRed : .secondary)
            }

            HeaterTimelineView(segments: segments)
        }
    }
}

private struct HeaterTimelineView: View {
    let segments: [HeaterSegment]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(segments) { segment in
                    Rectangle()
                        .fill(segment.isOn ? Color.dcChargeRed.opacity(0.85) : Color.white.opacity(0.15))
                        .frame(width: widthForSegment(segment, totalWidth: geometry.size.width))
                }
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    private func widthForSegment(_ segment: HeaterSegment, totalWidth: CGFloat) -> CGFloat {
        let totalDuration = segments.reduce(0) { $0 + $1.durationSeconds }
        guard totalDuration > 0 else { return 0 }
        return totalWidth * (segment.durationSeconds / totalDuration)
    }
}

private struct HeaterSegment: Identifiable {
    let id = UUID()
    let isOn: Bool
    let durationSeconds: Double
}

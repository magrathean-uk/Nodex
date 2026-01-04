import SwiftUI
import SwiftData

struct VehicleProfileWizard: View {
    enum Step: Int, CaseIterable {
        case model
        case year
        case trim
        case confirm

        var title: String {
            switch self {
            case .model: return "What model?"
            case .year: return "What year?"
            case .trim: return "Which version?"
            case .confirm: return "Confirm"
            }
        }

        var subtitle: String {
            switch self {
            case .model: return "We preselected your vehicle when possible."
            case .year: return "Choose the model year for your vehicle."
            case .trim: return "Select the trim that best matches your car."
            case .confirm: return "Review and confirm your vehicle profile."
            }
        }
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(AppEnvironment.self) private var appEnvironment

    let progress: (current: Int, total: Int)?
    let detectedCar: Car?
    let onComplete: () -> Void

    @State private var step: Step = .model
    @State private var selectedModelId: String?
    @State private var selectedYear: Int?
    @State private var selectedTrimId: String?
    @State private var showOverride = false
    @State private var overrideValue: Double = 0
    @State private var appliedDetection = false

    private let catalog = VehicleCatalogLoader.shared
    private let detection: DetectedVehicle

    init(progress: (current: Int, total: Int)?, detectedCar: Car?, onComplete: @escaping () -> Void) {
        self.progress = progress
        self.detectedCar = detectedCar
        self.onComplete = onComplete
        self.detection = VehicleDetector.detect(from: detectedCar)
    }

    var body: some View {
        OnboardingContainer(
            title: step.title,
            subtitle: step.subtitle,
            progress: progress,
            background: .default
        ) {
            VStack(alignment: .leading, spacing: AppSpacing.sectionSpacing) {
                Group {
                    switch step {
                    case .model:
                        modelSelectionView
                    case .year:
                        yearSelectionView
                    case .trim:
                        trimSelectionView
                    case .confirm:
                        confirmView
                    }
                }
                .id(step)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
                .animation(stepAnimation, value: step)
            }
        } bottomBar: {
            VehicleWizardBottomBar(
                showBack: step != .model,
                primaryTitle: step == .confirm ? "Finish" : "Next",
                primaryDisabled: !canProceed,
                onBack: handleBackAction,
                onPrimary: handlePrimaryAction
            )
        }
        .onAppear {
            guard !appliedDetection else { return }
            applyDetectionDefaults()
            appliedDetection = true
        }
        .onChange(of: selectedModelId) { _, _ in
            adjustDefaultsForModelChange()
        }
        .onChange(of: selectedYear) { _, _ in
            adjustTrimSelection()
        }
        .toolbar {
            if progress == nil && step != .model {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: handleBackAction) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                            Text(LocalizedStringKey("Back"))
                        }
                    }
                }
            }
        }
    }

    private var wizardStepHeader: some View {
        EmptyView()
    }

    private var modelSelectionView: some View {
        let models = catalog.catalog.models
        let primaryIds = ["models", "model3", "modelx", "modely"]
        let primaryModels = primaryIds.compactMap { id in
            models.first(where: { $0.id == id })
        }
        let otherModels = models.filter { model in
            model.id != "cybertruck" && !primaryIds.contains(model.id)
        }
        let gridModels = primaryModels + otherModels
        let cybertruck = models.first(where: { $0.id == "cybertruck" })

        return VStack(spacing: AppSpacing.interCardSpacing) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: AppSpacing.interCardSpacing) {
                ForEach(gridModels, id: \.id) { model in
                    VehicleModelCard(
                        title: modelTitle(for: model),
                        isSelected: selectedModelId == model.id,
                        isDetected: detection.modelId == model.id,
                        style: .compact
                    )
                    .onTapGesture {
                        selectedModelId = model.id
                    }
                }
            }

            if let cybertruck {
                VehicleModelCard(
                    title: modelTitle(for: cybertruck),
                    isSelected: selectedModelId == cybertruck.id,
                    isDetected: detection.modelId == cybertruck.id,
                    style: .wide
                )
                .onTapGesture {
                    selectedModelId = cybertruck.id
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var yearSelectionView: some View {
        let years = catalog.years(for: selectedModelId)
        return VStack(alignment: .leading, spacing: AppSpacing.contentSpacing) {
            if detection.year != nil, detection.modelId == selectedModelId {
                Text(LocalizedStringKey("Detected from VIN"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            GlassCard {
                ViewThatFits(in: .vertical) {
                    yearPicker(height: 160, years: years)
                    yearPicker(height: 140, years: years)
                    yearPicker(height: 120, years: years)
                }
            }
        }
    }

    private func yearPicker(height: CGFloat, years: [Int]) -> some View {
        Picker("Year", selection: Binding(get: {
            selectedYear ?? years.last ?? Calendar.current.component(.year, from: Date())
        }, set: { selectedYear = $0 })) {
            ForEach(years, id: \.self) { year in
                Text(String(year)).tag(year)
            }
        }
        .pickerStyle(.wheel)
        .frame(height: height)
    }

    private var trimSelectionView: some View {
        let trims = catalog.trims(for: selectedModelId, year: selectedYear ?? Calendar.current.component(.year, from: Date()))
        return VStack(alignment: .leading, spacing: AppSpacing.contentSpacing) {
            ForEach(trims, id: \.id) { trim in
                VehicleTrimRow(
                    trim: trim,
                    isSelected: selectedTrimId == trim.id
                )
                .onTapGesture {
                    selectedTrimId = trim.id
                }
            }
        }
    }

    private var confirmView: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sectionSpacing) {
            GlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(selectedModelDisplay)
                        .font(.headline)
                    let yearText = String(selectedYear ?? currentYear)
                    Text(verbatim: "\(yearText) · \(selectedTrimDisplay)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(selectedDriveType)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            GlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey("Estimates (for analytics only)"))
                        .font(.subheadline.weight(.semibold))
                    if let rangeText = estimatedRangeText {
                        Text(rangeText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle(isOn: $showOverride) {
                        Text(LocalizedStringKey("Adjust usable battery estimate"))
                    }
                    .toggleStyle(.switch)

                    if showOverride {
                        Slider(value: $overrideValue, in: overrideRange, step: 0.5)
                        let formattedOverride = String(format: "%.1f", locale: AppLocalization.locale, overrideValue)
                        Text(String(format: String(localized: "Custom usable estimate: %@ kWh", locale: AppLocalization.locale), locale: AppLocalization.locale, formattedOverride))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var canProceed: Bool {
        switch step {
        case .model:
            return selectedModelId != nil
        case .year:
            return selectedYear != nil
        case .trim:
            return selectedTrimId != nil
        case .confirm:
            return selectedModelId != nil && selectedYear != nil && selectedTrimId != nil
        }
    }

    private var selectedModelDisplay: String {
        catalog.model(for: selectedModelId)?.display ?? "—"
    }

    private var selectedTrimDisplay: String {
        guard let selectedYear else { return "—" }
        return catalog.trims(for: selectedModelId, year: selectedYear)
            .first(where: { $0.id == selectedTrimId })?.display ?? "—"
    }

    private var selectedDriveType: String {
        guard let selectedYear else { return "" }
        return catalog.trims(for: selectedModelId, year: selectedYear)
            .first(where: { $0.id == selectedTrimId })?.drive ?? ""
    }

    private var estimatedRangeText: String? {
        guard let selectedYear else { return nil }
        let range = catalog.estimatedUsableKWhRange(modelId: selectedModelId, year: selectedYear, trimId: selectedTrimId)
        guard let min = range.0, let max = range.1 else { return nil }
        let minFormatted = String(format: "%.0f", locale: AppLocalization.locale, min)
        let maxFormatted = String(format: "%.0f", locale: AppLocalization.locale, max)
        return String(format: String(localized: "Typical usable energy: ~%@–%@ kWh", locale: AppLocalization.locale), locale: AppLocalization.locale, minFormatted, maxFormatted)
    }

    private var overrideRange: ClosedRange<Double> {
        guard let selectedYear else { return 40...maxUsableBatteryKWh }
        let range = catalog.estimatedUsableKWhRange(modelId: selectedModelId, year: selectedYear, trimId: selectedTrimId)
        let min = range.0 ?? 40
        let maxValue = range.1 ?? maxUsableBatteryKWh
        return min...max(maxUsableBatteryKWh, maxValue)
    }

    private var currentYear: Int {
        Calendar.current.component(.year, from: Date())
    }

    private var maxUsableBatteryKWh: Double {
        let values = catalog.catalog.models
            .flatMap(\.yearBands)
            .flatMap(\.trims)
            .compactMap { $0.estUsableKWhMax ?? $0.estUsableKWhMin }
        return values.max() ?? 120
    }

    private var stepAnimation: Animation {
        .spring(response: 0.45, dampingFraction: 0.9)
    }

    private func previousStep() -> Step {
        Step(rawValue: max(0, step.rawValue - 1)) ?? .model
    }

    private func handleBackAction() {
        let previous = previousStep()
        guard previous != step else { return }
        withAnimation(stepAnimation) {
            step = previous
        }
    }

    private func modelTitle(for model: VehicleCatalogModel) -> String {
        switch model.id {
        case "models":
            return "S"
        case "model3":
            return "3"
        case "modelx":
            return "X"
        case "modely":
            return "Y"
        case "cybertruck":
            return "Cybertruck"
        default:
            return model.display
        }
    }

    private func handlePrimaryAction() {
        switch step {
        case .model:
            withAnimation(stepAnimation) { step = .year }
        case .year:
            withAnimation(stepAnimation) { step = .trim }
        case .trim:
            withAnimation(stepAnimation) { step = .confirm }
        case .confirm:
            saveProfile()
            onComplete()
        }
    }

    private func applyDetectionDefaults() {
        if let modelId = detection.modelId {
            selectedModelId = modelId
        } else {
            selectedModelId = catalog.catalog.models.first?.id
        }

        if let modelId = selectedModelId {
            let years = catalog.years(for: modelId)
            if let detectedYear = detection.year, years.contains(detectedYear) {
                selectedYear = detectedYear
            } else {
                selectedYear = years.last
            }
        }

        adjustTrimSelection()
    }

    private func adjustDefaultsForModelChange() {
        guard let modelId = selectedModelId else { return }
        let years = catalog.years(for: modelId)
        if let selectedYear, years.contains(selectedYear) == false {
            self.selectedYear = years.last
        } else if selectedYear == nil {
            selectedYear = years.last
        }
        adjustTrimSelection()
    }

    private func adjustTrimSelection() {
        guard let modelId = selectedModelId else { return }
        let year = selectedYear ?? currentYear
        let trims = catalog.trims(for: modelId, year: year)
        if let detectedTrim = detection.trimId,
           trims.contains(where: { $0.id == detectedTrim }) {
            selectedTrimId = detectedTrim
        } else if let car = detectedCar {
            let descriptor = [car.model, car.name].joined(separator: " ")
            if let bestMatch = VehicleDetector.bestTrimIdMatch(
                from: descriptor,
                modelId: modelId,
                year: year,
                catalog: catalog
            ),
            trims.contains(where: { $0.id == bestMatch }) {
                selectedTrimId = bestMatch
            }
        } else if selectedTrimId == nil || trims.contains(where: { $0.id == selectedTrimId }) == false {
            selectedTrimId = trims.first?.id
        }

        if let range = trims.first(where: { $0.id == selectedTrimId }) {
            let midpoint = ((range.estUsableKWhMin ?? 0) + (range.estUsableKWhMax ?? 0)) / 2
            let candidate = midpoint > 0 ? midpoint : overrideRange.lowerBound
            overrideValue = max(overrideRange.lowerBound, min(candidate, overrideRange.upperBound))
        }
    }

    private func saveProfile() {
        guard let modelId = selectedModelId,
              let year = selectedYear,
              let trimId = selectedTrimId,
              let model = catalog.model(for: modelId) else { return }

        let trims = catalog.trims(for: modelId, year: year)
        guard let trim = trims.first(where: { $0.id == trimId }) else { return }

        let range = catalog.estimatedUsableKWhRange(modelId: modelId, year: year, trimId: trimId)
        let override = showOverride ? overrideValue : nil

        let descriptor = FetchDescriptor<VehicleProfile>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.modelId = modelId
            existing.modelDisplay = model.display
            existing.year = year
            existing.trimId = trimId
            existing.trimDisplay = trim.display
            existing.driveType = trim.drive
            existing.estUsableKWhMin = range.0
            existing.estUsableKWhMax = range.1
            existing.userUsableKWhOverride = override
            existing.updatedAt = Date()
        } else {
            let profile = VehicleProfile(
                modelId: modelId,
                modelDisplay: model.display,
                year: year,
                trimId: trimId,
                trimDisplay: trim.display,
                driveType: trim.drive,
                estUsableKWhMin: range.0,
                estUsableKWhMax: range.1,
                userUsableKWhOverride: override
            )
            modelContext.insert(profile)
        }

        try? modelContext.save()

        Task {
            let now = Date()
            let from = Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
            try? await appEnvironment.syncManager?.refreshSnapshot(from: from, to: now)
        }
    }
}

private struct VehicleModelCard: View {
    enum Style {
        case compact
        case wide
    }

    let title: String
    let isSelected: Bool
    let isDetected: Bool
    let style: Style

    var body: some View {
        let minHeight = style == .wide
        ? AppLayout.buttonHeight + AppSpacing.xl
        : AppLayout.buttonHeight + AppSpacing.l

        VStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(style == .wide ? .title3.weight(.semibold) : .title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(AppSpacing.cardPadding)
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.7) : Color.white.opacity(0.08), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if isDetected {
                Text(LocalizedStringKey("Detected"))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.2), in: Capsule())
                    .foregroundStyle(.blue)
                    .padding(8)
            }
        }
    }
}

private struct VehicleWizardBottomBar: View {
    let showBack: Bool
    let primaryTitle: String
    let primaryDisabled: Bool
    let onBack: () -> Void
    let onPrimary: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let maxWidth = proxy.size.width > 0 ? proxy.size.width * 0.92 : 320
            HStack(spacing: AppSpacing.compactSpacing) {
                if showBack {
                    Button("Back", action: onBack)
                        .buttonStyle(OnboardingSecondaryButtonStyle())
                }

                Button(action: onPrimary) {
                    Text(LocalizedStringKey(primaryTitle))
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(OnboardingPrimaryButtonStyle())
                .disabled(primaryDisabled)
            }
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(height: AppLayout.buttonHeight)
    }
}

private struct VehicleTrimRow: View {
    let trim: VehicleTrim
    let isSelected: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(trim.display)
                        .font(.headline)
                    Spacer()
                    Text(trim.drive)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }

                if let min = trim.estUsableKWhMin, let max = trim.estUsableKWhMax {
                    let minFormatted = String(format: "%.0f", locale: AppLocalization.locale, min)
                    let maxFormatted = String(format: "%.0f", locale: AppLocalization.locale, max)
                    Text(String(format: String(localized: "Typical usable energy: ~%@–%@ kWh", locale: AppLocalization.locale), locale: AppLocalization.locale, minFormatted, maxFormatted))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
        )
    }
}

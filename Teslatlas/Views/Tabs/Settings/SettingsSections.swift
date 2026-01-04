import SwiftUI
import SwiftData

// Unified Settings sections to keep the tree lean.

struct SettingsHeaderSection: View {
    @Environment(SettingsViewModel.self) private var viewModel
    @Query(sort: \CarEntity.id) private var cars: [CarEntity]

    private var car: CarEntity? { cars.first }

    private var isConnected: Bool { viewModel.appEnvironment.dbConfiguration != nil }
    private var statusColor: Color {
        return isConnected ? .green : .red
    }
    private var statusLabel: String {
        return isConnected ? String(localized: "Connected", locale: AppLocalization.locale) : String(localized: "Not connected", locale: AppLocalization.locale)
    }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "car.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(car?.name ?? "Teslatlas")
                        .font(.headline)

                    Text(statusLabel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Image(systemName: "bolt.fill")
                    .foregroundStyle(statusColor)
                    .accessibilityLabel(statusLabel)
            }
            .padding(.vertical, 4)
        }
    }

}

struct VehicleSettingsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    var body: some View {
        Section("Vehicle") {
            Button("Vehicle Profile") {
                viewModel.showingVehicleConfig = true
            }
        }
    }
}

struct CarSelectionSection: View {
    @Environment(SettingsViewModel.self) private var viewModel
    @Query(sort: \CarEntity.id) private var cars: [CarEntity]
    @AppStorage("selectedCarId") private var selectedCarId: Int = 0

    var body: some View {
        if cars.count > 1 {
            Section("Car") {
                Picker("Active Car", selection: $selectedCarId) {
                    ForEach(cars, id: \.id) { car in
                        Text(String(format: String(localized: "%@ · %@", locale: AppLocalization.locale), locale: AppLocalization.locale, car.name, car.model))
                            .tag(car.id)
                    }
                }
                .onChange(of: selectedCarId) { _, newValue in
                    viewModel.selectCar(id: newValue)
                }
                .onAppear {
                    if selectedCarId == 0, let first = cars.first {
                        selectedCarId = first.id
                    }
                }

                Text("Switching cars refreshes local data for the selected vehicle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct ConnectionSettingsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel
    @State private var showAdvancedDetails = false

    var body: some View {
        Section("Connection") {
            if let dbConfig = viewModel.appEnvironment.dbConfiguration {
                LabeledContent("Data Source") {
                    Text("PostgreSQL Database")
                }

                DisclosureGroup("Advanced details", isExpanded: $showAdvancedDetails) {
                    LabeledContent("Host", value: dbConfig.host)
                    LabeledContent("Port", value: "\(dbConfig.port)")
                    LabeledContent("Database", value: dbConfig.databaseName)
                    LabeledContent("Username", value: dbConfig.user)
                }

                if let lastSync = UserDefaults.standard.object(forKey: "lastSyncDate") as? Date {
                    LabeledContent("Last Sync") {
                        Text(lastSync.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocalization.locale)))
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    viewModel.testConnection()
                } label: {
                    Text(LocalizedStringKey(viewModel.isTestingConnection ? "Testing" : "Test connection"))
                }
                .disabled(viewModel.isTestingConnection)
            } else {
                Text("No connection configured")
                    .foregroundStyle(.secondary)

                Button("Configure Connection") {
                    viewModel.resetOnboarding()
                }
            }
        }
    }
}

struct SyncDiagnosticsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = [.dropLeading]
        return formatter
    }()

    var body: some View {
        let diagnostics = viewModel.syncDiagnostics
        let hasAny = diagnostics.recentSyncDate != nil
            || diagnostics.traceFetchDate != nil
            || diagnostics.routePrefetchDate != nil

        Section("Sync Diagnostics") {
            if let recentDate = diagnostics.recentSyncDate {
                LabeledContent("Recent Sync") {
                    Text(recentDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocalization.locale)))
                        .foregroundStyle(.secondary)
                }
            }
            if let durationText = durationText(diagnostics.recentSyncDuration) {
                LabeledContent("Recent Duration", value: durationText)
            }
            if let drives = diagnostics.recentDriveCount, let charges = diagnostics.recentChargeCount {
                LabeledContent(
                    "Recent Rows",
                    value: String(
                        format: String(localized: "%lld drives, %lld charges", locale: AppLocalization.locale),
                        locale: AppLocalization.locale,
                        Int64(drives),
                        Int64(charges)
                    )
                )
            }

            if diagnostics.traceFetchDate != nil,
               let durationText = durationText(diagnostics.traceFetchDuration),
               let pointCount = diagnostics.traceFetchPointCount,
               let spanDays = diagnostics.traceFetchSpanDays {
                LabeledContent("Trace Fetch") {
                    Text(
                        String(
                            format: String(localized: "%lld points, %lldd, %@", locale: AppLocalization.locale),
                            locale: AppLocalization.locale,
                            Int64(pointCount),
                            Int64(spanDays),
                            durationText
                        )
                    )
                        .foregroundStyle(.secondary)
                }
            } else if let traceDate = diagnostics.traceFetchDate {
                LabeledContent("Trace Fetch") {
                    Text(traceDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocalization.locale)))
                        .foregroundStyle(.secondary)
                }
            }

            if diagnostics.routePrefetchDate != nil,
               let durationText = durationText(diagnostics.routePrefetchDuration),
               let driveCount = diagnostics.routePrefetchDriveCount {
                LabeledContent("Route Prefetch") {
                    Text(
                        String(
                            format: String(localized: "%lld drives, %@", locale: AppLocalization.locale),
                            locale: AppLocalization.locale,
                            Int64(driveCount),
                            durationText
                        )
                    )
                        .foregroundStyle(.secondary)
                }
            } else if let prefetchDate = diagnostics.routePrefetchDate {
                LabeledContent("Route Prefetch") {
                    Text(prefetchDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocalization.locale)))
                        .foregroundStyle(.secondary)
                }
            }

            if !hasAny {
                Text("No diagnostics recorded yet.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func durationText(_ duration: TimeInterval?) -> String? {
        guard let duration else { return nil }
        let formatter = Self.durationFormatter
        var calendar = Calendar.autoupdatingCurrent
        calendar.locale = AppLocalization.locale
        formatter.calendar = calendar
        if let formatted = formatter.string(from: duration) {
            return formatted
        }
        return String(format: String(localized: "%.1fs", locale: AppLocalization.locale), locale: AppLocalization.locale, duration)
    }
}

struct ResetSettingsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    var body: some View {
        Section("Reset") {
            Button("Reset App", role: .destructive) {
                viewModel.showingResetAppAlert = true
            }
            .disabled(viewModel.isSyncing)

            Text("Clears all local data, settings, and connection info, then restarts onboarding.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct ExportSettingsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    var body: some View {
        EmptyView()
    }
}

struct AppearanceSettingsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    var body: some View {
        @Bindable var viewModel = viewModel

        Section("Appearance") {
            Picker("Theme", selection: $viewModel.unitsPreference.appTheme) {
                ForEach(UnitsPreference.AppTheme.allCases, id: \.self) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }
        }
    }
}

struct AnalyticsSettingsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    var body: some View {
        @Bindable var viewModel = viewModel

        Section("Preferences") {
            Picker("Distance Units", selection: $viewModel.unitsPreference.distanceUnit) {
                ForEach(UnitsPreference.DistanceUnit.allCases, id: \.self) { unit in
                    Text(unit.displayName).tag(unit)
                }
            }

            Picker("Temperature Units", selection: $viewModel.unitsPreference.temperatureUnit) {
                ForEach(UnitsPreference.TemperatureUnit.allCases, id: \.self) { unit in
                    Text(unit.displayName).tag(unit)
                }
            }

            Picker("Overview Data Range", selection: $viewModel.unitsPreference.overviewDataRange) {
                ForEach(UnitsPreference.OverviewDataRange.allCases, id: \.self) { range in
                    Text(range.displayName).tag(range)
                }
            }

            Toggle("Show Gross Consumption", isOn: $viewModel.unitsPreference.showGrossConsumption)

            Text("Units are automatically detected from your region but can be customized here.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct PrivacyDiagnosticsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    var body: some View {
        @Bindable var viewModel = viewModel

        Section("Privacy & Diagnostics") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Teslatlas does not collect or share your data. Connections are made directly to your PostgreSQL database on your network. No analytics or telemetry.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SubscriptionSettingsSection: View {
    @Environment(SettingsViewModel.self) private var viewModel

    var body: some View {
        Section("Subscription") {
            switch viewModel.subscriptionManager.status {
            case .active(let renewalDate):
                if let date = renewalDate {
                    LabeledContent("Status") { Text("Active") }
                    LabeledContent("Renews On") {
                        Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(AppLocalization.locale)))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    LabeledContent("Status") { Text("Active") }
                }

            case .trial(let endDate):
                LabeledContent("Status") { Text("Trial") }
                LabeledContent("Ends On") {
                    Text(endDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(AppLocalization.locale)))
                        .foregroundStyle(.secondary)
                }

            case .inactive:
                LabeledContent("Status") { Text("Inactive") }

            case .unknown:
                LabeledContent("Status") { Text("Unknown") }
            }

            if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                Link("Manage Subscription", destination: url)
            }

            Button("Restore Purchases") {
                Task {
                    try? await viewModel.subscriptionManager.restore()
                }
            }
        }
    }
}

struct DebugSettingsSection: View {
    var body: some View {
        EmptyView()
    }
}

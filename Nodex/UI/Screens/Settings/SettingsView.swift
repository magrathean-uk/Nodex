import Foundation
import StoreKit
import SwiftUI
import UniformTypeIdentifiers
import os

// UI fixes: consistent section spacing and swipe-to-delete clipping.
struct SettingsView: View {
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @State private var settings: SettingsState
    @State private var showingOnboarding = false
    @State private var editingServer: HostConfig?
    @State private var subscriptionErrorMessage = ""
    @State private var showSubscriptionError = false
    @State private var showDemoModeAlert = false
    @State private var showResetConfirmation = false
    @State private var showPaywall = false
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 0

    init(viewModel: AppViewModel) {
        _settings = State(initialValue: SettingsState(viewModel: viewModel))
    }

    var body: some View {
        ScreenScaffold {
            if let status = activeServerStatus {
                StatusCapsule(
                    title: status.title,
                    subtitle: status.subtitle,
                    icon: "server.rack",
                    statusIcon: status.icon,
                    statusColor: status.color
                )
            }

            serverSection
            connectionSection
            pollingSection
            insightsSection
            securitySection
            appearanceSection
            legalSection
            subscriptionSection
            resetSection
        }
        .navigationTitle("Settings")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .navigationDestination(
            isPresented: Binding(
                get: { editingServer != nil },
                set: { isPresented in
                    if !isPresented {
                        editingServer = nil
                    }
                }
            )
        ) {
            if let server = editingServer {
                ServerDetailView(server: server, settings: settings)
            }
        }
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(draft: ServerDraft.prefilled()) { server, shouldConnect in
                settings.addServer(server)
                if shouldConnect || settings.autoConnect {
                    Task {
                        await settings.connect(
                            assumeConnected: shouldConnect, preservePrefetch: true)
                    }
                }
                showingOnboarding = false
            }
            .presentationDetents([.large])
        }
        .alert("Subscription", isPresented: $showSubscriptionError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(subscriptionErrorMessage)
        }
        .alert("Demo Mode", isPresented: $showDemoModeAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Adding servers is disabled in demo mode.")
        }
        .alert("Reset App?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive) {
                settings.resetAppData()
                hasCompletedOnboarding = false
                showingOnboarding = false
                editingServer = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove all servers, credentials, history, and preferences. The app will start fresh.")
        }
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }
}

extension SettingsView {
    fileprivate var serverSection: some View {
        let listedServers = settings.serversSortedForSwitcher
        return VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Servers")
            Card {
                if listedServers.isEmpty {
                    Text("No servers configured yet.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(listedServers.enumerated()), id: \.element.id) {
                            index, server in
                            CardRow(
                                title: server.displayName,
                                subtitle: server.hostname,
                                action: {
                                    editingServer = server
                                },
                                accessory: {
                                    if settings.isFavoriteServer(server.id) {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                            .foregroundStyle(DS.warning)
                                    }
                                    statusPill(for: server)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                        .foregroundStyle(DS.textTertiary)
                                }
                            )

                            if index != listedServers.count - 1 {
                                CardDivider()
                            }
                        }
                    }
                }

                if !settings.servers.isEmpty {
                    CardDivider()
                }

                if settings.isDemoMode {
                    CardRow(
                        title: "Add Server",
                        subtitle: "Disabled in demo mode",
                        leadingIcon: "lock.fill",
                        leadingIconColor: DS.textSecondary,
                        action: { showDemoModeAlert = true }
                    )
                } else {
                    CardRow(title: "Add Server", action: { showingOnboarding = true })
                }
            }
        }
    }

    private func settingsSectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(DS.textTertiary)
            .tracking(0.5)
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusPill(for server: HostConfig) -> some View {
        let isActive = server.id == settings.selectedServerID
        let isConnected = isActive && settings.connectionState == .connected
        let text = isConnected ? "Active" : (isActive ? "Idle" : "Inactive")
        let style: DSChipStyle =
            isConnected ? .statusSuccess : (isActive ? .statusWarning : .statusNeutral)
        return DSChip(text: text, style: style)
    }

    fileprivate var connectionSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Connection")
            Card {
                CardRow(
                    title: "Auto-connect",
                    accessory: {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { settings.autoConnect },
                                set: { settings.setAutoConnect($0) }
                            )
                        )
                        .labelsHidden()
                        .tint(DS.accentPrimary)
                    }
                )
            }
        }
    }

    fileprivate var resetSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Reset")
            Card {
                CardRow(
                    title: "Reset App",
                    subtitle: "Wipes all data and starts fresh.",
                    leadingIcon: "trash.fill",
                    leadingIconColor: DS.destructive,
                    action: { showResetConfirmation = true }
                )
            }
        }
    }

    fileprivate var pollingSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Polling & Alerts")
            Card {
                if let active = activeServerBinding {
                    CardRow(
                        title: "Poll interval",
                        value: "\(active.wrappedValue.pollIntervalSeconds)s",
                        isMonospaced: true,
                        accessory: {
                            StepperControl(
                                value: active.pollIntervalSeconds,
                                range: 2...120,
                                step: 1,
                                unitSuffix: "s"
                            )
                        }
                    )
                    CardDivider()
                    Menu {
                        Picker("", selection: active.alertLookbackMinutes) {
                            Text("15 min").tag(15)
                            Text("30 min").tag(30)
                            Text("60 min").tag(60)
                            Text("120 min").tag(120)
                        }
                    } label: {
                        CardRow(
                            title: "Alert lookback",
                            value: "\(active.wrappedValue.alertLookbackMinutes) min",
                            isMonospaced: true,
                            accessory: {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DS.textSecondary)
                                    .padding(.leading, 8)
                                    .padding(.vertical, 8)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    CardDivider()
                    CardRow(
                        title: "Public IP lookup",
                        subtitle: "Queries ifconfig.me from the server",
                        accessory: {
                            Toggle("", isOn: active.publicIPEnabled)
                                .labelsHidden()
                                .tint(DS.accentPrimary)
                        }
                    )
                    Text("Intervals below 5s may increase load on your device and server.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                } else {
                    Text("Select a server to adjust polling settings.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    fileprivate var securitySection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Security")
            Card {
                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: "SSH Key Library",
                        value: "\(count) key\(count == 1 ? "" : "s")",
                        leadingIcon: "key.horizontal",
                        leadingIconColor: DS.accentPrimary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    fileprivate var insightsSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Insights")
            Card {
                NavigationLink {
                    HistoryView()
                } label: {
                    CardRow(
                        title: "Metrics History",
                        subtitle: "Review CPU, memory, and disk trends",
                        leadingIcon: "chart.xyaxis.line",
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    fileprivate var appearanceSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Appearance")
            Card {
                Menu {
                    Picker("Theme", selection: $themeSelection) {
                        Label("Use Device Settings", systemImage: "gear").tag(0)
                        Label("Light Mode", systemImage: "sun.max").tag(1)
                        Label("Dark Mode", systemImage: "moon").tag(2)
                    }
                } label: {
                    CardRow(
                        title: "Theme",
                        value: themeLabel,
                        accessory: {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DS.textSecondary)
                                .padding(.leading, 8)
                                .padding(.vertical, 8)
                        }
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    fileprivate var legalSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Legal & Support")
            Card {
                CardRow(
                    title: "Privacy Policy",
                    action: {
                        if let url = URL(string: "https://magrathean.uk/apps/nodex/privacy") {
                            openURL(url)
                        }
                    },
                    accessory: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                            .foregroundStyle(DS.textTertiary)
                    }
                )
                CardDivider()
                CardRow(
                    title: "Terms of Service",
                    action: {
                        if let url = URL(string: "https://magrathean.uk/apps/nodex/terms") {
                            openURL(url)
                        }
                    },
                    accessory: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                            .foregroundStyle(DS.textTertiary)
                    }
                )
                CardDivider()
                CardRow(
                    title: "Contact Developer",
                    action: {
                        if let url = URL(string: "mailto:contact+nodex@magrathean.uk") {
                            openURL(url)
                        }
                    },
                    accessory: {
                        Image(systemName: "envelope")
                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                            .foregroundStyle(DS.textTertiary)
                    }
                )
            }
        }
    }

    fileprivate var subscriptionSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Subscription")
            Card {
                switch subscriptionManager.status {
                case .active(let renewalDate):
                    CardRow(title: "Status", value: "Active")
                    if let date = renewalDate {
                        CardDivider()
                        CardRow(
                            title: "Renews On",
                            value: date.formatted(
                                Date.FormatStyle(date: .abbreviated, time: .omitted))
                        )
                    }

                case .trial(let endDate):
                    CardRow(title: "Status", value: "Trial")
                    CardDivider()
                    CardRow(
                        title: "Ends On",
                        value: endDate.formatted(
                            Date.FormatStyle(date: .abbreviated, time: .omitted))
                    )

                case .inactive:
                    CardRow(title: "Status", value: "Inactive")
                    CardDivider()
                    CardRow(title: "Subscribe to Nodex", action: { showPaywall = true })

                case .unknown:
                    CardRow(title: "Status", value: "Unknown")
                    CardDivider()
                    CardRow(title: "Subscribe to Nodex", action: { showPaywall = true })
                }

                CardDivider()
                CardRow(
                    title: "Manage Subscription",
                    action: {
                        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                            openURL(url)
                        }
                    })
                CardDivider()
                CardRow(title: "Restore Purchases", action: restoreSubscription)

            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(onSubscribed: { showPaywall = false })
                .environmentObject(subscriptionManager)
        }
    }

    fileprivate var activeServerBinding: Binding<HostConfig>? {
        guard let selected = settings.selectedServerID,
            let current = settings.servers.first(where: { $0.id == selected })
        else {
            return nil
        }
        return Binding(
            get: {
                settings.servers.first(where: { $0.id == current.id }) ?? current
            },
            set: { updated in
                if settings.servers.contains(where: { $0.id == updated.id }) {
                    settings.updateServer(updated)
                }
            }
        )
    }

    fileprivate var activeServerStatus:
        (title: String, subtitle: String, icon: String, color: Color)?
    {
        guard let selected = settings.selectedServerID,
            let server = settings.servers.first(where: { $0.id == selected })
        else {
            return nil
        }
        let isConnected = settings.connectionState == .connected
        let subtitle = isConnected ? "Connected" : "Inactive"
        let icon = isConnected ? "checkmark.circle.fill" : "minus.circle.fill"
        let color = isConnected ? Color.green : Color.gray
        return (server.displayName, subtitle, icon, color)
    }

    fileprivate var themeLabel: String {
        switch themeSelection {
        case 1: return "Light"
        case 2: return "Dark"
        default: return "System"
        }
    }

    private var themeBinding: Binding<Int> {
        Binding(
            get: { themeSelection },
            set: { themeSelection = $0 }
        )
    }

    private func restoreSubscription() {
        Task {
            do {
                try await subscriptionManager.restore()
                if !subscriptionManager.isSubscribed {
                    subscriptionErrorMessage = "No active subscription found"
                    showSubscriptionError = true
                }
            } catch {
                subscriptionErrorMessage = error.localizedDescription
                showSubscriptionError = true
            }
        }
    }
}

struct ServerDetailView: View {
    private let settings: SettingsState
    @Environment(\.dismiss) private var dismiss
    @State private var workingServer: HostConfig
    @State private var authChoice: ServerDraft.AuthChoice
    @State private var password: String = ""
    @State private var keyData: Data?
    @State private var showingPicker = false
    @State private var showKeyLibraryPicker = false
    @State private var showPowerActionAlert = false
    @State private var selectedPowerAction: ServerPowerAction?
    @State private var sudoPassword = ""
    @State private var savedSudoPassword: String = ""  // For persisting to Keychain
    @State private var shouldClearSavedSudoPassword = false
    @State private var powerActionResult: String?
    @State private var isPowerActionInProgress = false
    @State private var portText: String = ""
    @State private var showDeleteConfirmation = false
    @State private var hasSavedPassword: Bool
    @State private var hasSavedSudoPassword: Bool
    @State private var passwordlessSudo: Bool

    private enum Field: Hashable { case port }
    @FocusState private var focusedField: Field?

    private var isDemoServer: Bool {
        settings.isDemoMode && workingServer.id == settings.demoServerID
    }

    init(server: HostConfig, settings: SettingsState) {
        self.settings = settings
        _workingServer = State(initialValue: server)
        _portText = State(initialValue: "\(server.port)")
        var initialHasSavedPassword = false
        var initialHasSavedSudoPassword = false

        switch server.authMethod {
        case .password(let id):
            _authChoice = State(initialValue: .password)
            initialHasSavedPassword = KeychainHelper.read(id: id) != nil
        case .keyData(let id):
            _authChoice = State(initialValue: .sshKey)
            if let data = KeychainHelper.read(id: id) {
                _keyData = State(initialValue: data)
            }
        case .keyFile:
            _authChoice = State(initialValue: .sshKey)
            _keyData = State(initialValue: nil)
        case .none:
            _authChoice = State(initialValue: .none)
        }

        if let sudoID = server.sudoKeychainID, KeychainHelper.read(id: sudoID) != nil {
            initialHasSavedSudoPassword = true
        }

        _hasSavedPassword = State(initialValue: initialHasSavedPassword)
        _hasSavedSudoPassword = State(initialValue: initialHasSavedSudoPassword)
        _passwordlessSudo = State(initialValue: server.passwordlessSudo)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(DS.textTertiary)
            .tracking(0.5)
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ScreenScaffold {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Host")
                Card {
                    CardRow(
                        title: "Display name",
                        action: nil
                    )
                    .overlay(alignment: .trailing) {
                        TextField("", text: $workingServer.displayName)
                            .textFieldStyle(.plain)
                            .foregroundStyle(DS.textSecondary)
                            .multilineTextAlignment(.trailing)
                            .padding(.trailing, DS.rowHorizontalPadding)
                    }
                    CardDivider()
                    CardRow(title: "Host")
                        .overlay(alignment: .trailing) {
                            TextField("", text: $workingServer.hostname)
#if os(iOS)
                                .textInputAutocapitalization(.never)
#endif
                                .textContentType(.none)
                                .textFieldStyle(.plain)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                        }
                    CardDivider()
                    CardRow(title: "Port")
                        .overlay(alignment: .trailing) {
                            TextField("", text: $portText)
                                .focused($focusedField, equals: .port)
                                .keyboardType(.numberPad)
                                .textContentType(.none)
                                .textFieldStyle(.plain)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                                .onChange(of: portText) { old, newValue in
                                    let filtered = newValue.filter(\.isNumber)
                                    if filtered != newValue { portText = filtered }
                                    workingServer.port = Int(filtered) ?? workingServer.port
                                }
                        }
                    CardDivider()
                    CardRow(
                        title: "Distribution",
                        value: workingServer.distro.displayName,
                        accessory: {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DS.textSecondary)
                        }
                    )
                    .overlay {
                        Picker("", selection: $workingServer.distro) {
                            ForEach(DistroFamily.allCases) { distro in
                                Text(distro.displayName).tag(distro)
                            }
                        }
                        .pickerStyle(.menu)
                        .opacity(0.02)
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Authentication")
                Card {
                    CardRow(title: "Username")
                        .overlay(alignment: .trailing) {
                            Group {
#if os(iOS)
                            NoAutofillTextField(
                                text: $workingServer.username,
                                placeholder: "",
                                keyboardType: .asciiCapable
                            )
#else
                            NoAutofillTextField(
                                text: $workingServer.username,
                                placeholder: ""
                            )
#endif
                            }
                            .multilineTextAlignment(.trailing)
                            .padding(.trailing, DS.rowHorizontalPadding)
                        }
                    CardDivider()
                    DSSegmentedControl(
                        selection: $authChoice,
                        options: ServerDraft.AuthChoice.allCases,
                        label: {
                            switch $0 {
                            case .password: return "Password"
                            case .sshKey: return "Key"
                            case .none: return "Later"
                            }
                        }
                    )
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.vertical, 10)
                    CardDivider()
                    switch authChoice {
                    case .password:
                        CardRow(title: "Password")
                            .overlay(alignment: .trailing) {
                                NoAutofillSecureField(
                                    text: $password,
                                    placeholder: hasSavedPassword ? "Unchanged" : "Required"
                                )
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                            }
                    case .sshKey:
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: keyData != nil ? "checkmark.circle.fill" : "key.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(keyData != nil ? DS.success : DS.textTertiary)
                                Text(keyData != nil ? "Key loaded" : "No key selected")
                                    .font(DS.rowSubtitleFont)
                                    .foregroundStyle(keyData != nil ? DS.textPrimary : DS.textSecondary)
                            }
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.top, 12)
                            CardDivider()
                            CardRow(title: "Import Private Key", leadingIcon: "square.and.arrow.down", action: { showingPicker = true })
                            CardDivider()
                            CardRow(title: "Choose from Library", leadingIcon: "key.horizontal", leadingIconColor: DS.accentPrimary, action: { showKeyLibraryPicker = true })
                        }
                        .padding(.bottom, 4)
                    case .none:
                        Text("Credentials can be added later in settings.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.vertical, 10)
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Sudo Password")
                Card {
                    CardRow(title: "Passwordless sudo") {
                        // trailing toggle
                    }
                    .overlay(alignment: .trailing) {
                        Toggle("", isOn: $passwordlessSudo)
                            .labelsHidden()
                            .padding(.trailing, DS.rowHorizontalPadding)
                            .onChange(of: passwordlessSudo) { _, enabled in
                                if enabled {
                                    savedSudoPassword = ""
                                    shouldClearSavedSudoPassword = true
                                    hasSavedSudoPassword = false
                                }
                            }
                    }
                    if !passwordlessSudo {
                        CardDivider()
                        CardRow(title: "Password")
                            .overlay(alignment: .trailing) {
                                NoAutofillSecureField(
                                    text: $savedSudoPassword,
                                    placeholder: hasSavedSudoPassword ? "Saved" : "Optional"
                                )
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                            }
                    }
                    Text(
                        passwordlessSudo
                            ? "Using passwordless sudo — no password required for elevated commands."
                            : "Used for elevated commands like journal access and power actions. Saved securely in Keychain."
                    )
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.vertical, 10)
                    if hasSavedSudoPassword && !passwordlessSudo {
                        CardDivider()
                        CardRow(
                            title: "Clear saved password",
                            leadingIcon: "trash",
                            leadingIconColor: DS.destructive,
                            action: {
                                shouldClearSavedSudoPassword = true
                                savedSudoPassword = ""
                                hasSavedSudoPassword = false
                            }
                        )
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Connection")
                Card {
                    CardRow(
                        title: "Connected",
                        accessory: {
                            let isConnected = connectionBinding.wrappedValue
                            Chip(
                                text: isConnected ? "Connected" : "Offline",
                                color: isConnected ? DS.accentPrimary : DS.textSecondary
                            )
                            Toggle("", isOn: connectionBinding).labelsHidden()
                                .tint(DS.accentPrimary)
                        }
                    )
                    CardDivider()
                    CardRow(title: "Status", value: statusText)
                    CardDivider()
                    CardRow(
                        title: "Favorite",
                        accessory: {
                            Toggle("", isOn: favoriteBinding)
                                .labelsHidden()
                                .tint(DS.accentPrimary)
                        }
                    )
                    if workingServer.id != settings.selectedServerID {
                        CardDivider()
                        CardRow(
                            title: "Mark as active",
                            action: {
                                settings.selectServer(workingServer.id)
                                if settings.autoConnect {
                                    Task { await settings.connect() }
                                }
                            })
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Power Actions")
                Card {
                    if settings.selectedServerID == workingServer.id
                        && settings.connectionState == .connected
                    {
                        VStack(spacing: 0) {
                            ForEach(ServerPowerAction.allCases, id: \.self) { action in
                                CardRow(
                                    title: action.displayName,
                                    leadingIcon: action.icon,
                                    leadingIconColor: powerActionIconColor(action),
                                    action: {
                                        handlePowerActionTap(action)
                                    }
                                )
                                .foregroundStyle(
                                    action.isDestructive ? DS.destructive : DS.textPrimary
                                )
                                .disabled(isPowerActionInProgress)
                                if action != ServerPowerAction.allCases.last {
                                    CardDivider()
                                }
                            }
                        }
                        if let result = powerActionResult {
                            Text(result)
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(
                                    result.hasPrefix("✓") ? DS.success : DS.destructive
                                )
                                .padding(.horizontal, DS.rowHorizontalPadding)
                                .padding(.vertical, 8)
                        }
                    } else {
                        Text("Connect to this server to use power actions.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.vertical, 10)
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                Card {
                    if isDemoServer {
                        CardRow(
                            title: "Delete Server",
                            subtitle: "Disabled in demo mode."
                        )
                    } else {
                        CardRow(
                            title: "Delete Server",
                            subtitle: "This removes the server and all its saved credentials.",
                            leadingIcon: "trash.fill",
                            leadingIconColor: DS.destructive,
                            action: { showDeleteConfirmation = true }
                        )
                        .foregroundStyle(DS.destructive)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                        .stroke(DS.destructive.opacity(0.3), lineWidth: 1)
                )
            }
        }
        .navigationTitle(workingServer.displayName)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
            }
        }
        .alert("Delete \(workingServer.displayName)?", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                settings.deleteServer(workingServer.id)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove the server and all its saved credentials. This cannot be undone.")
        }
        .onDisappear {
            persist()
        }
        .sheet(isPresented: $showPowerActionAlert) {
            PasswordPromptSheet(
                title: selectedPowerAction?.displayName ?? "Confirm Action",
                message:
                    "Are you sure you want to \(selectedPowerAction?.displayName.lowercased() ?? "perform this action")? This action cannot be undone.",
                confirmTitle: selectedPowerAction?.displayName ?? "Execute",
                confirmRole: .destructive,
                password: $sudoPassword,
                onConfirm: { password in
                    sudoPassword = password
                    if let action = selectedPowerAction {
                        performPowerAction(action, sudoPassword: password)
                    }
                },
                onCancel: {
                    selectedPowerAction = nil
                }
            )
            .presentationDetents([.height(300)])
        }
        .onChange(of: authChoice) { old, newValue in
            if newValue == .password { password = "" }
            if newValue == .sshKey { keyData = nil }
        }
        .fileImporter(
            isPresented: $showingPicker, allowedContentTypes: [.data, .item, .text],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    do {
                        let data = try await Task.detached {
                            let accessGranted = url.startAccessingSecurityScopedResource()
                            defer {
                                if accessGranted { url.stopAccessingSecurityScopedResource() }
                            }
                            return try Data(contentsOf: url)
                        }.value
                        try validatePrivateKeyData(data)
                        await MainActor.run {
                            keyData = data
                        }
                    } catch {
                        Logger.ui.error("Key import failed: \(error.localizedDescription)")
                    }
                }
            case .failure(let error):
                Logger.ui.error("Key import failed: \(error.localizedDescription)")
            }
        }
        .sheet(isPresented: $showKeyLibraryPicker) {
            KeyLibraryPickerSheet { record in
                if let data = SSHKeyStore.shared.keyData(for: record) {
                    keyData = data
                }
                showKeyLibraryPicker = false
            }
        }
    }

    private var connectionBinding: Binding<Bool> {
        Binding<Bool>(
            get: {
                settings.selectedServerID == workingServer.id
                    && settings.connectionState == .connected
            },
            set: { newValue in
                if newValue {
                    settings.selectServer(workingServer.id)
                    Task { await settings.connect() }
                } else {
                    settings.disconnect()
                }
            }
        )
    }

    private var favoriteBinding: Binding<Bool> {
        Binding<Bool>(
            get: {
                settings.isFavoriteServer(workingServer.id)
            },
            set: { newValue in
                let isFavorite = settings.isFavoriteServer(workingServer.id)
                if isFavorite != newValue {
                    settings.toggleFavoriteServer(workingServer.id)
                }
            }
        )
    }

    private var statusText: String {
        if settings.selectedServerID != workingServer.id {
            return "Inactive"
        }
        switch settings.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .disconnected: return "Disconnected"
        case .error(let msg): return msg
        }
    }

    private func persist() {
        var updated = workingServer
        let stableAuthID = KeychainID.auth(for: workingServer.id)
        let previousAuthID: String? = {
            switch workingServer.authMethod {
            case .password(let id), .keyData(let id):
                return id
            case .keyFile, .none:
                return nil
            }
        }()

        func migrateKeychainIDIfNeeded(from oldID: String, to newID: String) -> String {
            guard oldID != newID else { return oldID }
            guard let data = KeychainHelper.read(id: oldID) else { return oldID }
            do {
                try KeychainHelper.save(id: newID, data: data)
                KeychainHelper.delete(id: oldID)
                return newID
            } catch {
                return oldID
            }
        }

        switch authChoice {
        case .password:
            if !password.isEmpty {
                try? KeychainHelper.save(id: stableAuthID, data: Data(password.utf8))
                updated.authMethod = .password(keychainID: stableAuthID)
                hasSavedPassword = true
                if let previousAuthID, previousAuthID != stableAuthID {
                    KeychainHelper.delete(id: previousAuthID)
                }
            } else if case .password(let existingID) = workingServer.authMethod {
                let migrated = migrateKeychainIDIfNeeded(from: existingID, to: stableAuthID)
                if migrated != existingID {
                    updated.authMethod = .password(keychainID: migrated)
                }
            }
        case .sshKey:
            if let keyData {
                try? KeychainHelper.save(id: stableAuthID, data: keyData)
                updated.authMethod = .keyData(keychainID: stableAuthID)
                if let previousAuthID, previousAuthID != stableAuthID {
                    KeychainHelper.delete(id: previousAuthID)
                }
            } else if case .keyData = workingServer.authMethod {
                // Key data was loaded from keychain at init but not re-imported;
                // preserve the existing key auth instead of wiping it.
                break
            } else {
                if let previousAuthID {
                    KeychainHelper.delete(id: previousAuthID)
                }
                updated.authMethod = .none
            }
            hasSavedPassword = false
        case .none:
            if let previousAuthID {
                KeychainHelper.delete(id: previousAuthID)
            }
            updated.authMethod = .none
            hasSavedPassword = false
        }

        // Save sudo password if provided
        let stableSudoID = KeychainID.sudo(for: workingServer.id)
        if !savedSudoPassword.isEmpty {
            try? KeychainHelper.save(id: stableSudoID, data: Data(savedSudoPassword.utf8))
            if let existingID = workingServer.sudoKeychainID, existingID != stableSudoID {
                KeychainHelper.delete(id: existingID)
            }
            updated.sudoKeychainID = stableSudoID
            hasSavedSudoPassword = true
            shouldClearSavedSudoPassword = false
        } else if shouldClearSavedSudoPassword {
            if let existingID = workingServer.sudoKeychainID {
                KeychainHelper.delete(id: existingID)
            }
            updated.sudoKeychainID = nil
            hasSavedSudoPassword = false
            shouldClearSavedSudoPassword = false
        } else if let existingID = workingServer.sudoKeychainID, existingID != stableSudoID {
            let migrated = migrateKeychainIDIfNeeded(from: existingID, to: stableSudoID)
            if migrated != existingID {
                updated.sudoKeychainID = migrated
            }
        }

        updated.passwordlessSudo = passwordlessSudo
        if passwordlessSudo {
            if let existingID = workingServer.sudoKeychainID {
                KeychainHelper.delete(id: existingID)
            }
            updated.sudoKeychainID = nil
        }

        settings.updateServer(updated)
    }

    private func handlePowerActionTap(_ action: ServerPowerAction) {
        selectedPowerAction = action
        Task {
            if let saved = await settings.getSudoPassword() {
                performPowerAction(action, sudoPassword: saved, allowPromptOnFailure: true)
            } else {
                await MainActor.run {
                    showPowerActionAlert = true
                }
            }
        }
    }

    private func performPowerAction(
        _ action: ServerPowerAction,
        sudoPassword: String,
        allowPromptOnFailure: Bool = false
    ) {
        isPowerActionInProgress = true
        powerActionResult = nil

        Task {
            let result = await settings.serverPowerAction(action, sudoPassword: sudoPassword)

            await MainActor.run {
                var shouldClearSelection = true
                switch result {
                case .success(let message):
                    powerActionResult = "✓ \(message)"
                case .failure(let error):
                    powerActionResult = "✗ \(error)"
                    let shouldPrompt = allowPromptOnFailure && shouldPromptForSudo(error)
                    if shouldPrompt {
                        self.sudoPassword = ""
                        showPowerActionAlert = true
                        selectedPowerAction = action
                        shouldClearSelection = false
                    }
                }
                isPowerActionInProgress = false
                self.sudoPassword = ""
                if shouldClearSelection {
                    selectedPowerAction = nil
                }
            }
        }
    }

    private func powerActionIconColor(_ action: ServerPowerAction) -> Color {
        switch action {
        case .reboot: return DS.warning.opacity(0.8)
        case .shutdown: return DS.destructive.opacity(0.7)
        case .poweroff: return DS.destructive
        }
    }

    private func shouldPromptForSudo(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("sudo")
            || lower.contains("permission")
            || lower.contains("password")
            || lower.contains("authentication")
    }

}

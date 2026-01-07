import Foundation
import StoreKit
import SwiftUI
import UniformTypeIdentifiers

// UI fixes: consistent section spacing and swipe-to-delete clipping.
struct SettingsView: View {
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @State private var settings: SettingsState
    @State private var showingOnboarding = false
    @State private var editingServer: HostConfig?
    @State private var subscriptionErrorMessage = ""
    @State private var showSubscriptionError = false
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 2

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
            appearanceSection
            toolsSection
            legalSection
            subscriptionSection
        }
        .navigationTitle("")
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
                            assumeConnected: shouldConnect, preservePrefetch: shouldConnect)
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
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }
}

extension SettingsView {
    fileprivate var serverSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            DSSectionHeader(title: "Servers")
            Card {
                if settings.servers.isEmpty {
                    Text("No servers configured yet.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.servers.enumerated()), id: \.element.id) {
                            index, server in
                            CardRow(
                                title: server.displayName,
                                subtitle: server.hostname,
                                action: {
                                    editingServer = server
                                },
                                accessory: {
                                    statusPill(for: server)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                        .foregroundStyle(DS.textTertiary)
                                }
                            )

                            if index != settings.servers.count - 1 {
                                CardDivider()
                            }
                        }
                    }
                }

                if !settings.servers.isEmpty {
                    CardDivider()
                }

                CardRow(title: "Add Server", action: { showingOnboarding = true })
            }
        }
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
            DSSectionHeader(title: "Connection")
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
                    }
                )
            }
        }
    }

    fileprivate var pollingSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            DSSectionHeader(title: "Polling & Alerts")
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

    fileprivate var appearanceSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            DSSectionHeader(title: "Appearance")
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

    @ViewBuilder
    fileprivate var toolsSection: some View {
        if FeatureFlags.dockerUIEnabled {
            VStack(alignment: .leading, spacing: DS.cardSpacing) {
                DSSectionHeader(title: "Tools")
                Card {
                    NavigationLink {
                        DockerView()
                    } label: {
                        CardRow(
                            title: "Docker",
                            subtitle: "Manage containers and images",
                            leadingIcon: "shippingbox",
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
    }

    fileprivate var legalSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            DSSectionHeader(title: "Legal & Support")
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
            DSSectionHeader(title: "Subscription")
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
                    VStack(alignment: .leading, spacing: 6) {
                        Text(subscriptionTrialText)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Text(subscriptionPriceText)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.vertical, 10)
                    CardDivider()
                    CardRow(title: "Start free trial", action: startSubscription)
                        .disabled(subscriptionManager.isLoading)

                case .unknown:
                    CardRow(title: "Status", value: "Unknown")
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

                #if DEBUG || DEV_UNLOCK
                    CardDivider()
                    CardRow(
                        title: "Dev: Unlock All Features",
                        accessory: {
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: {
                                        UserDefaults.standard.bool(forKey: "com.nodex.devUnlock")
                                    },
                                    set: {
                                        UserDefaults.standard.set($0, forKey: "com.nodex.devUnlock")
                                        Task { await subscriptionManager.refreshStatus() }
                                    }
                                )
                            )
                            .labelsHidden()
                            .tint(DS.accent)
                        }
                    )
                #endif
            }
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

    private var subscriptionTrialText: String {
        if let offer = subscriptionManager.product?.subscription?.introductoryOffer {
            let unit = offer.period.unit.displayName(count: offer.period.value)
            return "Free for \(offer.period.value) \(unit)"
        }
        return "Free for 7 days"
    }

    private var subscriptionPriceText: String {
        guard let product = subscriptionManager.product,
            let period = product.subscription?.subscriptionPeriod
        else {
            return "Then £15/year"
        }
        let unit = period.unit.displayName(count: period.value)
        return "Then £10 per \(unit)"
    }

    private func startSubscription() {
        Task {
            do {
                try await subscriptionManager.purchase()
            } catch {
                if case SubscriptionError.userCancelled = error {
                    return
                }
                subscriptionErrorMessage = error.localizedDescription
                showSubscriptionError = true
            }
        }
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
    @State private var showPowerActionAlert = false
    @State private var selectedPowerAction: ServerPowerAction?
    @State private var sudoPassword = ""
    @State private var savedSudoPassword: String = ""  // For persisting to Keychain
    @State private var powerActionResult: String?
    @State private var isPowerActionInProgress = false
    @State private var portText: String = ""
    @State private var showDeleteConfirmation = false

    init(server: HostConfig, settings: SettingsState) {
        self.settings = settings
        _workingServer = State(initialValue: server)
        _portText = State(initialValue: "\(server.port)")

        switch server.authMethod {
        case .password(let id):
            _authChoice = State(initialValue: .password)
            if KeychainHelper.read(id: id) != nil {
                // Determine if we have a saved password without loading it into the UI
            }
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
    }

    var body: some View {
        ScreenScaffold {
            VStack(alignment: .leading, spacing: 8) {
                DSSectionHeader(title: "Host")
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
                                .textInputAutocapitalization(.never)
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
                                .textContentType(.none)
                                .textFieldStyle(.plain)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                                .onChange(of: portText) { _, newValue in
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

            VStack(alignment: .leading, spacing: 8) {
                DSSectionHeader(title: "Authentication")
                Card {
                    CardRow(title: "Username")
                        .overlay(alignment: .trailing) {
                            NoAutofillTextField(
                                text: $workingServer.username,
                                placeholder: "",
                                keyboardType: .asciiCapable
                            )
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
                        VStack(alignment: .leading, spacing: 8) {
                            Text(keyData != nil ? "Key loaded" : "No key selected")
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                                .padding(.horizontal, DS.rowHorizontalPadding)
                                .padding(.top, 8)
                            CardRow(title: "Import Private Key", action: { showingPicker = true })
                        }
                        .padding(.bottom, 8)
                    case .none:
                        Text("Credentials can be added later in settings.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.vertical, 10)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                DSSectionHeader(title: "Sudo Password")
                Card {
                    CardRow(title: "Password")
                        .overlay(alignment: .trailing) {
                            NoAutofillSecureField(
                                text: $savedSudoPassword,
                                placeholder: hasSavedSudoPassword ? "Saved" : "Optional"
                            )
                            .multilineTextAlignment(.trailing)
                            .padding(.trailing, DS.rowHorizontalPadding)
                        }
                    Text(
                        "Used for elevated commands like journal access and power actions. Saved securely in Keychain."
                    )
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.vertical, 10)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                DSSectionHeader(title: "Connection")
                Card {
                    CardRow(
                        title: "Connected",
                        accessory: {
                            Toggle("", isOn: connectionBinding).labelsHidden()
                        }
                    )
                    CardDivider()
                    CardRow(title: "Status", value: statusText)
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

            VStack(alignment: .leading, spacing: 8) {
                DSSectionHeader(title: "Power Actions")
                Card {
                    if settings.selectedServerID == workingServer.id
                        && settings.connectionState == .connected
                    {
                        VStack(spacing: 0) {
                            ForEach(ServerPowerAction.allCases, id: \.self) { action in
                                CardRow(
                                    title: action.displayName,
                                    action: {
                                        selectedPowerAction = action
                                        showPowerActionAlert = true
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

            VStack(alignment: .leading, spacing: 8) {
                DSSectionHeader(title: "Danger Zone")
                Card {
                    CardRow(
                        title: "Delete Server",
                        subtitle: "This removes the server from your list and disconnects it.",
                        action: { showDeleteConfirmation = true }
                    )
                }
            }
        }
        .navigationTitle(workingServer.displayName)
        .confirmationDialog("Delete Server?", isPresented: $showDeleteConfirmation) {
            Button("Delete \(workingServer.displayName)", role: .destructive) {
                settings.deleteServer(workingServer.id)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the server from your list and disconnects it.")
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
                        performPowerAction(action)
                    }
                },
                onCancel: {
                    selectedPowerAction = nil
                }
            )
            .presentationDetents([.height(300)])
        }
        .onChange(of: authChoice) { _, newValue in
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
                do {
                    keyData = try Data(contentsOf: url)
                } catch {
                    debugPrint("Key import failed: \(error.localizedDescription)")
                }
            case .failure(let error):
                debugPrint("Key import failed: \(error.localizedDescription)")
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
        let credID = workingServer.id.uuidString

        switch authChoice {
        case .password:
            if !password.isEmpty {
                try? KeychainHelper.save(id: credID, data: Data(password.utf8))
                updated.authMethod = .password(keychainID: credID)
            }
        case .sshKey:
            if let keyData {
                try? KeychainHelper.save(id: credID, data: keyData)
                updated.authMethod = .keyData(keychainID: credID)
            } else {
                updated.authMethod = .none
            }
        case .none:
            KeychainHelper.delete(id: credID)
            updated.authMethod = .none
        }

        // Save sudo password if provided
        let sudoCredID = "sudo-\(workingServer.id.uuidString)"
        if !savedSudoPassword.isEmpty {
            try? KeychainHelper.save(id: sudoCredID, data: Data(savedSudoPassword.utf8))
            updated.sudoKeychainID = sudoCredID
        }

        settings.updateServer(updated)
    }

    private func performPowerAction(_ action: ServerPowerAction) {
        isPowerActionInProgress = true
        powerActionResult = nil

        Task {
            let result = await settings.serverPowerAction(action, sudoPassword: sudoPassword)

            await MainActor.run {
                switch result {
                case .success(let message):
                    powerActionResult = "✓ \(message)"
                case .failure(let error):
                    powerActionResult = "✗ \(error)"
                }
                isPowerActionInProgress = false
                sudoPassword = ""
                selectedPowerAction = nil
            }
        }
    }

    private var hasSavedPassword: Bool {
        if case .password = workingServer.authMethod {
            return true
        }
        return false
    }

    private var hasSavedSudoPassword: Bool {
        workingServer.sudoKeychainID != nil
            && KeychainHelper.read(id: workingServer.sudoKeychainID!) != nil
    }
}

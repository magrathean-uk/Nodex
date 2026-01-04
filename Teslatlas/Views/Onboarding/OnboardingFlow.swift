//
//  OnboardingFlow.swift
//  Teslatlas
//
//  Complete onboarding flow

import SwiftUI

struct OnboardingFlow: View {
    @Environment(AppEnvironment.self) var appEnvironment

    private enum Step: Int, CaseIterable {
        case welcome
        case accessGuide
        case connection
        case carSelection
        case vehicleProfile
        case trial
        case initialSync
    }

    @State private var step: Step = .welcome
    @State private var availableCars: [Car] = []
    @State private var selectedCar: Car?
    @State private var showAccessGuide = true
    
    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .welcome:
                    WelcomeView(progress: progress(for: .welcome), onContinue: {
                        showAccessGuide = true
                        withAnimation(stepAnimation) { step = .accessGuide }
                    })
                case .accessGuide:
                    DatabaseAccessGuideView(
                        progress: progress(for: .accessGuide),
                        onContinue: {
                            withAnimation(stepAnimation) { step = .connection }
                        }
                    )
                case .connection:
                    ConnectionConfigurationView(
                        progress: progress(for: .connection),
                        onSuccess: {
                            if shouldSelectCar {
                                withAnimation(stepAnimation) { step = .carSelection }
                            } else {
                                if let car = availableCars.first {
                                    applySelectedCar(car)
                                }
                                withAnimation(stepAnimation) { step = .vehicleProfile }
                            }
                        },
                        onDetectedCars: { cars in
                            availableCars = cars
                            if let current = selectedCar, cars.contains(where: { $0.id == current.id }) {
                                selectedCar = current
                            } else {
                                selectedCar = cars.first
                            }
                        }
                    )
                case .carSelection:
                    CarSelectionView(
                        progress: progress(for: .carSelection),
                        cars: availableCars,
                        selectedCarId: selectedCar?.id
                    ) { car in
                        applySelectedCar(car)
                        withAnimation(stepAnimation) { step = .vehicleProfile }
                    }
                case .vehicleProfile:
                    VehicleProfileWizard(
                        progress: progress(for: .vehicleProfile),
                        detectedCar: selectedCar
                    ) {
                        // TESTING: Skip trial step
                        withAnimation(stepAnimation) { step = .initialSync }
                    }
                case .trial:
                    SubscriptionTrialView(
                        progress: progress(for: .trial),
                        onComplete: {
                            withAnimation(stepAnimation) { step = .initialSync }
                        }
                    )
                case .initialSync:
                    InitialSyncView(
                        progress: progress(for: .initialSync),
                        onComplete: {
                            withAnimation(stepAnimation) { appEnvironment.completeOnboarding() }
                        }
                    )
                }
            }
            .transition(stepTransition)
            .animation(stepAnimation, value: step)
            .toolbar {
                if step != .welcome && step != .initialSync {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: goBack) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.backward")
                                Text("Back")
                            }
                        }
                    }
                }
            }
        }
    }
    
    private func goBack() {
        guard let previous = previousStep(from: step) else { return }
        withAnimation(stepAnimation) { step = previous }
    }

    private var activeSteps: [Step] {
        var steps: [Step] = [.welcome]
        if showAccessGuide {
            steps.append(.accessGuide)
        }
        steps.append(.connection)
        if shouldSelectCar {
            steps.append(.carSelection)
        }
        steps.append(contentsOf: [.vehicleProfile, .trial, .initialSync])
        return steps
    }

    private var shouldSelectCar: Bool {
        availableCars.count > 1
    }

    private var stepTransition: AnyTransition {
        .opacity.combined(with: .move(edge: .trailing))
    }

    private var stepAnimation: Animation {
        .spring(response: 0.45, dampingFraction: 0.9)
    }

    private func progress(for step: Step) -> (current: Int, total: Int)? {
        guard let index = activeSteps.firstIndex(of: step) else { return nil }
        return (current: index, total: activeSteps.count)
    }

    private func previousStep(from step: Step) -> Step? {
        guard let index = activeSteps.firstIndex(of: step), index > 0 else { return nil }
        return activeSteps[index - 1]
    }

    private func applySelectedCar(_ car: Car) {
        selectedCar = car
        UserDefaults.standard.set(car.id, forKey: "selectedCarId")
    }
}

private struct OnboardingScrollProxyKey: EnvironmentKey {
    static let defaultValue: ScrollViewProxy? = nil
}

extension EnvironmentValues {
    var onboardingScrollProxy: ScrollViewProxy? {
        get { self[OnboardingScrollProxyKey.self] }
        set { self[OnboardingScrollProxyKey.self] = newValue }
    }
}

// MARK: - Onboarding Container

struct OnboardingContainer<Content: View, BottomBar: View>: View {
    let title: String
    let subtitle: String?
    let helperTitle: String?
    let onHelperTap: (() -> Void)?
    let progress: (current: Int, total: Int)?
    let background: BackgroundGradient
    let scrolls: Bool
    let contentPadding: EdgeInsets
    @ViewBuilder let content: Content
    @ViewBuilder let bottomBar: BottomBar

    init(
        title: String,
        subtitle: String? = nil,
        helperTitle: String? = nil,
        onHelperTap: (() -> Void)? = nil,
        progress: (current: Int, total: Int)? = nil,
        background: BackgroundGradient = .animatedDefault,
        scrolls: Bool = true,
        contentPadding: EdgeInsets = EdgeInsets(
            top: 0,
            leading: AppSpacing.screenPadding,
            bottom: AppSpacing.sectionSpacing,
            trailing: AppSpacing.screenPadding
        ),
        @ViewBuilder content: () -> Content,
        @ViewBuilder bottomBar: () -> BottomBar
    ) {
        self.title = title
        self.subtitle = subtitle
        self.helperTitle = helperTitle
        self.onHelperTap = onHelperTap
        self.progress = progress
        self.background = background
        self.scrolls = scrolls
        self.contentPadding = contentPadding
        self.content = content()
        self.bottomBar = bottomBar()
    }

    var body: some View {
        ZStack {
            background
                .ignoresSafeArea()

            Group {
                if scrolls {
                    ScrollViewReader { proxy in
                        ScrollView {
                            contentStack
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .environment(\.onboardingScrollProxy, proxy)
                    }
                } else {
                    contentStack
                }
            }
        }
        .pinnedCTA {
            bottomBar
        }
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sectionSpacing) {
            OnboardingHeader(
                title: title,
                subtitle: subtitle,
                helperTitle: helperTitle,
                onHelperTap: onHelperTap,
                progress: progress
            )
            .padding(.horizontal, AppSpacing.screenPadding)
            .padding(.top, AppSpacing.sectionSpacing)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(contentPadding)
        }
    }
}

struct OnboardingHeader: View {
    let title: String
    let subtitle: String?
    let helperTitle: String?
    let onHelperTap: (() -> Void)?
    let progress: (current: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.compactSpacing) {
            if !title.isEmpty {
                Text(LocalizedStringKey(title))
                    .font(AppTypography.onboardingTitle)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let subtitle {
                Text(LocalizedStringKey(subtitle))
                    .font(AppTypography.onboardingSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let helperTitle, let onHelperTap {
                Button(LocalizedStringKey(helperTitle), action: onHelperTap)
                    .font(AppTypography.footnote)
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 2)
            }
        }
    }
}

// MARK: - Welcome View

struct WelcomeView: View {
    let progress: (current: Int, total: Int)?
    let onContinue: () -> Void
    
    var body: some View {
        OnboardingContainer(
            title: "",
            subtitle: nil,
            progress: progress,
            background: .default
        ) {
            VStack(spacing: 20) {
                ViewThatFits(in: .vertical) {
                    heroIcon(size: 108)
                    heroIcon(size: 92)
                    heroIcon(size: 80)
                }

                VStack(spacing: AppSpacing.compactSpacing) {
                    Text("PostgreSQL (TeslaMate) in your pocket.")
                        .font(AppTypography.onboardingTitle)
                        .lineLimit(3)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: AppSpacing.contentSpacing) {
                    FeatureRow(icon: "server.rack", text: "Connects to your self-hosted PostgreSQL database (TeslaMate).")
                    FeatureRow(icon: "eye.slash.fill", text: "Read-only, no changes made to the database or car.")
                    FeatureRow(icon: "lock.shield.fill", text: "No telemetry, we do not collect any data, everything stays on phone and database.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard()
            }
            .frame(maxWidth: .infinity, alignment: .center)
        } bottomBar: {
            OnboardingBottomBar(primaryTitle: "Start", onPrimary: onContinue)
        }
    }

    @ViewBuilder
    private func heroIcon(size: CGFloat) -> some View {
        Image("AppIconOnboarding")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 16, x: 0, y: 10)
    }
}

struct FeatureRow: View {
    let icon: String
    let text: String
    
    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.blue)
                .frame(width: 32)
            
            Text(LocalizedStringKey(text))
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }
}

// MARK: - Connection Configuration View (DB)

struct DatabaseAccessGuideView: View {
    let progress: (current: Int, total: Int)?
    let onContinue: () -> Void
    @State private var showingWhySheet = false

    private let defaultComposeSnippet = """
version: "3"

services:
  teslamate:
    image: teslamate/teslamate:latest
    environment:
      - DATABASE_HOST=database
      - DATABASE_PORT=5432

  grafana:
    image: teslamate/grafana:latest
    environment:
      - DATABASE_HOST=database

  database:
    image: postgres:18-trixie
    expose:
      - "5432"
    environment:
      - POSTGRES_USER=teslamate
      - POSTGRES_PASSWORD=${INTERNAL_PASSWORD}
      - POSTGRES_DB=teslamate

  # other services omitted for clarity
"""

    private let updatedComposeSnippet = """
version: "3"

services:
  teslamate:
    image: teslamate/teslamate:latest
    environment:
      - DATABASE_HOST=database
      - DATABASE_PORT=5432

  grafana:
    image: teslamate/grafana:latest
    environment:
      - DATABASE_HOST=database

  database:
    image: postgres:18-trixie
    ports:
      - "5432:5432"
    environment:
      - POSTGRES_USER=teslamate
      - POSTGRES_PASSWORD=${INTERNAL_PASSWORD}
      - POSTGRES_DB=teslamate

  # other services omitted for clarity
"""

    private let restartCommand = """
docker-compose up -d
"""

    var body: some View {
        OnboardingContainer(
            title: "Allow Local Access",
            subtitle: "Your database runs in Docker, but it cannot be reached with the default settings.",
            progress: progress
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Add a port mapping to your docker-compose.yml so Postgres is reachable on your LAN.")
                    .font(.body)
                    .foregroundStyle(.secondary)

                Button {
                    showingWhySheet = true
                } label: {
                    Label("Why is this required?", systemImage: "info.circle")
                }
                .buttonStyle(.bordered)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Step 1 — Edit docker-compose.yml")
                        .font(.headline)
                    Text("Replace expose with ports under the database service.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Default")
                        .font(.subheadline.weight(.semibold))
                    Text(defaultComposeSnippet)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Updated")
                        .font(.subheadline.weight(.semibold))
                    updatedComposeSnippetView
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Step 2 — Restart containers")
                        .font(.headline)
                    Text(restartCommand)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                OnboardingInlineNotice(
                    text: "If you use a firewall, allow port 5432/tcp on your server.",
                    kind: .info
                )
            }
        } bottomBar: {
            OnboardingBottomBar(primaryTitle: "Continue", onPrimary: onContinue)
        }
        .onAppear {
            LocalNetworkAccessRequester.requestAccessIfNeeded()
        }
        .sheet(isPresented: $showingWhySheet) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Why this is required")
                            .font(.title2.bold())

                        Text("Your database runs inside Docker, which keeps it isolated from your local network. Your iPhone cannot connect unless port 5432 is exposed on the host.")
                            .foregroundStyle(.secondary)

                        Text("Adding the port mapping makes Postgres reachable on your LAN only. It does not expose your Tesla account or your car.")
                            .foregroundStyle(.secondary)

                        Text("If you are on a private network, this is the simplest and safest setup for local access.")
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                }
                .navigationTitle("Local Access")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showingWhySheet = false }
                    }
                }
            }
        }
    }

    private var updatedComposeSnippetView: Text {
        let highlight = "    ports:\n      - \"5432:5432\"\n"
        let fullText = updatedComposeSnippet
        var attributed = AttributedString(fullText)
        attributed.foregroundColor = .secondary
        if let range = attributed.range(of: highlight) {
            var highlightAttributes = AttributeContainer()
            highlightAttributes.foregroundColor = .red
            attributed[range].setAttributes(highlightAttributes)
        }
        return Text(attributed)
    }
}

struct OnboardingCodeCard: View {
    let title: String
    let code: String
    let tint: Color
    var collapsedLineLimit: Int = 8
    @State private var isExpanded = false

    init(title: String, code: String, tint: Color, collapsedLineLimit: Int = 8, startsExpanded: Bool = false) {
        self.title = title
        self.code = code
        self.tint = tint
        self.collapsedLineLimit = collapsedLineLimit
        _isExpanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(LocalizedStringKey(title))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(tint.opacity(0.15), in: Capsule())

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Text(LocalizedStringKey(isExpanded ? "Collapse" : "Expand"))
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(isExpanded ? nil : collapsedLineLimit)
                    .fixedSize(horizontal: true, vertical: true)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppSpacing.m)
            }
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
        }
    }
}

struct ConnectionConfigurationView: View {
    @Environment(AppEnvironment.self) var appEnvironment
    @Environment(LogService.self) var logService
    @Environment(\.onboardingScrollProxy) private var scrollProxy
    let progress: (current: Int, total: Int)?
    
    @State private var isTestingConnection = false
    @State private var connectionError: String?
    @State private var connectionSuccess = false
    @State private var successHapticTrigger = 0
    @State private var showPassword = false
    @State private var attemptedConnect = false
    @FocusState private var focusedField: Field?
    // DB Fields (no shipped defaults)
    @State private var host = ""
    @State private var port = "5432"
    @State private var database = "teslamate"
    @State private var username = "teslamate"
    @State private var password = ""
    
    let onSuccess: () -> Void
    let onDetectedCars: ([Car]) -> Void

    private enum Field {
        case host
        case port
        case database
        case username
        case password
    }
    
    var body: some View {
        OnboardingContainer(
            title: "Connect to Database",
            subtitle: "Connect to your PostgreSQL database on your local network.",
            progress: progress,
            background: .default
        ) {
            connectionContent
        } bottomBar: {
            connectionBottomBar
        }
        .onAppear {
            if let config = appEnvironment.dbConfiguration, host.isEmpty {
                host = config.host
                port = String(config.port)
                database = config.databaseName
                username = config.user
                password = config.password
            }

            #if DEBUG
            if host.isEmpty {
                let environment = ProcessInfo.processInfo.environment
                host = environment["TESLAMATE_HOST"] ?? UserDefaults.standard.string(forKey: "debugHost") ?? host
                port = environment["TESLAMATE_PORT"] ?? UserDefaults.standard.string(forKey: "debugPort") ?? port
                database = environment["TESLAMATE_DB"] ?? UserDefaults.standard.string(forKey: "debugDatabase") ?? database
                username = environment["TESLAMATE_USER"] ?? UserDefaults.standard.string(forKey: "debugUsername") ?? username
                if let envPassword = environment["TESLAMATE_PASSWORD"], !envPassword.isEmpty {
                    password = envPassword
                }
            }

        #endif
        }
        .onChange(of: focusedField) { _, newValue in
            scrollToFocusedField(newValue)
        }
        .onChange(of: host) { _, _ in resetConnectionState() }
        .onChange(of: port) { _, _ in resetConnectionState() }
        .onChange(of: database) { _, _ in resetConnectionState() }
        .onChange(of: username) { _, _ in resetConnectionState() }
        .onChange(of: password) { _, _ in resetConnectionState() }
        .sensoryFeedback(.success, trigger: successHapticTrigger)
    }

    private var connectionContent: some View {
            VStack(alignment: .leading, spacing: AppSpacing.sectionSpacing) {
                OnboardingFieldGroup(title: "Connection") {
                    OnboardingLabeledField(label: "Host") {
                        TextField("192.168.1.2", text: $host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .textContentType(.none)
                            .focused($focusedField, equals: .host)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .port }
                    }
                    .id(Field.host)

                    if let hostError, attemptedConnect {
                        Text(hostError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    OnboardingLabeledField(label: "Port") {
                    TextField("5432", text: $port)
                        .keyboardType(.numberPad)
                        .textContentType(.none)
                        .focused($focusedField, equals: .port)
                }
                .id(Field.port)

                if let portError, attemptedConnect {
                    Text(portError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                OnboardingLabeledField(label: "Database") {
                    TextField("teslamate", text: $database)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.none)
                        .focused($focusedField, equals: .database)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .username }
                }
                .id(Field.database)

                if let databaseError, attemptedConnect {
                    Text(databaseError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            OnboardingFieldGroup(title: "Credentials") {
                OnboardingLabeledField(label: "Username") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.none)
                        .focused($focusedField, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .password }
                }
                .id(Field.username)

                if let usernameError, attemptedConnect {
                    Text(usernameError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                OnboardingLabeledField(label: "Password") {
                    HStack(spacing: 8) {
                        Group {
                            if showPassword {
                                TextField("Password", text: $password)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    // Suppress iCloud Keychain prompts for local DB credentials.
                                    .textContentType(.oneTimeCode)
                                    .focused($focusedField, equals: .password)
                                    .submitLabel(.done)
                                    .onSubmit { focusedField = nil }
                            } else {
                                SecureField("Password", text: $password)
                                    // Suppress iCloud Keychain prompts for local DB credentials.
                                    .textContentType(.oneTimeCode)
                                    .focused($focusedField, equals: .password)
                                    .submitLabel(.done)
                                    .onSubmit { focusedField = nil }
                            }
                        }

                        Button {
                            showPassword.toggle()
                        } label: {
                            Text(LocalizedStringKey(showPassword ? "Hide" : "Show"))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .id(Field.password)

                if let passwordError, attemptedConnect {
                    Text(passwordError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if host.lowercased().contains(".ts.net") {
                OnboardingInlineNotice(
                    text: "Looks like a Tailscale address. Make sure your phone is on the same tailnet.",
                    kind: .info
                )
            }

            if let error = connectionError {
                OnboardingInlineNotice(text: error, kind: .error, isVerbatim: true)
            }

            if connectionSuccess {
                OnboardingInlineNotice(text: "Connection successful.", kind: .success)
            }
        }
    }

    private var connectionBottomBar: some View {
        OnboardingBottomBar(
            primaryTitle: connectionSuccess ? "Connect" : "Test connection",
            primaryDisabled: !canConnect || isTestingConnection,
            isLoading: isTestingConnection,
            loadingTitle: "Testing connection"
        ) {
            attemptedConnect = true
            if connectionSuccess {
                successHapticTrigger += 1
                onSuccess()
            } else {
                testConnection()
            }
        }
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedDatabase: String { database.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedUsername: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hostError: String? {
        trimmedHost.isEmpty ? String(localized: "Host is required.", locale: AppLocalization.locale) : nil
    }

    private var portError: String? {
        guard let portInt = Int(port) else { return String(localized: "Port must be a number.", locale: AppLocalization.locale) }
        return (1...65535).contains(portInt) ? nil : String(localized: "Port must be between 1 and 65535.", locale: AppLocalization.locale)
    }

    private var databaseError: String? {
        trimmedDatabase.isEmpty ? String(localized: "Database is required.", locale: AppLocalization.locale) : nil
    }

    private var usernameError: String? {
        trimmedUsername.isEmpty ? String(localized: "Username is required.", locale: AppLocalization.locale) : nil
    }

    private var passwordError: String? {
        password.isEmpty ? String(localized: "Password is required.", locale: AppLocalization.locale) : nil
    }

    private var canConnect: Bool {
        hostError == nil &&
        portError == nil &&
        databaseError == nil &&
        usernameError == nil &&
        passwordError == nil
    }

    private func scrollToFocusedField(_ field: Field?) {
        guard let field, let scrollProxy else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeInOut(duration: 0.2)) {
                scrollProxy.scrollTo(field, anchor: .center)
            }
        }
    }

    private func testConnection() {
        isTestingConnection = true
        connectionError = nil
        connectionSuccess = false
        
        Task {
            defer {
                Task { @MainActor in
                    isTestingConnection = false
                }
            }
            #if DEBUG
            UserDefaults.standard.set(trimmedHost, forKey: "debugHost")
            UserDefaults.standard.set(port, forKey: "debugPort")
            UserDefaults.standard.set(trimmedDatabase, forKey: "debugDatabase")
            UserDefaults.standard.set(trimmedUsername, forKey: "debugUsername")
            #endif
            guard let portInt = Int(port), (1...65535).contains(portInt) else {
                await MainActor.run {
                    connectionError = String(localized: "Invalid Port", locale: AppLocalization.locale)
                }
                return
            }
            
            let config = TeslaMateDBClient.DBConfiguration(
                host: trimmedHost,
                port: portInt,
                user: trimmedUsername,
                password: password,
                databaseName: trimmedDatabase
            )
            
            let pool = TeslaMatePostgresPool(configuration: config)
            let client = TeslaMateDBClient(configuration: config, pool: pool)
            
            do {
                // Fetch cars to validate
                let cars = try await client.fetchCars()
                guard !cars.isEmpty else {
                    await MainActor.run {
                        connectionError = String(localized: "Connected, but no cars found.", locale: AppLocalization.locale)
                    }
                    return
                }
                
                // Initialize Environment
                await MainActor.run {
                    onDetectedCars(cars)
                    appEnvironment.initializeSyncManager(with: config)
                    appEnvironment.startConnectionWarmup()
                    logService.log("DB connection successful", level: .info)
                    connectionSuccess = true
                }
            } catch {
                await MainActor.run {
                    connectionError = error.localizedDescription
                }
                logService.log("DB connection failed: \(error)", level: .error)
            }
        }
    }

    private func resetConnectionState() {
        if connectionSuccess || connectionError != nil {
            connectionSuccess = false
            connectionError = nil
        }
    }
}

struct CarSelectionView: View {
    let progress: (current: Int, total: Int)?
    let cars: [Car]
    let onContinue: (Car) -> Void

    @State private var selectedCarId: Int

    init(
        progress: (current: Int, total: Int)?,
        cars: [Car],
        selectedCarId: Int?,
        onContinue: @escaping (Car) -> Void
    ) {
        self.progress = progress
        self.cars = cars
        self.onContinue = onContinue

        let initialId: Int = {
            if let selectedCarId, cars.contains(where: { $0.id == selectedCarId }) {
                return selectedCarId
            }
            return cars.first?.id ?? 0
        }()
        _selectedCarId = State(initialValue: initialId)
    }

    var body: some View {
        OnboardingContainer(
            title: "Choose Your Car",
            subtitle: "We found multiple cars in your TeslaMate database. Select one to sync.",
            progress: progress,
            background: .default
        ) {
            VStack(spacing: AppSpacing.sectionSpacing) {
                ForEach(cars) { car in
                    carOption(for: car)
                }

                OnboardingInlineNotice(
                    text: "Teslatlas currently syncs one car at a time.",
                    kind: .info
                )
            }
        } bottomBar: {
            OnboardingBottomBar(primaryTitle: "Continue", primaryDisabled: selectedCar == nil) {
                if let selectedCar {
                    onContinue(selectedCar)
                }
            }
        }
    }

    private var selectedCar: Car? {
        cars.first(where: { $0.id == selectedCarId })
    }

    private func carOption(for car: Car) -> some View {
        let isSelected = car.id == selectedCarId
        return Button {
            selectedCarId = car.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "car.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    Text(car.name)
                        .font(.headline)

                    Text(car.model)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let vinSuffix = vinSuffix(for: car) {
                        Text("VIN \(vinSuffix)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                    .stroke(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func vinSuffix(for car: Car) -> String? {
        guard let vin = car.vin?.trimmingCharacters(in: .whitespacesAndNewlines),
              !vin.isEmpty else { return nil }
        return String(vin.suffix(6))
    }
}

// MARK: - Vehicle Configuration View

@MainActor
@Observable
final class VehicleConfigurationViewModel {
    private(set) var detectedCar: Car?

    var selectedModel: String
    var selectedYear: Int
    var selectedOption: TeslaBatteryOption?
    var showEditSheet = false
    var showAllVariants = false

    private let teslaModels = ["Model S", "Model 3", "Model X", "Model Y", "Cybertruck"]
    private let storageKey = "vehicleConfiguration"

    init(detectedCar: Car?) {
        self.detectedCar = detectedCar
        self.selectedModel = "Model 3"
        self.selectedYear = Calendar.current.component(.year, from: Date())
        applyStoredOrDetected()
    }

    var subtitleText: String {
        String(localized: "We detected your vehicle. Confirm or edit.", locale: AppLocalization.locale)
    }

    var availableYears: [Int] {
        let currentYear = Calendar.current.component(.year, from: Date())
        return TeslaBatteryConfig.getAvailableYears(for: selectedModel).filter { $0 <= currentYear }
    }

    var availableOptions: [TeslaBatteryOption] {
        TeslaBatteryConfig.getOptions(for: selectedModel, year: selectedYear)
    }

    var commonOptions: [TeslaBatteryOption] {
        let grouped = Dictionary(grouping: availableOptions, by: { $0.trimGroup })
        var orderedGroups: [TeslaBatteryOption.TrimGroup] = [.longRange, .performance, .standard, .rwd, .other]
        if let detectedTrim = detectedTrimGroup() {
            orderedGroups.removeAll { $0 == detectedTrim }
            orderedGroups.insert(detectedTrim, at: 0)
        }

        var results: [TeslaBatteryOption] = []
        for group in orderedGroups {
            if let options = grouped[group] {
                results.append(contentsOf: options.prefix(2))
            }
            if results.count >= 4 { break }
        }
        if results.isEmpty {
            results = availableOptions
        }
        return Array(results.prefix(4))
    }

    var batterySummaryText: String {
        guard let option = selectedOption else { return String(localized: "Not set", locale: AppLocalization.locale) }
        let formatted = String(format: "%.0f", locale: AppLocalization.locale, option.usableCapacityKWh)
        return String(format: String(localized: "%@ • %@ kWh usable", locale: AppLocalization.locale), locale: AppLocalization.locale, option.trimDisplayName, formatted)
    }

    func updateSelectionForModelChange() {
        if !availableYears.contains(selectedYear) {
            selectedYear = availableYears.last ?? selectedYear
        }
        if !availableOptions.contains(where: { $0.id == selectedOption?.id }) {
            selectedOption = bestMatchingOption() ?? availableOptions.first
        }
    }

    func selectOption(_ option: TeslaBatteryOption) {
        selectedOption = option
    }

    func saveConfiguration() {
        guard let option = selectedOption else { return }
        let config = VehicleConfiguration(
            model: selectedModel,
            year: selectedYear,
            batterySize: option.usableCapacityKWh,
            customBatterySize: nil,
            selectedOptionId: option.id,
            vin: detectedCar?.vin,
            carId: detectedCar?.id
        )
        if let encoded = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
    }

    private func applyStoredOrDetected() {
        if let stored = loadStoredConfiguration(), stored.matches(car: detectedCar) {
            selectedModel = stored.model
            selectedYear = stored.year
            selectedOption = TeslaBatteryConfig.option(for: stored.selectedOptionId)
                ?? TeslaBatteryConfig.option(for: stored.model, year: stored.year, usableCapacity: stored.batterySize)
            if selectedOption == nil {
                selectedOption = bestMatchingOption() ?? availableOptions.first
            }
            return
        }

        if let detectedModel = detectModel() {
            selectedModel = detectedModel
        }

        if let detectedYear = detectYear() {
            selectedYear = detectedYear
        } else {
            selectedYear = availableYears.last ?? selectedYear
        }

        selectedOption = bestMatchingOption() ?? availableOptions.first
    }

    private func loadStoredConfiguration() -> VehicleConfiguration? {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return nil }
        return try? JSONDecoder().decode(VehicleConfiguration.self, from: data)
    }

    private func detectModel() -> String? {
        guard let car = detectedCar else { return nil }
        let text = "\(car.model) \(car.name)".lowercased()
        if text.contains("model 3") || text.contains("model3") || text.contains("m3") { return "Model 3" }
        if text.contains("model y") || text.contains("modely") || text.contains("my") { return "Model Y" }
        if text.contains("model s") || text.contains("models") { return "Model S" }
        if text.contains("model x") || text.contains("modelx") { return "Model X" }
        if text.contains("cybertruck") { return "Cybertruck" }
        return nil
    }

    private func detectYear() -> Int? {
        guard let vin = detectedCar?.vin, vin.count >= 10 else { return nil }
        let index = vin.index(vin.startIndex, offsetBy: 9)
        let code = vin[index].uppercased()
        let currentYear = Calendar.current.component(.year, from: Date())
        return VehicleConfigurationViewModel.vinYearMap[code].map { min($0, currentYear) }
    }

    private func detectedTrimGroup() -> TeslaBatteryOption.TrimGroup? {
        guard let car = detectedCar else { return nil }
        let text = "\(car.model) \(car.name)".lowercased()
        if text.contains("performance") || text.contains("perf") { return .performance }
        if text.contains("long range") || text.contains("lr") { return .longRange }
        if text.contains("standard") || text.contains("sr") { return .standard }
        if text.contains("rwd") { return .rwd }
        return nil
    }

    private func bestMatchingOption() -> TeslaBatteryOption? {
        guard !availableOptions.isEmpty else { return nil }
        let trimGroup = detectedTrimGroup()
        let scored = availableOptions.map { option -> (TeslaBatteryOption, Int) in
            var score = 0
            if let trimGroup, option.trimGroup == trimGroup { score += 3 }
            if let car = detectedCar {
                let text = "\(car.model) \(car.name)".lowercased()
                if text.contains(option.trim.lowercased()) { score += 2 }
            }
            return (option, score)
        }
        return scored.sorted { $0.1 > $1.1 }.first?.0
    }

    private static let vinYearMap: [String: Int] = [
        "A": 2010, "B": 2011, "C": 2012, "D": 2013, "E": 2014, "F": 2015,
        "G": 2016, "H": 2017, "J": 2018, "K": 2019, "L": 2020, "M": 2021,
        "N": 2022, "P": 2023, "R": 2024, "S": 2025, "T": 2026
    ]
}

struct VehicleConfigurationView: View {
    let progress: (current: Int, total: Int)?
    @State private var viewModel: VehicleConfigurationViewModel
    let onContinue: () -> Void

    init(progress: (current: Int, total: Int)?, detectedCar: Car?, onContinue: @escaping () -> Void) {
        self.progress = progress
        _viewModel = State(wrappedValue: VehicleConfigurationViewModel(detectedCar: detectedCar))
        self.onContinue = onContinue
    }

    var body: some View {
        OnboardingContainer(
            title: "Vehicle",
            subtitle: viewModel.subtitleText,
            progress: progress,
            background: .default
        ) {
            VStack(spacing: AppSpacing.sectionSpacing) {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent(String(localized: "Model", locale: AppLocalization.locale), value: viewModel.selectedModel)
                    LabeledContent(String(localized: "Year", locale: AppLocalization.locale), value: String(viewModel.selectedYear))
                    LabeledContent(String(localized: "Battery", locale: AppLocalization.locale), value: viewModel.batterySummaryText)
                }
                .padding(16)
                .glassCard()

                Button(String(localized: "Edit Details", locale: AppLocalization.locale)) {
                    viewModel.showEditSheet = true
                }
                .buttonStyle(.bordered)
            }
        } bottomBar: {
            OnboardingBottomBar(
                primaryTitle: "Continue",
                primaryDisabled: viewModel.selectedOption == nil
            ) {
                viewModel.saveConfiguration()
                onContinue()
            }
        }
        .sheet(isPresented: $viewModel.showEditSheet) {
            NavigationStack {
                Form {
                    Section("Vehicle") {
                        Picker("Model", selection: $viewModel.selectedModel) {
                            ForEach(["Model S", "Model 3", "Model X", "Model Y", "Cybertruck"], id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }
                        .onChange(of: viewModel.selectedModel) { _, _ in
                            viewModel.updateSelectionForModelChange()
                        }

                        Picker("Year", selection: $viewModel.selectedYear) {
                            ForEach(viewModel.availableYears, id: \.self) { year in
                                Text(String(year)).tag(year)
                            }
                        }
                        .onChange(of: viewModel.selectedYear) { _, _ in
                            viewModel.updateSelectionForModelChange()
                        }
                    }

                    Section("Battery") {
                        let options = viewModel.showAllVariants ? viewModel.availableOptions : viewModel.commonOptions
                        ForEach(options) { option in
                            Button {
                                viewModel.selectOption(option)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(option.trimDisplayName)
                                            .font(.body.weight(.semibold))
                                        let formatted = String(format: "%.0f", locale: AppLocalization.locale, option.usableCapacityKWh)
                                        Text(String(format: String(localized: "%@ kWh usable", locale: AppLocalization.locale), locale: AppLocalization.locale, formatted))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if viewModel.selectedOption?.id == option.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }

                        Toggle("Show all variants", isOn: $viewModel.showAllVariants)

                        if let selected = viewModel.selectedOption {
                            Text(String(format: String(localized: "More info: %@", locale: AppLocalization.locale), locale: AppLocalization.locale, selected.batteryTechnology))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle(LocalizedStringKey("Edit Details"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(String(localized: "Done", locale: AppLocalization.locale)) {
                            viewModel.showEditSheet = false
                        }
                    }
                }
            }
        }
        .onAppear {
            viewModel.updateSelectionForModelChange()
        }
    }
}

// MARK: - History Configuration View

struct HistoryConfigurationView: View {
    let progress: (current: Int, total: Int)?
    let onContinue: () -> Void
    @State private var selectedRange: HistoryRange

    init(progress: (current: Int, total: Int)?, onContinue: @escaping () -> Void) {
        self.progress = progress
        self.onContinue = onContinue

        let stored = UserDefaults.standard.string(forKey: "historyWindow") ?? "30d"
        let normalized = stored.lowercased()
        if normalized == "all" {
            UserDefaults.standard.set("1y", forKey: "historyWindow")
            _selectedRange = State(initialValue: .oneYear)
        } else {
            _selectedRange = State(initialValue: HistoryRange(rawValue: normalized) ?? .thirtyDays)
        }
    }
    
    var body: some View {
        OnboardingContainer(
            title: "History & Storage",
            subtitle: "Choose how much history to sync.",
            progress: progress,
            background: .default
        ) {
            VStack(spacing: AppSpacing.sectionSpacing) {
                TimeRangeSelector(
                    selection: $selectedRange,
                    ranges: HistoryRange.allCases,
                    label: { $0.displayName },
                    onSelect: { range in
                        selectRange(range)
                    },
                    fullWidth: true,
                    prefersSegmented: true
                )
            }
        } bottomBar: {
            OnboardingBottomBar(primaryTitle: "Continue", onPrimary: onContinue)
        }
    }

    private func selectRange(_ range: HistoryRange) {
        selectedRange = range
        UserDefaults.standard.set(range.rawValue, forKey: "historyWindow")
    }

    private enum HistoryRange: String, CaseIterable {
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
    }
}

// MARK: - Subscription Trial View

struct SubscriptionTrialView: View {
    @Environment(SubscriptionManager.self) var subscriptionManager
    @State private var showError = false
    @State private var errorMessage = ""
    
    let progress: (current: Int, total: Int)?
    let onComplete: () -> Void
    
    var body: some View {
        OnboardingContainer(
            title: "Free Trial",
            subtitle: "Unlock full analytics and maps.",
            progress: progress,
            background: .default
        ) {
            VStack(spacing: 16) {
                VStack(spacing: 8) {
                    Text("7‑day free trial")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text("£15/year after trial")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text("Cancel anytime in Settings")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .glassCard()

                if showError {
                    OnboardingInlineNotice(text: errorMessage, kind: .error, isVerbatim: true)
                }

                Button("Restore purchase") { restorePurchase() }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity)

                #if DEBUG
                Button("Skip (Debug)") { onComplete() }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity)
                #endif
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .center)
        } bottomBar: {
            OnboardingBottomBar(
                primaryTitle: "Start free trial",
                primaryDisabled: subscriptionManager.isLoading,
                onPrimary: startTrial
            )
        }
    }
    
    private func startTrial() {
        Task {
            do {
                try await subscriptionManager.purchase()
                onComplete()
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }
    
    private func restorePurchase() {
        Task {
            do {
                try await subscriptionManager.restore()
                if subscriptionManager.isSubscribed {
                    onComplete()
                } else {
                    errorMessage = String(localized: "No active subscription found", locale: AppLocalization.locale)
                    showError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }
}

// MARK: - Initial Sync View

struct InitialSyncView: View {
    @Environment(AppEnvironment.self) var appEnvironment
    @State private var syncProgress = 0.0
    @State private var syncStatus = String(localized: "Connecting", locale: AppLocalization.locale)
    @State private var isSyncing = true
    @State private var hasError = false
    @State private var errorMessage = ""
    
    let progress: (current: Int, total: Int)?
    let onComplete: () -> Void
    
    var body: some View {
        OnboardingContainer(
            title: "Syncing Data",
            subtitle: "Downloading your history.",
            progress: progress,
            background: .default
        ) {
            VStack(spacing: 24) {
                if isSyncing {
                    VStack(spacing: 12) {
                        FancyProgressBar(style: .determinate(syncProgress))
                            .frame(height: 10)
                        Text(syncStatus)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text("This may take a minute on first sync.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .glassCard()
                    .padding(.horizontal)
                } else if hasError {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(.red)
                        Text("Sync Failed")
                            .font(.title.bold())
                        Text(errorMessage)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("Retry", action: retrySync)
                            .buttonStyle(PrimaryButtonStyle())
                    }
                    .padding(.horizontal)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.green)
                    Text("Ready!")
                        .font(.title.bold())
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 12)
            .onAppear {
                if isSyncing { performInitialSync() }
            }
        } bottomBar: {
            EmptyView()
        }
    }
    
    private func retrySync() {
        hasError = false
        isSyncing = true
        syncProgress = 0.0
        syncStatus = String(localized: "Retrying", locale: AppLocalization.locale)
        performInitialSync()
    }
    
    private func performInitialSync() {
        Task {
            guard let syncManager = appEnvironment.syncManager else {
                errorMessage = String(localized: "Sync manager not initialized", locale: AppLocalization.locale)
                hasError = true
                isSyncing = false
                return
            }

            UserDefaults.standard.set("1y", forKey: "historyWindow")

            withAnimation { syncProgress = 0.1 }
            syncStatus = String(localized: "Analysing database", locale: AppLocalization.locale)
            
            do {
                // Simulate steps since sync is atomic
                try await Task.sleep(nanoseconds: 500_000_000)
                withAnimation { syncProgress = 0.3 }
                syncStatus = String(localized: "Fetching drives", locale: AppLocalization.locale)
                
                // Actual sync
                let historySetting = "1y"
                let historyStart = historyStartDate(for: historySetting)
                try await syncManager.initialSync(historyMonths: 12, startDate: historyStart)

                // OPTIMIZED: Comprehensive cache warmup (no timeout, full prefetch)
                let mapPrepStart = Date()
                let mapPrepStartProgress = 0.55
                let mapPrepEndProgress = 0.95
                withAnimation { syncProgress = mapPrepStartProgress }

                // Stage 1: Trace maps (progress 0.55 → 0.65)
                syncStatus = String(localized: "Optimizing 6m/1y maps", locale: AppLocalization.locale)
                await syncManager.prefetchTraceMapsLongRanges(yieldDelayNanoseconds: 50_000_000)
                withAnimation { syncProgress = 0.65 }

                // Stage 2-4: DISABLED - Skip all hotspot/location analysis during onboarding
                // Will run in background after onboarding completes
                syncStatus = String(localized: "Finalizing", locale: AppLocalization.locale)
                withAnimation { syncProgress = mapPrepEndProgress }

                let mapPrepDuration = Date().timeIntervalSince(mapPrepStart)
                await MainActor.run {
                    appEnvironment.logService.log(String(format: "Comprehensive cache warmup finished in %.2fs", mapPrepDuration))
                }

                withAnimation { syncProgress = 0.98 }
                syncStatus = String(localized: "Finalizing", locale: AppLocalization.locale)
                try await Task.sleep(nanoseconds: 300_000_000)

                withAnimation { syncProgress = 1.0 }
                syncStatus = String(localized: "Complete!", locale: AppLocalization.locale)
                try await Task.sleep(nanoseconds: 500_000_000)
                
                isSyncing = false
                try await Task.sleep(nanoseconds: 1_000_000_000)
                onComplete()
            } catch {
                errorMessage = error.localizedDescription
                hasError = true
                isSyncing = false
            }
        }
    }
    
    private func historyStartDate(for selection: String) -> Date? {
        let now = Date()
        switch selection.uppercased() {
        case "1D":
            return Calendar.current.date(byAdding: .day, value: -1, to: now)
        case "7D":
            return Calendar.current.date(byAdding: .day, value: -7, to: now)
        case "30D":
            return Calendar.current.date(byAdding: .day, value: -30, to: now)
        case "6M":
            return Calendar.current.date(byAdding: .month, value: -6, to: now)
        case "1Y":
            return Calendar.current.date(byAdding: .year, value: -1, to: now)
        case "ALL":
            return Calendar.current.date(byAdding: .year, value: -1, to: now)
        default:
            return Calendar.current.date(byAdding: .month, value: -6, to: now)
        }
    }
}

// MARK: - Onboarding UI Helpers

struct OnboardingBottomBar: View {
    let primaryTitle: String
    var primaryDisabled: Bool = false
    var hapticsEnabled: Bool = true
    var isLoading: Bool = false
    var loadingTitle: String? = nil
    let onPrimary: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lightHapticTrigger = 0

    init(
        primaryTitle: String,
        primaryDisabled: Bool = false,
        hapticsEnabled: Bool = true,
        isLoading: Bool = false,
        loadingTitle: String? = nil,
        onPrimary: @escaping () -> Void
    ) {
        self.primaryTitle = primaryTitle
        self.primaryDisabled = primaryDisabled
        self.hapticsEnabled = hapticsEnabled
        self.isLoading = isLoading
        self.loadingTitle = loadingTitle
        self.onPrimary = onPrimary
    }

    var body: some View {
        GeometryReader { proxy in
            let maxWidth = proxy.size.width > 0 ? proxy.size.width * 0.92 : 320
            HStack {
                Button(action: onPrimary) {
                    ZStack {
                        if isLoading {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .progressViewStyle(.circular)
                                    .tint(.white)
                                    .scaleEffect(0.9)
                                Text(LocalizedStringKey(loadingTitle ?? primaryTitle))
                            }
                            .transition(.opacity.combined(with: .scale))
                        } else {
                            Text(LocalizedStringKey(primaryTitle))
                                .transition(.opacity.combined(with: .scale))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(OnboardingPrimaryButtonStyle())
                .disabled(primaryDisabled)
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard hapticsEnabled, !primaryDisabled else { return }
                        lightHapticTrigger += 1
                    }
                )
                .frame(maxWidth: maxWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(height: AppLayout.buttonHeight)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isLoading)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: primaryTitle)
        .sensoryFeedback(.impact(weight: .light), trigger: lightHapticTrigger)
    }
}

struct OnboardingFieldGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey(title))
                .font(.headline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)

            VStack(spacing: 12) {
                content
            }
            .padding(14)
            .glassCard()
        }
    }
}

struct OnboardingLabeledField<Field: View>: View {
    let label: String
    let hint: String?
    let field: Field

    init(label: String, hint: String? = nil, @ViewBuilder field: () -> Field) {
        self.label = label
        self.hint = hint
        self.field = field()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(LocalizedStringKey(label))
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            if let hint {
                Text(LocalizedStringKey(hint))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            field
                .textFieldStyle(.plain)
                .padding(10)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
        }
    }
}

struct OnboardingInlineNotice: View {
    enum Kind { case error, success, info }
    let text: String
    let kind: Kind
    var isVerbatim: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
            Group {
                if isVerbatim {
                    Text(verbatim: text)
                } else {
                    Text(LocalizedStringKey(text))
                }
            }
            .font(.subheadline)
            Spacer()
        }
        .foregroundStyle(foregroundColor)
        .padding(12)
        .background(backgroundColor.opacity(0.1), in: RoundedRectangle(cornerRadius: AppCornerRadius.control))
    }

    private var iconName: String {
        switch kind {
        case .error: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var foregroundColor: Color {
        switch kind {
        case .error: return .red
        case .success: return .green
        case .info: return .blue
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .error: return .red
        case .success: return .green
        case .info: return .blue
        }
    }
}

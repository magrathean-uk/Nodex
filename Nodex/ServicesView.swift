//
//  ServicesView.swift
//  Nodex
//

import SwiftUI

struct ServicesView: View {
    @Environment(AppViewModel.self) private var viewModel
    var onScroll: (CGFloat) -> Void = { _ in }
    @State private var filter: Filter = .running
    @State private var searchText = ""
    @State private var isRefreshing = false

    enum Filter: String, CaseIterable, Identifiable {
        case all, running, failed
        var id: String { rawValue }
    }

    var filteredServices: [ServiceInfo] {
        let base: [ServiceInfo]
        switch filter {
        case .all:
            base = viewModel.services
        case .running:
            base = viewModel.services.filter { $0.state == .running }
        case .failed:
            base = viewModel.services.filter { $0.state == .failed }
        }
        guard !searchText.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.description.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        ScreenScaffold {
            mainScrollContent
        }
        .navigationTitle("Services")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if viewModel.services.isEmpty && !isRefreshing {
                await refresh()
            }
        }
        .coordinateSpace(name: "servicesScroll")
        .onScrollOffset(in: "servicesScroll", perform: onScroll)
        .onAppear { viewModel.startServicesPolling() }
        .onDisappear { viewModel.stopServicesPolling() }
        .hapticRefreshable { await refresh() }
    }

    private var mainScrollContent: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            connectionBanner
            SearchField(placeholder: "Search services", text: $searchText)
            filterPicker
            errorBanner
            serviceList
        }
        .animation(.default, value: filter)
        .animation(.default, value: searchText)
    }

    private var filterPicker: some View {
        DSSegmentedControl(selection: $filter, options: Filter.allCases) { option in
            option.rawValue.capitalized
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let error = viewModel.servicesError {
            VStack(spacing: 8) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Text("Retry")
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }

    private var serviceList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if filteredServices.isEmpty {
                emptyStateView
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(filteredServices) { service in
                            NavigationLink {
                                ServiceDetailView(service: service, logs: viewModel.logEvents.filter { $0.sourceService == service.name })
                            } label: {
                                ServiceRow(service: service)
                            }
                            .buttonStyle(.plain)
                            
                            if service.id != filteredServices.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }
    
    @ViewBuilder
    private var connectionBanner: some View {
        if case .error(let message) = viewModel.connectionState {
            Card {
                CardRow(
                    title: "Connection Error",
                    subtitle: message,
                    leadingIcon: "exclamationmark.triangle.fill",
                    accessory: {
                        if viewModel.isReconnecting {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Retry") {
                                Task { await viewModel.retryConnection() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                )
            }
        } else if viewModel.connectionState == .disconnected {
            Card {
                CardRow(
                    title: "Not connected",
                    leadingIcon: "wifi.slash",
                    accessory: {
                        Button("Connect") {
                            Task { await viewModel.connect() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                )
            }
        }
    }
    
    @ViewBuilder
    private var emptyStateView: some View {
        if viewModel.connectionState == .disconnected {
            EmptyStateCard(
                icon: "wifi.slash",
                title: "Not Connected",
                subtitle: "Connect to a server to view services"
            )
        } else if viewModel.connectionState == .connecting {
            EmptyStateCard(
                icon: "bolt.horizontal",
                title: "Connecting…",
                subtitle: "Hang tight while we connect"
            )
        } else {
            EmptyStateCard(
                icon: "tray",
                title: "No services",
                subtitle: "No services for this filter"
            )
        }
    }
    
    @MainActor
    private func refresh() async {
        isRefreshing = true
        await viewModel.refreshServices()
        isRefreshing = false
    }
}

private struct ServiceRow: View {
    let service: ServiceInfo

    var body: some View {
        CardRow(
            title: service.name,
            subtitle: service.description,
            accessory: {
                statusChip
                Image(systemName: "chevron.right")
                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                    .foregroundStyle(DS.textTertiary)
            }
        )
    }

    private var statusChip: some View {
        let (text, style) = statusStyle(service.state)
        return DSChip(text: text, style: style)
    }

    private func statusStyle(_ status: ServiceState) -> (String, DSChipStyle) {
        switch status {
        case .running: return ("Running", .statusSuccess)
        case .failed: return ("Failed", .statusDanger)
        case .stopped: return ("Stopped", .statusNeutral)
        case .other(let state):
            return (state, .statusNeutral)
        }
    }
}

private struct ServiceDetailView: View {
    @Environment(AppViewModel.self) private var viewModel
    let service: ServiceInfo
    let logs: [LogEvent]
    
    @State private var specificLogs: [LogEvent] = []
    @State private var isLoadingLogs = false
    @State private var showPasswordPrompt = false
    @State private var sudoPassword = ""
    @State private var selectedAction: ServiceAction?
    @State private var actionResult: String?
    @State private var isPerformingAction = false
    
    var body: some View {
        ScreenScaffold {
            statusSection
            quickActionsSection
            logsSection
        }
        .navigationTitle(service.name)
        .task {
            isLoadingLogs = true
            specificLogs = await viewModel.fetchServiceLogs(service: service.name)
            isLoadingLogs = false
        }
        .refreshable {
            isLoadingLogs = true
            specificLogs = await viewModel.fetchServiceLogs(service: service.name)
            isLoadingLogs = false
        }
        .sheet(isPresented: $showPasswordPrompt) {
            PasswordPromptSheet(
                title: "Enter Sudo Password",
                message: "Enter your sudo password to \(selectedAction?.rawValue ?? "perform this action") on \(service.name).",
                confirmTitle: "Execute",
                password: $sudoPassword,
                onConfirm: { password in
                    sudoPassword = password
                    if let action = selectedAction {
                        performAction(action)
                    }
                },
                onCancel: {
                    selectedAction = nil
                }
            )
            .presentationDetents([.height(280)])
        }
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Status")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "Name", value: service.name)
                    CardDivider()
                    CardRow(title: "Load", value: service.loadState)
                    CardDivider()
                    CardRow(title: "Active", value: service.activeState)
                    CardDivider()
                    CardRow(title: "Sub", value: service.subState)
                    CardDivider()
                    CardRow(
                        title: "Description",
                        subtitle: service.description.isEmpty ? "—" : service.description
                    )
                }
            }
        }
    }
    
    private var quickActionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Quick Actions")
            Card {
                VStack(spacing: 10) {
                    quickActionsGrid
                    if let result = actionResult {
                        Text(result)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(result.hasPrefix("✓") ? DS.success : DS.destructive)
                            .padding(.bottom, 4)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }
    
    private var logsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Recent Logs")
            if isLoadingLogs {
                Card {
                    HStack {
                        Spacer()
                        ProgressView("Fetching journalctl...")
                        Spacer()
                    }
                    .padding()
                }
            } else if specificLogs.isEmpty {
                EmptyStateCard(
                    icon: "text.alignleft",
                    title: "No recent logs",
                    subtitle: "No recent journal entries found."
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(specificLogs) { log in
                            serviceLogRow(log)
                            if log.id != specificLogs.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }
    
    private var quickActionsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            ForEach([ServiceAction.start, .stop, .restart], id: \.self) { action in
                actionButton(for: action)
            }
            ForEach([ServiceAction.enable, .disable, .status], id: \.self) { action in
                actionButton(for: action)
            }
        }
    }
    
    @ViewBuilder
    private func actionButton(for action: ServiceAction) -> some View {
        Button {
            viewModel.triggerHaptic(.selection)
            selectedAction = action
            showPasswordPrompt = true
        } label: {
            VStack(spacing: 6) {
                if isPerformingAction && selectedAction == action {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: action.icon)
                        .font(.system(size: 16, weight: .semibold))
                }
                Text(action.displayName)
                    .font(DS.rowSubtitleFont)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(action.isDestructive ? DS.destructive.opacity(0.18) : DS.cardFillElevated)
            .foregroundStyle(action.isDestructive ? DS.destructive : DS.textPrimary)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isPerformingAction || viewModel.connectionState != .connected)
    }
    
    private func serviceLogRow(_ log: LogEvent) -> some View {
        CardRow(
            title: log.message,
            subtitle: log.timestamp.formatted(date: .omitted, time: .standard),
            accessory: {
                if let source = log.sourceService, !source.isEmpty {
                    DSChip(text: source, style: .tagSecondary)
                }
            }
        )
    }
    
    private func performAction(_ action: ServiceAction) {
        isPerformingAction = true
        actionResult = nil
        
        Task {
            let result = await viewModel.manageService(service.name, action: action, sudoPassword: sudoPassword)
            
            await MainActor.run {
                switch result {
                case .success(let message):
                    actionResult = "✓ \(message)"
                case .failure(let error):
                    actionResult = "✗ \(error)"
                }
                isPerformingAction = false
                sudoPassword = ""
                selectedAction = nil
            }
        }
    }
}

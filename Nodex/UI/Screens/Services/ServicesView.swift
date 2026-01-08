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
                                ServiceDetailView(service: service)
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

private struct ServiceActionLogEntry: Identifiable {
    enum Status {
        case running
        case success
        case failure
    }

    let id: UUID
    let action: ServiceAction
    let command: String
    let startedAt: Date
    var status: Status
    var output: String?
    var finishedAt: Date?

    var outputText: String {
        if let output, !output.isEmpty {
            return output
        }
        switch status {
        case .running:
            return "Running..."
        case .success:
            return "Done"
        case .failure:
            return "Failed"
        }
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

    @State private var showPasswordPrompt = false
    @State private var sudoPassword = ""
    @State private var selectedAction: ServiceAction?
    @State private var isPerformingAction = false
    @State private var actionHistory: [ServiceActionLogEntry] = []
    private let maxActionHistory = 12
    
    var body: some View {
        ScreenScaffold {
            statusSection
            quickActionsSection
            commandOutputSection
        }
        .navigationTitle(service.name)
        .sheet(isPresented: $showPasswordPrompt) {
            PasswordPromptSheet(
                title: "Enter Sudo Password",
                message: "Enter your sudo password to \(selectedAction?.rawValue ?? "perform this action") on \(service.name).",
                confirmTitle: "Execute",
                password: $sudoPassword,
                onConfirm: { password in
                    sudoPassword = password
                    if let action = selectedAction {
                        performAction(action, sudoPassword: password)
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
                quickActionsGrid
                    .padding(DS.cardPadding)
            }
        }
    }
    
    private var commandOutputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Command Output")
            if actionHistory.isEmpty {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No commands yet",
                    subtitle: "Run a quick action to see the command output here."
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(actionHistory) { entry in
                            actionHistoryRow(entry)
                            if entry.id != actionHistory.last?.id {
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
            handleActionTap(action)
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
    
    private func actionHistoryRow(_ entry: ServiceActionLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(entry.action.displayName)
                    .font(DS.rowTitleFont.weight(.semibold))
                    .foregroundStyle(DS.textPrimary)
                Text(entry.startedAt.formatted(date: .omitted, time: .shortened))
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textTertiary)
                Spacer()
                actionStatusIndicator(entry.status)
            }
            Text(entry.command)
                .font(DS.codeEmphasisFont)
                .foregroundStyle(DS.textSecondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(entry.outputText)
                .font(DS.codeFont)
                .foregroundStyle(statusColor(entry.status))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }

    @ViewBuilder
    private func actionStatusIndicator(_ status: ServiceActionLogEntry.Status) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.small)
        case .success:
            DSChip(text: "Success", style: .statusSuccess)
        case .failure:
            DSChip(text: "Failed", style: .statusDanger)
        }
    }

    private func statusColor(_ status: ServiceActionLogEntry.Status) -> Color {
        switch status {
        case .running:
            return DS.textSecondary
        case .success:
            return DS.success
        case .failure:
            return DS.destructive
        }
    }
    
    private func handleActionTap(_ action: ServiceAction) {
        viewModel.triggerHaptic(.selection)
        selectedAction = action

        if action.requiresSudo {
            Task {
                if let saved = await viewModel.getSudoPassword(), !saved.isEmpty {
                    performAction(action, sudoPassword: saved, allowPromptOnFailure: true)
                } else {
                    await MainActor.run {
                        showPasswordPrompt = true
                    }
                }
            }
        } else {
            performAction(action, sudoPassword: nil)
        }
    }

    private func performAction(
        _ action: ServiceAction,
        sudoPassword: String?,
        allowPromptOnFailure: Bool = false
    ) {
        isPerformingAction = true
        let entryID = appendActionHistory(for: action, sudoPassword: sudoPassword)

        Task {
            let result = await viewModel.manageService(
                service.name,
                action: action,
                sudoPassword: sudoPassword
            )
            
            await MainActor.run {
                var shouldClearSelection = true
                finalizeActionHistory(entryID, result: result)
                switch result {
                case .success:
                    shouldClearSelection = true
                case .failure(let error):
                    let shouldPrompt = allowPromptOnFailure && shouldPromptForSudo(error)
                    if shouldPrompt {
                        self.sudoPassword = ""
                        showPasswordPrompt = true
                        selectedAction = action
                        shouldClearSelection = false
                    } else {
                        shouldClearSelection = true
                    }
                }
                isPerformingAction = false
                self.sudoPassword = ""
                if shouldClearSelection {
                    selectedAction = nil
                }
            }
        }
    }

    private func appendActionHistory(for action: ServiceAction, sudoPassword: String?) -> UUID {
        let command = action.command(for: service.name)
        let displayCommand =
            (action.requiresSudo && (sudoPassword?.isEmpty == false)) ? "sudo \(command)" : command
        let entry = ServiceActionLogEntry(
            id: UUID(),
            action: action,
            command: displayCommand,
            startedAt: Date(),
            status: .running,
            output: nil,
            finishedAt: nil
        )
        actionHistory.insert(entry, at: 0)
        if actionHistory.count > maxActionHistory {
            actionHistory.removeLast(actionHistory.count - maxActionHistory)
        }
        return entry.id
    }

    private func finalizeActionHistory(_ id: UUID, result: QuickActionResult) {
        guard let index = actionHistory.firstIndex(where: { $0.id == id }) else { return }
        let status: ServiceActionLogEntry.Status
        let message: String
        switch result {
        case .success(let output):
            status = .success
            message = output
        case .failure(let error):
            status = .failure
            message = error
        }
        actionHistory[index].status = status
        actionHistory[index].output = message.trimmingCharacters(in: .whitespacesAndNewlines)
        actionHistory[index].finishedAt = Date()
    }

    private func shouldPromptForSudo(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("sudo")
            || lower.contains("permission")
            || lower.contains("password")
            || lower.contains("authentication")
    }
}

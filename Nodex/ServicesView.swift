//
//  ServicesView.swift
//  Nodex
//

import SwiftUI

struct ServicesView: View {
    @EnvironmentObject private var viewModel: AppViewModel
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
        AppShell {
            mainScrollContent
        }
        .navigationTitle("Services")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search services")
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
        ScrollView {
            VStack(spacing: 0) {
                // Connection status banner
                connectionBanner
                
                filterPicker
                
                errorBanner
                
                serviceList
            }
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, Spacing.xxl, for: .scrollContent)
        .animation(.default, value: filter)
        .animation(.default, value: searchText)
    }

    private var filterPicker: some View {
        Picker("Filter", selection: $filter) {
            Text("All").tag(Filter.all)
            Text("Running").tag(Filter.running)
            Text("Failed").tag(Filter.failed)
        }
        .pickerStyle(.segmented)
        .padding([.horizontal, .top])
        .accessibilityIdentifier("ServicesFilter")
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
        LazyVStack(spacing: Spacing.s) {
            if filteredServices.isEmpty {
                emptyStateView
            } else {
                ForEach(filteredServices) { service in
                    NavigationLink {
                        ServiceDetailView(service: service, logs: viewModel.logEvents.filter { $0.sourceService == service.name })
                    } label: {
                        ServiceRow(service: service)
                            .glassCard(padding: Spacing.m)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, Spacing.screenPadding)
        .padding(.vertical, Spacing.s)
    }
    
    @ViewBuilder
    private var connectionBanner: some View {
        if case .error(let message) = viewModel.connectionState {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connection Error")
                        .font(.subheadline.bold())
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if viewModel.isReconnecting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Retry") {
                        Task { await viewModel.retryConnection() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(.red.opacity(0.1))
        } else if viewModel.connectionState == .disconnected {
            HStack(spacing: 10) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.secondary)
                Text("Not connected")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Connect") {
                    Task { await viewModel.connect() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(12)
            .background(.secondary.opacity(0.1))
        }
    }
    
    @ViewBuilder
    private var emptyStateView: some View {
        if viewModel.connectionState == .disconnected {
            VStack(spacing: 12) {
                Image(systemName: "wifi.slash")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("Not Connected")
                    .font(.headline)
                Text("Connect to a server to view services")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Connect") {
                    Task { await viewModel.connect() }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else if viewModel.connectionState == .connecting {
            VStack(spacing: 12) {
                ProgressView()
                Text("Connecting...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else {
            Text("No services for this filter")
                .foregroundStyle(.secondary)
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
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(service.name)
                    .font(.headline)
                Text(service.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            statusChip
        }
        // Padding removed to match GlassCard usage in other tabs
    }

    private var statusChip: some View {
        let (text, color) = statusStyle(service.state)
        return Text(text)
            .font(.caption)
            .bold()
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func statusStyle(_ status: ServiceState) -> (String, Color) {
        switch status {
        case .running: return ("Running", .semanticGreen)
        case .failed: return ("Failed", .semanticRed)
        case .stopped: return ("Stopped", .secondary)
        case .other(let state):
            return (state, .secondary)
        }
    }
}

private struct ServiceDetailView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let service: ServiceInfo
    let logs: [LogEvent]
    
    @State private var showPasswordPrompt = false
    @State private var sudoPassword = ""
    @State private var selectedAction: ServiceAction?
    @State private var actionResult: String?
    @State private var isPerformingAction = false
    
    var body: some View {
        List {
            Section("Status") {
                LabeledContent("Name", value: service.name)
                LabeledContent("Load", value: service.loadState)
                LabeledContent("Active", value: service.activeState)
                LabeledContent("Sub", value: service.subState)
                LabeledContent("Description", value: service.description.isEmpty ? "—" : service.description)
            }
            
            Section("Quick Actions") {
                quickActionsGrid
                
                if let result = actionResult {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(result.hasPrefix("✓") ? .green : .red)
                        .padding(.vertical, 4)
                }
            }
            
            Section("Recent Logs") {
                if logs.isEmpty {
                    Text("No recent logs for this service")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(logs) { log in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(log.message)
                                .font(.subheadline)
                            HStack {
                                Text(log.timestamp, style: .time)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(log.sourceService ?? "")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle(service.name)
        .alert("Enter Sudo Password", isPresented: $showPasswordPrompt) {
            SecureField("Password", text: $sudoPassword)
                .textContentType(.oneTimeCode)
            Button("Cancel", role: .cancel) {
                selectedAction = nil
                sudoPassword = ""
            }
            Button("Execute") {
                if let action = selectedAction {
                    performAction(action)
                }
            }
        } message: {
            Text("Enter your sudo password to \(selectedAction?.rawValue ?? "perform this action") on \(service.name)")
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
            HapticManager.selection()
            selectedAction = action
            showPasswordPrompt = true
        } label: {
            VStack(spacing: 6) {
                if isPerformingAction && selectedAction == action {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: action.icon)
                        .font(.title3)
                }
                Text(action.displayName)
                    .font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(action.isDestructive ? Color.red.opacity(0.1) : Color(.tertiarySystemBackground))
            .foregroundStyle(action.isDestructive ? .red : .primary)
            .cornerRadius(10)
        }
        .buttonStyle(.plain)
        .disabled(isPerformingAction || viewModel.connectionState != .connected)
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

//
//  ServicesView.swift
//  Nodex
//

import NodexCore
import SwiftUI

struct ServicesView: View {
    @Environment(AppViewModel.self) private var viewModel
    /// One per view: with two windows, closing one must not stop the poll of the other.
    @State private var pollOwner = UUID().uuidString
    @State private var filter: Filter = .running
    /// Set once the person picks a filter, or once failures have opened the failed filter, so polls never override it.
    @State private var filterIsSettled = false
    @State private var searchText = ""
    @State private var isRefreshing = false
    /// The detail a Shortcut opened.
    @State private var openedRoute: ServiceDetailRoute?
    @AppStorage(SudoSuggestionPolicy.declinedKey) private var sudoDeclined = ""
    @State private var derivationMemo = InputMemo<DerivationInput, ServiceListDerivation<ServiceInfo>>()

    enum Filter: String, CaseIterable, Identifiable {
        case all, running, failed
        var id: String { rawValue }
    }

    /// What the list derivation depends on. Equal input reuses the last rows and counts.
    private struct DerivationInput: Equatable {
        var services: [ServiceInfo]
        var filter: Filter
        var search: String
    }

    /// The search text without the space a keyboard suggestion leaves behind.
    private var search: String { searchText.trimmingCharacters(in: .whitespaces) }

    /// Filtered rows and counts, computed once per change of services, filter or search text rather than
    /// once per reader in every body pass (issue #63).
    private var derived: ServiceListDerivation<ServiceInfo> {
        derivationMemo.value(
            for: DerivationInput(services: viewModel.services, filter: filter, search: search)
        ) { input in
            ServiceListPolicy.derive(
                input.services,
                filter: {
                    switch input.filter {
                    case .all: .all
                    case .running: .running
                    case .failed: .failed
                    }
                }(),
                search: input.search,
                isRunning: { $0.state == .running },
                isFailed: { $0.state == .failed },
                matches: { $0.name.localizedStandardContains($1) || $0.description.localizedStandardContains($1) })
        }
    }

    var filteredServices: [ServiceInfo] { derived.rows }

    var body: some View {
        List {
            // A search covers every service, so the filter would only mislead beside its results.
            if search.isEmpty { filterControls }
            servicesHero
            sudoSuggestionBanner
            connectionBanner
            errorBanner
            serviceList
        }
        .screenList()
        .animation(DS.springSnappy, value: filter)
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .monitoringTitle("Services")
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search services")
        .task {
            if viewModel.services.isEmpty && !isRefreshing {
                await refresh()
            }
            openFailedFilterIfNeeded()
            consumePendingServiceRoute()
        }
        .onAppear { viewModel.requestServicesPolling(owner: pollOwner) }
        .onDisappear { viewModel.releaseServicesPolling(owner: pollOwner) }
        .onChange(of: viewModel.selectedServerID) { _, _ in
            startOverForNewServer()
        }
        .onChange(of: viewModel.services) { _, _ in
            consumePendingServiceRoute()
            openFailedFilterIfNeeded()
        }
        .onChange(of: viewModel.pendingServiceRoute) { _, _ in
            consumePendingServiceRoute()
        }
        .onChange(of: openedRoute) { closed, current in
            if current == nil { dropPendingRoute(ofClosed: closed) }
        }
        .navigationDestination(for: ServiceDetailRoute.self) { route in
            ServiceDetailView(service: route.service, serverID: route.serverID)
        }
        .navigationDestination(item: $openedRoute) { route in
            // A Shortcut can point an open detail at another unit, which must not inherit this one's reads.
            ServiceDetailView(service: route.service, serverID: route.serverID)
                .id(route)
        }
        .outcomeRefreshable { await refresh() }
    }

    // MARK: - Sudo Suggestion Banner

    @ViewBuilder
    private var sudoSuggestionBanner: some View {
        if SudoSuggestionPolicy.shouldShow(
            isConnected: viewModel.connectionState == .connected, hasSudoAccess: viewModel.hasSudoAccess,
            username: viewModel.hostConfig.username, serverID: viewModel.hostConfig.id, declined: sudoDeclined)
        {
            SudoSuggestionBanner(
                serverID: viewModel.hostConfig.id,
                limitedMeasurements: viewModel.capabilityGuidance.restrictedMeasurements,
                isPasswordMissing: viewModel.isSavedSudoPasswordMissing
            ) {
                viewModel.openSelectedServerSettings()
            }
        }
    }

    // MARK: - Title Row

    private var servicesHero: some View {
        Card {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 4) {
                    if let listed = viewModel.lastServicesListed {
                        serviceCounts
                        Text("Listed \(listed, style: .relative) ago")
                            .font(DS.captionWeakFont)
                            .foregroundStyle(DS.textTertiary)
                    } else {
                        // Nothing was counted yet, so zeros would read as a result.
                        Text("Not listed yet")
                            .foregroundStyle(DS.textSecondary)
                    }
                }
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: viewModel.services.count)
                .animation(DS.valueChange, value: runningCount)
                .animation(DS.valueChange, value: failedCount)
            } label: {
                // The clock ages the chip even when no new listing arrives to redraw it.
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    DSChip(
                        text: serviceStatusChipText(now: context.date),
                        style: serviceStatusChipStyle(now: context.date),
                        icon: serviceStatusChipIcon(now: context.date)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var serviceCounts: some View {
        Text("\(viewModel.services.count) total, \(runningCount) running")
            .monospacedDigit()
            .foregroundStyle(DS.textSecondary)
        if failedCount > 0 {
            // The failure count is the way to the failed units.
            Button("\(failedCount) failed") {
                searchText = ""
                filter = .failed
                filterIsSettled = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(DS.destructive)
        } else {
            Text("0 failed")
                .monospacedDigit()
                .foregroundStyle(DS.textSecondary)
        }
    }

    // MARK: - Filter

    private var filterControls: some View {
        AppSegmentedControl(selection: Binding(
            get: { filter },
            set: { filter = $0; filterIsSettled = true }
        ), options: Filter.allCases) { option in
            option.rawValue.capitalized
        }
        .plainListRow()
    }

    // MARK: - Error Banner

    @ViewBuilder
    private var errorBanner: some View {
        if let error = viewModel.servicesError {
            Card {
                LabeledContent {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Button("Retry") {
                            Task { await refresh() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(error)
                            if let listed = viewModel.lastServicesListed {
                                Text("Showing the listing from \(listed, style: .relative) ago.")
                                    .font(DS.captionWeakFont)
                                    .foregroundStyle(DS.textTertiary)
                            }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(DS.warning)
                    }
                }
            }
        }
    }

    // MARK: - Service List

    @ViewBuilder
    private var serviceList: some View {
        if filteredServices.isEmpty {
            emptyStateView
        } else {
            Card {
                ForEach(filteredServices) { service in
                    NavigationLink(value: ServiceDetailRoute(serverID: viewModel.hostConfig.id, service: service)) {
                        ServiceRow(service: service)
                    }
                    .accessibilityIdentifier("services.row")
                }
            }
        }
    }

    // MARK: - Connection Banner

    @ViewBuilder
    private var connectionBanner: some View {
        Group {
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
                                    Task { [serverID = viewModel.hostConfig.id] in await viewModel.retryConnection(serverID: serverID) }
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
                                Task { [serverID = viewModel.hostConfig.id] in await viewModel.connect(releasingHoldFor: serverID) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    )
                }
            }
        }
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyStateView: some View {
        if viewModel.connectionState == .disconnected {
            Card {
                servicesEmptyContent(
                    icon: "wifi.slash",
                    title: "Not Connected",
                    subtitle: "Connect to a server to view services"
                )
            }
        } else {
            let content = ServicesListingPolicy.content(
                isConnecting: viewModel.connectionState == .connecting || isRefreshing,
                hasListedSuccessfully: viewModel.lastServicesListed != nil,
                hasFailure: viewModel.servicesError != nil,
                totalCount: viewModel.services.count,
                filteredCount: filteredServices.count,
                searchIsActive: !search.isEmpty
            )
            Card {
                switch content {
                case .pendingFirstListing, .rows:
                    servicesEmptyContent(icon: "bolt.horizontal", title: "Loading services…", subtitle: "Waiting for the first listing")
                case .fetchFailed:
                    servicesEmptyContent(icon: "exclamationmark.triangle", title: "Could not list services", subtitle: "Use Retry above to try again")
                case .emptyServer:
                    servicesEmptyContent(icon: "gearshape.2", title: "No services", subtitle: "This server reported no systemd services")
                case .noSearchMatches:
                    servicesEmptyContent(icon: "magnifyingglass", title: "No matches", subtitle: "No services match \"\(search)\"")
                case .emptyFilter:
                    servicesEmptyContent(icon: "gearshape.2", title: "No services", subtitle: emptySubtitle)
                }
            }
        }
    }

    private var emptySubtitle: String {
        switch filter {
        case .running: return "No running services found"
        case .failed:  return "No failed services found"
        case .all:     return "No services available"
        }
    }

    /// The first listing that contains failures opens the failed filter, unless a filter was already chosen.
    private func openFailedFilterIfNeeded() {
        guard !filterIsSettled, viewModel.lastServicesListed != nil else { return }
        filterIsSettled = true
        if failedCount > 0 { filter = .failed }
    }

    /// The filter and the search were chosen for the previous server; the first listing of this one decides again.
    private func startOverForNewServer() {
        filter = .running
        filterIsSettled = false
        searchText = ""
        if openedRoute?.serverID != viewModel.hostConfig.id { openedRoute = nil }
        openFailedFilterIfNeeded()
    }

    private var runningCount: Int {
        derived.running
    }

    private var failedCount: Int {
        derived.failed
    }

    private func serviceStatusChipText(now: Date) -> String {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation(now: now)
            switch freshness.state {
            case .unavailable:
                return viewModel.servicesError == nil ? "Syncing" : "Unavailable"
            case .live:
                return failedCount > 0 ? "Needs attention" : freshness.title
            case .delayed, .stale:
                return freshness.title
            }
        case .connecting:
            return "Connecting"
        case .disconnected:
            return "Offline"
        case .error:
            return "Error"
        }
    }

    private func serviceStatusChipStyle(now: Date) -> DSChipStyle {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation(now: now)
            switch freshness.state {
            case .unavailable:
                return .statusWarning
            case .live:
                return failedCount > 0 ? .statusDanger : .statusSuccess
            case .delayed:
                return .statusWarning
            case .stale:
                return .statusDanger
            }
        case .connecting:
            return .statusWarning
        case .disconnected, .error:
            return .statusNeutral
        }
    }

    private func serviceStatusChipIcon(now: Date) -> String? {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation(now: now)
            switch freshness.state {
            case .unavailable:
                return "clock.badge.questionmark"
            case .live:
                return failedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
            case .delayed:
                return "clock.badge.exclamationmark"
            case .stale:
                return "exclamationmark.triangle.fill"
            }
        case .connecting:
            return "bolt.horizontal"
        case .disconnected:
            return "wifi.slash"
        case .error:
            return "xmark.circle.fill"
        }
    }

    private func servicesEmptyContent(icon: String, title: String, subtitle: String) -> some View {
        EmptyStateCard(icon: icon, title: title, subtitle: subtitle)
    }

    // MARK: - Helpers

    @MainActor
    @discardableResult
    private func refresh() async -> RefreshFeedback {
        isRefreshing = true
        defer { isRefreshing = false }
        return await viewModel.refreshServices().refreshFeedback
    }

    private func consumePendingServiceRoute() {
        guard let pending = viewModel.pendingServiceRoute else { return }
        guard IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: viewModel.selectedServerID) else {
            viewModel.pendingServiceRoute = nil
            return
        }
        guard let service = viewModel.services.first(where: {
            $0.id == pending.serviceID || $0.name == pending.serviceID
        }) else {
            // It was listed when the route was armed. Kept, the route would open by itself once it is listed again.
            viewModel.pendingServiceRoute = nil
            viewModel.explainUnopenedRoute(
                to: pending.serviceID, on: pending.serverID,
                target: viewModel.hasServiceListing ? .notListed : .unreadable)
            return
        }
        openedRoute = ServiceDetailRoute(serverID: pending.serverID, service: service)
        if pending.actionIdentifier == nil {
            viewModel.pendingServiceRoute = nil
        }
    }

    /// The detail asks for a Shortcut's action once it has loaded. Closed before that, it takes the question with it.
    private func dropPendingRoute(ofClosed closed: ServiceDetailRoute?) {
        guard let closed, let pending = viewModel.pendingServiceRoute, pending.serverID == closed.serverID,
            pending.serviceID == closed.service.id || pending.serviceID == closed.service.name
        else { return }
        viewModel.pendingServiceRoute = nil
    }
}

/// A pushed service detail: one unit on one server. It carries the row it was opened from, so the detail can still
/// show it after the unit has left the list.
private struct ServiceDetailRoute: Hashable {
    let serverID: UUID
    let service: ServiceInfo

    static func == (lhs: ServiceDetailRoute, rhs: ServiceDetailRoute) -> Bool {
        lhs.serverID == rhs.serverID && lhs.service.id == rhs.service.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(serverID)
        hasher.combine(service.id)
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
            }
        )
    }

    private var statusChip: some View {
        let (text, style) = statusStyle
        return DSChip(text: text, style: style)
    }

    private var statusStyle: (String, DSChipStyle) {
        // A unit that restarts after a failure is also "activating"; the failure is what matters.
        if service.state != .failed,
           let transition = SystemdServiceStatePolicy.transitionLabel(active: service.activeState) {
            return (transition, .statusWarning)
        }
        switch service.state {
        case .running:
            return ("Running", .tagAccent)
        case .failed:
            return ("Failed", .statusDanger)
        case .stopped:
            return ("Stopped", .statusNeutral)
        case .other(let state):
            return (state.capitalized, .statusNeutral)
        }
    }
}

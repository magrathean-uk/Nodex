//
//  OverviewHelpers.swift
//  Nodex

import NodexCore
import SwiftUI

// MARK: - Helpers

extension OverviewView {
    @MainActor
    func refreshOverviewIfNeeded() async {
        guard viewModel.connectionState == .connected,
              viewModel.overviewFreshnessState() != .live,
              !overviewRefreshInProgress
        else { return }

        overviewRefreshInProgress = true
        defer { overviewRefreshInProgress = false }
        await viewModel.refreshMetricsNow()
    }

    func tint(for percent: Double) -> Color {
        MetricSeverityPolicy.percent(percent).color
    }

    func refreshCapabilitiesIfNeeded() async {
        guard viewModel.connectionState == .connected,
              !viewModel.capabilitiesReady,
              viewModel.capabilityDetectionError == nil,
              !capabilitiesRefreshInProgress else { return }
        capabilitiesRefreshInProgress = true
        await viewModel.refreshCapabilities()
        capabilitiesRefreshInProgress = false
    }
}

extension MetricSeverity {
    /// Ordinary readings use the neutral accent; only a condition takes a warning colour.
    var color: Color {
        switch self {
        case .normal: return DS.success
        case .warning: return DS.warning
        case .critical: return DS.destructive
        }
    }
}

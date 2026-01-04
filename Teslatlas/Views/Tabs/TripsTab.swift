//
//  TripsTab.swift
//  Teslatlas
//
//  Trips tab support types

import SwiftUI
import SwiftData

enum TripsTimeRange: String, CaseIterable {
    case oneDay = "1d"
    case sevenDays = "7d"
    case thirtyDays = "30d"
    case sixMonths = "6m"
    case oneYear = "1y"

    private static let oneYearDays = 365

    var displayName: String {
        switch self {
        case .oneDay: return String(localized: "1 Day", locale: AppLocalization.locale)
        case .sevenDays: return String(localized: "7 Days", locale: AppLocalization.locale)
        case .thirtyDays: return String(localized: "30 Days", locale: AppLocalization.locale)
        case .sixMonths: return String(localized: "6 Months", locale: AppLocalization.locale)
        case .oneYear: return String(localized: "1 Year", locale: AppLocalization.locale)
        }
    }

    var days: Int? {
        switch self {
        case .oneDay: return 1
        case .sevenDays: return 7
        case .thirtyDays: return 30
        case .sixMonths: return 180
        case .oneYear: return Self.oneYearDays
        }
    }
}


// MARK: - Full Screen Trips Map

struct TripsFullScreenRoutesView: View {
    let title: String
    let drives: [DriveEntity]
    let from: Date
    let to: Date
    let useTraceMap: Bool
    let isOverlayDisabled: Bool
    let routesMaxPoints: Int

    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var prefetchTask: Task<Void, Never>?
    @State private var isPrefetching = false
    @State private var isTraceLoading = false

    private var driveIds: [Int] {
        drives.map(\.id)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                BackgroundGradient.driving
                Group {
                    if isOverlayDisabled {
                        TripsMapDisabledView()
                    } else if useTraceMap {
                        TripsRangeTraceMap(from: from, to: to, onLoadingChange: { _, isLoading in
                            isTraceLoading = isLoading
                        }, onSegmentsReady: nil)
                    } else {
                        TripsRawRoutesMap(drives: drives)
                    }
                }
                .ignoresSafeArea()
                if useTraceMap {
                    VStack {
                        Text(String(localized: "Zoom in for more accurate roads. Refining may take a moment.", locale: AppLocalization.locale))
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .shadow(radius: 8, y: 3)
                        Spacer()
                    }
                    .padding(.top, 8)
                    .padding(.horizontal)
                    .allowsHitTesting(false)
                }
                if isPrefetching || isTraceLoading {
                    LoadingDrawer(
                        title: isTraceLoading ? "Loading map" : "Caching routes",
                        subtitle: nil,
                        progress: nil
                    )
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .disabled(isPrefetching || isTraceLoading)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Close", locale: AppLocalization.locale)) { dismiss() }
                }
            }
            .task(id: driveIds.count) {
                guard !isOverlayDisabled, !useTraceMap else { return }
                prefetchTask?.cancel()
                let task = Task {
                    guard let syncManager = appEnvironment.syncManager else { return }
                    await MainActor.run { isPrefetching = true }
                    await syncManager.ensurePolylines(
                        forDriveIds: driveIds,
                        maxPoints: routesMaxPoints
                    )
                    await MainActor.run { isPrefetching = false }
                }
                prefetchTask = task
                await task.value
            }
        }
    }
}

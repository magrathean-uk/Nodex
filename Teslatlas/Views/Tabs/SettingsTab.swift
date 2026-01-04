//
//  SettingsTab.swift
//  Teslatlas
//
//  Settings tab with configuration options
//

import SwiftUI
import Foundation
import Darwin

struct SettingsTab: View {
    @State private var viewModel = SettingsViewModel()
    @Environment(\.openURL) private var openURL
    private let contactEmail = "contact+teslatlas@magrathean.uk"
    private let privacyURL = URL(string: "https://magrathean.uk/teslatlas/privacy/")!
    private let termsURL = URL(string: "https://magrathean.uk/teslatlas/terms/")!

    var body: some View {
        @Bindable var viewModel = viewModel
        let isBlocking = viewModel.isSyncing

        NavigationStack {
            Form {
                SettingsHeaderSection()
                ConnectionSettingsSection()
                VehicleSettingsSection()
                CarSelectionSection()
                SyncDiagnosticsSection()
                AppearanceSettingsSection()
                AnalyticsSettingsSection()
                PrivacyDiagnosticsSection()
                SubscriptionSettingsSection()
                DebugSettingsSection()

                Section("About") {
                    LabeledContent("Version", value: versionString)
                    Link("Privacy Policy", destination: privacyURL)
                    Link("Terms of Service", destination: termsURL)
                    Button(LocalizedStringKey("Contact Dev")) {
                        guard let contactURL else { return }
                        openURL(contactURL)
                    }
                }

                ResetSettingsSection()
            }
            .disabled(isBlocking)
        }
        .environment(viewModel)
        .task { await viewModel.onAppear() }
        .overlay(alignment: .bottom) {
            if viewModel.isSyncing {
                LoadingDrawer(
                    title: "Refreshing data",
                    subtitle: nil,
                    progress: viewModel.refreshProgress > 0 ? viewModel.refreshProgress : nil
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if isBlocking {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: viewModel.isSyncing)
        .alert("Connection", isPresented: $viewModel.showConnectionAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(verbatim: viewModel.connectionMessage ?? String(localized: "Unknown status", locale: AppLocalization.locale))
        }
        .alert("Reset App Prompt", isPresented: $viewModel.showingResetAppAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Reset", role: .destructive) {
                Task { await viewModel.resetApp() }
            }
        } message: {
            Text("This clears all local data, settings, and your database connection. You will be returned to onboarding.")
        }
        .sheet(isPresented: $viewModel.showingVehicleConfig) {
            NavigationStack {
                VehicleProfileWizard(progress: nil, detectedCar: nil) {
                    viewModel.showingVehicleConfig = false
                }
                .navigationTitle("Vehicle Profile")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .sheet(isPresented: $viewModel.showingExportSheet) {
            if let url = viewModel.exportItems.first as? URL {
                ShareLink(item: url) {
                    Label(url.lastPathComponent, systemImage: "square.and.arrow.up")
                }
                .padding()
            }
        }
    }

    private var versionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (version, build) {
        case let (v?, b?):
            return "\(v) (\(b))"
        case let (v?, nil):
            return v
        default:
            return "—"
        }
    }

    private var contactSubject: String {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Teslatlas"
        return "\(appName) \(versionString) on \(deviceModelIdentifier) (iOS \(systemVersionString))"
    }

    private var contactURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactEmail
        components.queryItems = [
            URLQueryItem(name: "subject", value: contactSubject)
        ]
        return components.url
    }

    private var systemVersionString: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private var deviceModelIdentifier: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
    }
}

#Preview {
    SettingsTab()
        .environment(AppEnvironment.shared)
        .environment(SubscriptionManager.shared)
        .environment(LogService.shared)
}

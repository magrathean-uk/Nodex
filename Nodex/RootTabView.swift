//
//  RootTabView.swift
//  Nodex
//

import SwiftUI

struct RootTabView: View {
    @StateObject private var viewModel = AppViewModel()
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 2 // Default to Dark
    @Environment(\.scenePhase) private var scenePhase
    
    var body: some View {
        Group {
            if viewModel.servers.isEmpty {
                OnboardingView(
                    draft: ServerDraft.prefilled(),
                    onComplete: handleOnboardingComplete
                )
                .environmentObject(viewModel)
            } else {
                TabView {
                    NavigationStack {
                        OverviewView()
                    }
                    .tabItem { Label("Overview", systemImage: "house.fill") }
                    
                    NavigationStack {
                        NetworkView()
                    }
                    .tabItem { Label("Network", systemImage: "wave.3.right") }
                    
                    NavigationStack {
                        ServicesView()
                    }
                    .tabItem { Label("Services", systemImage: "gearshape.2") }
                    
                    NavigationStack {
                        AlertsView()
                    }
                    .tabItem { Label("Alerts", systemImage: "bell.badge") }
                    
                    if FeatureFlags.dockerUIEnabled {
                        NavigationStack {
                            DockerView()
                        }
                        .tabItem { Label("Docker", systemImage: "shippingbox") }
                    }
                    
                    NavigationStack {
                        SettingsView()
                    }
                    .tabItem { Label("Settings", systemImage: "gearshape") }
                }
            }
        }
        .environmentObject(viewModel)
        .preferredColorScheme(colorSchemeOverride)
        .task {
            viewModel.loadData()
            if viewModel.autoConnect, !viewModel.servers.isEmpty {
                // Delay connection slightly to allow UI to render
                try? await Task.sleep(nanoseconds: 100_000_000)
                await viewModel.connect()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                guard viewModel.autoConnect, !viewModel.servers.isEmpty else { return }
                Task { await viewModel.connect() }
            case .background:
                viewModel.disconnect()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }
    
    private func handleOnboardingComplete(_ server: HostConfig, shouldConnect: Bool) {
        viewModel.addServer(server)
        if viewModel.autoConnect {
            Task { await viewModel.connect() }
        }
    }
    
    private var colorSchemeOverride: ColorScheme? {
        switch themeSelection {
        case 1:
            return .light
        case 2:
            return .dark
        default:
            return .dark // Default to dark for system or other
        }
    }
}

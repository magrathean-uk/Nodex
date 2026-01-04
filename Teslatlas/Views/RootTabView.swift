//
//  RootTabView.swift
//  Teslatlas
//
//  Root tab navigation

import SwiftUI

struct RootTabView: View {
    @Environment(AppEnvironment.self) var appEnvironment
    @Environment(SubscriptionManager.self) var subscriptionManager
    
    @State private var selectedTab = 0
    
    var body: some View {
        TabView(selection: $selectedTab) {
            OverviewTab()
                .toolbarBackground(.hidden, for: .tabBar)
                .tabItem {
                    Label(LocalizedStringKey("Overview"), systemImage: "gauge.with.dots.needle.67percent")
                }
                .tag(0)
            
            BatteryTab()
                .toolbarBackground(.hidden, for: .tabBar)
                .tabItem {
                    Label(LocalizedStringKey("Battery"), systemImage: "battery.100percent.bolt")
                }
                .tag(1)
            
            DrivesTab()
                .toolbarBackground(.hidden, for: .tabBar)
                .tabItem {
                    Label(LocalizedStringKey("Drives"), systemImage: "car.fill")
                }
                .tag(2)
            
            TripsTabOptimized()
                .toolbarBackground(.hidden, for: .tabBar)
                .tabItem {
                    Label(LocalizedStringKey("Trips"), systemImage: "map.fill")
                }
                .tag(3)
            
            SettingsTab()
                .toolbarBackground(.hidden, for: .tabBar)
                .tabItem {
                    Label(LocalizedStringKey("Settings"), systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .tabViewStyle(.sidebarAdaptable)
        .overlay {
            if shouldShowPaywall {
                PaywallView(onClose: { selectedTab = 4 })
            }
        }
        .onAppear {
            appEnvironment.setMapVisible(isMapTab(selectedTab))
        }
        .onChange(of: selectedTab) { _, newValue in
            appEnvironment.setMapVisible(isMapTab(newValue))
        }
        #if DEBUG
        #endif
    }

    private func isMapTab(_ tab: Int) -> Bool {
        tab == 2 || tab == 3
    }

    private var shouldShowPaywall: Bool {
        // TESTING: Paywall disabled
        return false
        // if subscriptionManager.isSubscribed { return false }
        // if selectedTab == 4 { return false }
        // return true
    }
}

#Preview {
    RootTabView()
        .environment(AppEnvironment.shared)
        .environment(SubscriptionManager.shared)
}

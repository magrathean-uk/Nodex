//
//  SudoSuggestionBanner.swift
//  Nodex

import SwiftUI

/// A compact inline suggestion shown when sudo access is not configured.
/// Uses the warning palette since unconfigured sudo measurably degrades
/// what the app can read (services, journal, full process stats).
struct SudoSuggestionBanner: View {
    let onGoToSettings: () -> Void

    var body: some View {
        Section {
            LabeledContent {
                Button("Settings", action: onGoToSettings)
                    .buttonStyle(.borderless)
            } label: {
                Label {
                    Text("Enable sudo for full stats")
                } icon: {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(DS.warning)
                }
            }
        }
    }
}

//
//  SudoSuggestionBanner.swift
//  Nodex

import NodexCore
import SwiftUI

/// A compact inline suggestion shown when sudo access is not configured.
/// Uses the warning palette since unconfigured sudo measurably degrades
/// what the app can read (services, journal, full process stats).
struct SudoSuggestionBanner: View {
    /// The measurements limited without sudo, when the capability check has confirmed them.
    var limitedMeasurements: [String] = []
    /// A password was saved, but it is not on this device, as after a restore to a new one.
    var isPasswordMissing = false
    let onGoToSettings: () -> Void

    var body: some View {
        Section {
            LabeledContent {
                Button("Server settings", action: onGoToSettings)
                    .buttonStyle(.borderless)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text(isPasswordMissing ? SudoPasswordPolicy.missingPasswordNotice : "Enable sudo for full stats")
                        if !limitedMeasurements.isEmpty {
                            Text("Limited: " + limitedMeasurements.joined(separator: ", "))
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                    }
                } icon: {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(DS.warning)
                }
            }
        }
    }
}

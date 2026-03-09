//
//  SudoSuggestionBanner.swift
//  Nodex

import SwiftUI

/// Shown at the top of metric tabs when sudo is not configured.
/// Informs the user that enabling sudo unlocks full stats.
struct SudoSuggestionBanner: View {
    let onGoToSettings: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DS.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("Enable sudo for full stats")
                    .font(DS.sectionFont)
                    .foregroundStyle(DS.textPrimary)
                Text("Journal logs, service control, and power actions require elevated access.")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
            Spacer()
            Button(action: onGoToSettings) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DS.textTertiary)
            }
        }
        .padding(DS.cardPadding)
        .background(DS.cardFill, in: RoundedRectangle(cornerRadius: DS.cardRadius))
    }
}

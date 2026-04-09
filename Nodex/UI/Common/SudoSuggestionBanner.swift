//
//  SudoSuggestionBanner.swift
//  Nodex

import SwiftUI

/// A compact inline suggestion shown when sudo access is not configured.
/// Deliberately low-visual-weight — it's a hint, not a warning.
struct SudoSuggestionBanner: View {
    let onGoToSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DS.textSecondary)

            Text("Enable sudo for full stats")
                .font(.subheadline)
                .foregroundStyle(DS.textSecondary)

            Spacer()

            Button("Settings", action: onGoToSettings)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DS.textSecondary)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, 10)
        .background(DS.cardFill, in: RoundedRectangle(cornerRadius: DS.cardRadius))
        .overlay(
            RoundedRectangle(cornerRadius: DS.cardRadius)
                .strokeBorder(DS.glassStroke, lineWidth: 0.5)
        )
    }
}

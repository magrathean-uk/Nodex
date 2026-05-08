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
        HStack(spacing: AppSpacing.s) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DS.warning)

            Text("Enable sudo for full stats")
                .font(DS.rowTitleFont)
                .foregroundStyle(DS.textPrimary)

            Spacer(minLength: AppSpacing.s)

            Button("Settings", action: onGoToSettings)
                .font(DS.rowSubtitleFont.weight(.semibold))
                .foregroundStyle(DS.accentPrimary)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, AppSpacing.l)
        .padding(.vertical, AppSpacing.m)
        .background(
            DS.warning.opacity(0.10),
            in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                .strokeBorder(DS.warning.opacity(0.35), lineWidth: 1)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

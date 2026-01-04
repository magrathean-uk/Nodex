//
//  GlassCard.swift
//  Teslatlas
//
//  Reusable glass card component (Nodex-style)

import SwiftUI
import Foundation

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: Content
    var padding: CGFloat = AppSpacing.cardPadding
    
    init(padding: CGFloat = AppSpacing.cardPadding, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                    .fill(cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 10, x: 0, y: 6)
    }
    
    private var cardBackground: Color {
        if colorScheme == .dark {
            return Color.white.opacity(0.05)
        }
        return Color(.secondarySystemBackground)
    }
}

struct MetricTile: View {
    let title: LocalizedStringKey
    let value: String
    let subtitle: String?
    let icon: String?
    var subtitleIsVerbatim: Bool = false

#if DEBUG
    @Environment(\.tileDebugGridWidth) private var debugGridWidth
    private var showDebugOverlay: Bool { UserDefaults.standard.bool(forKey: "tileDebugOverlay") }
#endif
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    
    init(title: LocalizedStringKey, value: String, subtitle: String? = nil, icon: String? = nil, subtitleIsVerbatim: Bool = false) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.icon = icon
        self.subtitleIsVerbatim = subtitleIsVerbatim
    }

    private func subtitleText(_ subtitle: String) -> Text {
        subtitleIsVerbatim ? Text(verbatim: subtitle) : Text(LocalizedStringKey(subtitle))
    }
    
    var body: some View {
        VStack(alignment: .center, spacing: 8) { // Changed to .center
            if let icon = icon {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .symbolEffect(.bounce, value: value)
            }

            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(value)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center) // Added
                .contentTransition(.numericText(value: Double(value.filter("0123456789.".contains)) ?? 0))
                .animation(.snappy, value: value)

            if let subtitle = subtitle {
                subtitleText(subtitle)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.9)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center) // Changed to .center
        .glassCard(padding: AppSpacing.cardPadding)
        .frame(maxWidth: .infinity)
        .aspectRatio(TileGridLayout.tileAspectRatio(for: horizontalSizeClass), contentMode: .fit)
#if DEBUG
        .overlay(alignment: .bottomTrailing) {
            if showDebugOverlay {
                GeometryReader { proxy in
                    VStack(alignment: .trailing, spacing: 2) {
                        if let debugGridWidth {
                            Text(
                                String(
                                    format: String(localized: "grid %ld", locale: AppLocalization.locale),
                                    locale: AppLocalization.locale,
                                    Int(debugGridWidth)
                                )
                            )
                        }
                        Text(
                            String(
                                    format: String(localized: "Size Dimensions", locale: AppLocalization.locale),
                                    locale: AppLocalization.locale,
                                    Int(proxy.size.width),
                                    Int(proxy.size.height)
                                )
                            )
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(6)
                }
            }
        }
#endif
    }
}

struct SquareMetricTile: View {
    let title: LocalizedStringKey
    let value: String
    let subtitle: String?
    var subtitleIsVerbatim: Bool = false

#if DEBUG
    @Environment(\.tileDebugGridWidth) private var debugGridWidth
    private var showDebugOverlay: Bool { UserDefaults.standard.bool(forKey: "tileDebugOverlay") }
#endif
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    
    init(title: LocalizedStringKey, value: String, subtitle: String? = nil, subtitleIsVerbatim: Bool = false) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.subtitleIsVerbatim = subtitleIsVerbatim
    }

    private func subtitleText(_ subtitle: String) -> Text {
        subtitleIsVerbatim ? Text(verbatim: subtitle) : Text(LocalizedStringKey(subtitle))
    }
    
    var body: some View {
        VStack(alignment: .center, spacing: 4) {
            Spacer()

            Text(value)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .contentTransition(.numericText(value: Double(value.filter("0123456789.".contains)) ?? 0))
                .animation(.snappy, value: value)

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle = subtitle {
                subtitleText(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassCard(padding: AppSpacing.xs)
        .frame(maxWidth: .infinity)
        .aspectRatio(TileGridLayout.tileAspectRatio(for: horizontalSizeClass), contentMode: .fit)
#if DEBUG
        .overlay(alignment: .bottomTrailing) {
            if showDebugOverlay {
                GeometryReader { proxy in
                    VStack(alignment: .trailing, spacing: 2) {
                        if let debugGridWidth {
                            Text(
                                String(
                                    format: String(localized: "grid %ld", locale: AppLocalization.locale),
                                    locale: AppLocalization.locale,
                                    Int(debugGridWidth)
                                )
                            )
                        }
                        Text(
                            String(
                                    format: String(localized: "Size Dimensions", locale: AppLocalization.locale),
                                    locale: AppLocalization.locale,
                                    Int(proxy.size.width),
                                    Int(proxy.size.height)
                                )
                            )
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(6)
                }
            }
        }
#endif
    }
}

struct GlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = AppSpacing.cardPadding
    
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                    .fill(cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 10, x: 0, y: 6)
    }
    
    private var cardBackground: Color {
        if colorScheme == .dark {
            return Color.white.opacity(0.05)
        }
        return Color(.secondarySystemBackground)
    }
}

struct GlassPillModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = AppSpacing.s

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.06), radius: 8, x: 0, y: 4)
    }
}

extension View {
    func glassCard(padding: CGFloat = 16) -> some View {
        modifier(GlassCardModifier(padding: padding))
    }

    func glassPill(padding: CGFloat = AppSpacing.s) -> some View {
        modifier(GlassPillModifier(padding: padding))
    }
}

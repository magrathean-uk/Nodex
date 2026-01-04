//
//  AppDesignSystem.swift
//  Teslatlas
//
//  Shared spacing, corner radius, and typography rules.

import SwiftUI

enum AppSpacing {
    static let xs: CGFloat = 6
    static let s: CGFloat = 10
    static let m: CGFloat = 14
    static let l: CGFloat = 18
    static let xl: CGFloat = 24

    static let screenPadding: CGFloat = l
    static let sectionSpacing: CGFloat = l
    static let contentSpacing: CGFloat = m
    static let compactSpacing: CGFloat = s
    static let cardPadding: CGFloat = l
    static let interCardSpacing: CGFloat = m
}

enum AppCornerRadius {
    static let card: CGFloat = 16
    static let control: CGFloat = 12
    static let button: CGFloat = 14
    static let pill: CGFloat = 999
}

enum AppLayout {
    static let pagePadding: CGFloat = 16
    static let buttonHeight: CGFloat = 48
    static let tabBarMinHeight: CGFloat = 64
    static let ctaHorizontalPadding: CGFloat = 16
    static let ctaVerticalPadding: CGFloat = 6
}

enum AppTypography {
    static let title: Font = .title2.weight(.bold)
    static let subtitle: Font = .subheadline
    static let body: Font = .body
    static let secondary: Font = .footnote
    static let onboardingTitle: Font = .largeTitle.weight(.bold)
    static let onboardingSubtitle: Font = .subheadline
    static let sectionTitle: Font = .headline
    static let footnote: Font = .footnote
}

struct StaggeredRevealModifier<Trigger: Hashable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false

    let index: Int
    let trigger: Trigger
    let baseDelay: Double
    let offsetY: CGFloat
    let blurRadius: CGFloat
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible ? 0 : offsetY)
            .blur(radius: isVisible ? 0 : blurRadius)
            .onAppear { animateIn(reset: true) }
            .onChange(of: trigger) { _, _ in animateIn(reset: true) }
    }

    private func animateIn(reset: Bool) {
        guard !reduceMotion else {
            isVisible = true
            return
        }
        if reset {
            isVisible = false
        }
        let delay = baseDelay * Double(index)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            withAnimation(animation) {
                isVisible = true
            }
        }
    }
}

extension View {
    func staggeredReveal<Trigger: Hashable>(
        index: Int,
        trigger: Trigger,
        baseDelay: Double = 0.04,
        offsetY: CGFloat = 10,
        blurRadius: CGFloat = 6,
        animation: Animation = .snappy(duration: 0.35)
    ) -> some View {
        modifier(
            StaggeredRevealModifier(
                index: index,
                trigger: trigger,
                baseDelay: baseDelay,
                offsetY: offsetY,
                blurRadius: blurRadius,
                animation: animation
            )
        )
    }
}

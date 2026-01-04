import SwiftUI

struct LoadingDrawer: View {
    let title: String
    let subtitle: String?
    let progress: Double?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.to.line.compact")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Text(LocalizedStringKey(title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer()

                if let progress {
                    let percentValue = Int(progress * 100)
                    Text(String(format: String(localized: "Percent Value", locale: AppLocalization.locale), locale: AppLocalization.locale, Int(progress * 100)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(value: Double(percentValue)))
                        .animation(.snappy, value: percentValue)
                } else {
                    ProgressView()
                        .scaleEffect(0.85)
                }
            }

            if let subtitle {
                Text(LocalizedStringKey(subtitle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            FancyProgressBar(style: progress.map { .determinate($0) } ?? .pingPong, height: 8)
        }
        .padding(AppSpacing.cardPadding)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 6)
        .padding(.horizontal)
        .padding(.bottom, 12)
    }
}

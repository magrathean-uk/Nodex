import SwiftUI

struct TimeRangePillPicker<Range: Hashable>: View {
    @Binding var selection: Range
    let ranges: [Range]
    let label: (Range) -> String
    var onSelect: ((Range) -> Void)?
    var horizontalPadding: CGFloat = AppSpacing.screenPadding
    var verticalPadding: CGFloat = AppSpacing.xs
    var fillWidth: Bool = true

    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(ranges, id: \.self) { range in
                    let isSelected = selection == range
                    Button {
                        if let onSelect {
                            onSelect(range)
                        } else {
                            selection = range
                        }
                    } label: {
                        ZStack {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(Color.accentColor)
                                    .matchedGeometryEffect(id: "time-range-pill", in: selectionNamespace)
                            }

                            Text(LocalizedStringKey(label(range)))
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .opacity(isSelected ? 1 : 0.75)
                                .scaleEffect(isSelected ? 1.02 : 0.98)
                                .blur(radius: isSelected ? 0 : 0.5)
                                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSelected)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .minimumScaleFactor(0.9)
                        }
                        .frame(height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(LocalizedStringKey(label(range))))
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: selection)
        .frame(maxWidth: fillWidth ? .infinity : nil, alignment: .leading)
    }
}

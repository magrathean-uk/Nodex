import SwiftUI

struct TimeRangeSelector<Range: Hashable>: View {
    @Binding var selection: Range
    let ranges: [Range]
    let label: (Range) -> String
    var onSelect: ((Range) -> Void)?
    var fullWidth: Bool = true
    var pillHorizontalPadding: CGFloat = AppSpacing.screenPadding
    var pillVerticalPadding: CGFloat = AppSpacing.xs
    var prefersSegmented: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let binding = Binding<Range>(
            get: { selection },
            set: { newValue in
                if let onSelect {
                    onSelect(newValue)
                } else {
                    if reduceMotion {
                        selection = newValue
                    } else {
                        withAnimation(.snappy(duration: 0.3)) {
                            selection = newValue
                        }
                    }
                }
            }
        )

        Group {
            if prefersSegmented {
                Picker("", selection: binding) {
                    ForEach(ranges, id: \.self) { range in
                        Text(LocalizedStringKey(label(range)))
                            .font(.caption)
                            .tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                TimeRangePillPicker(
                    selection: binding,
                    ranges: ranges,
                    label: label,
                    onSelect: onSelect,
                    horizontalPadding: pillHorizontalPadding,
                    verticalPadding: pillVerticalPadding,
                    fillWidth: fullWidth
                )
            }
        }
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: selection)
    }
}

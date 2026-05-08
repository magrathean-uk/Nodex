//
//  ChartsView.swift
//  Nodex
//

import SwiftUI

struct TrafficChart: View {
    let data: [Double]
    let title: String
    let color: Color
    
    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            Text(title)
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)

            Canvas { context, size in
                let width = size.width.isFinite ? max(0, size.width) : 0
                let height = size.height.isFinite ? max(0, size.height) : 0
                let finiteData = data.filter(\.isFinite)
                let maxValue = max(finiteData.max() ?? 1, 1)
                guard width > 0, height > 0 else { return }

                // Draw background
                let bgRect = CGRect(x: 0, y: 0, width: width, height: height)
                context.fill(
                    Path(roundedRect: bgRect, cornerRadius: AppCornerRadius.small),
                    with: .color(color.opacity(0.05))
                )

                // Draw grid lines
                for i in 0..<5 {
                    let y = height / 4 * CGFloat(i)
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: width, y: y))
                    context.stroke(path, with: .color(.gray.opacity(0.1)), lineWidth: 0.5)
                }

                // Draw data line
                if finiteData.count > 1 {
                    var linePath = Path()
                    for (index, value) in finiteData.enumerated() {
                        let x = (width / CGFloat(max(finiteData.count - 1, 1))) * CGFloat(index)
                        let y = height - (value / maxValue) * height
                        if index == 0 {
                            linePath.move(to: CGPoint(x: x, y: y))
                        } else {
                            linePath.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                    context.stroke(linePath, with: .color(color), lineWidth: 2)

                    // Draw area under curve
                    var areaPath = linePath
                    areaPath.addLine(to: CGPoint(x: width, y: height))
                    areaPath.addLine(to: CGPoint(x: 0, y: height))
                    areaPath.closeSubpath()
                    context.fill(areaPath, with: .color(color.opacity(0.1)))
                }
            }
            .frame(height: 120)
            .background(
                DS.cardFill,
                in: RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
            )
            .animation(DS.valueChange, value: data)

            if let latest = data.last(where: \.isFinite) {
                Text("Current: \(formatRate(latest))")
                    .font(DS.captionWeakFont)
                    .foregroundStyle(DS.textTertiary)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: latest)
            }
        }
    }
    
    private func formatRate(_ bytes: Double) -> String {
        let mb = bytes / 1_048_576
        if mb >= 1 {
            return String(format: "%.1f MB/s", mb)
        }
        let kb = bytes / 1024
        return String(format: "%.0f KB/s", max(kb, 0))
    }
}

struct StorageBarChart: View {
    let used: Int64
    let total: Int64
    let title: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.m) {
            Text(title)
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)

            let rawPercent = total > 0 ? Double(used) / Double(total) : 0
            let percent = rawPercent.isFinite ? min(max(rawPercent, 0), 1) : 0
            let color: Color = percent > 0.85 ? DS.destructive : (percent > 0.7 ? DS.warning : DS.success)

            GeometryReader { proxy in
                let width = proxy.size.width.isFinite ? max(0, proxy.size.width) : 0
                let barWidth = width * percent
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                        .fill(DS.cardFillElevated)

                    RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                        .fill(color.opacity(0.3))
                        .frame(width: barWidth)
                        .animation(DS.springResponsive, value: barWidth)
                }
            }
            .frame(height: 24)

            HStack {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Used")
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textTertiary)
                    Text(formatBytes(used))
                        .font(DS.metricCompactFont)
                        .foregroundStyle(DS.textPrimary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: AppSpacing.xs) {
                    Text(String(format: "%.1f%%", percent * 100))
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textTertiary)
                    Text(formatBytes(total))
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
            }
        }
        .padding(AppSpacing.l)
        .background(
            DS.cardFill,
            in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
        )
    }
    
    private func formatBytes(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 1 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576
        return String(format: "%.0f MB", mb)
    }
}

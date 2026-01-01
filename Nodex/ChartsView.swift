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
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .bold()
            
            Canvas { context, size in
                let width = size.width
                let height = size.height
                let maxValue = data.max() ?? 1
                
                // Draw background
                let bgRect = CGRect(x: 0, y: 0, width: width, height: height)
                context.fill(
                    Path(roundedRect: bgRect, cornerRadius: 8),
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
                if data.count > 1 {
                    var linePath = Path()
                    for (index, value) in data.enumerated() {
                        let x = (width / CGFloat(max(data.count - 1, 1))) * CGFloat(index)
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
            .background(Color(UIColor.systemGray6), in: RoundedRectangle(cornerRadius: 8))
            
            if let latest = data.last {
                Text("Current: \(formatRate(latest))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .bold()
            
            let percent = total > 0 ? Double(used) / Double(total) : 0
            let color: Color = percent > 0.85 ? .red : (percent > 0.7 ? .orange : .green)
            
            GeometryReader { proxy in
                let width = proxy.size.width
                let barWidth = width * percent
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(.systemGray5))
                    
                    RoundedRectangle(cornerRadius: 8)
                        .fill(color.opacity(0.3))
                        .frame(width: barWidth)
                }
            }
            .frame(height: 24)
            
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Used")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(formatBytes(used))
                        .font(.subheadline)
                        .bold()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(String(format: "%.1f%%", percent * 100))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(formatBytes(total))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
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

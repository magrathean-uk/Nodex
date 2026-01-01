//
//  OverviewDetails.swift
//  Nodex
//

import SwiftUI

struct CpuDetailView: View {
    let snapshot: OverviewMetrics
    var history: [Double] = []
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        ZStack {
            AppBackground()
            
            ScrollView {
                VStack(spacing: 16) {
                    // Summary Card
                    GlassCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Summary")
                                .font(AppTypography.headline)
                            
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("Total Usage")
                                        .font(AppTypography.caption)
                                        .foregroundStyle(.secondary)
                                    Text(String(format: "%.1f%%", snapshot.cpuUsagePercent))
                                        .font(AppTypography.largeTitle.monospacedDigit())
                                        .foregroundStyle(tint(for: snapshot.cpuUsagePercent))
                                }
                                Spacer()
                                if !history.isEmpty {
                                    Sparkline(data: history, color: tint(for: snapshot.cpuUsagePercent))
                                        .frame(width: 120, height: 40)
                                }
                            }
                            
                            Divider().background(Color.white.opacity(0.1))
                            
                            HStack(spacing: 24) {
                                loadStat(label: "1m", value: snapshot.load1)
                                loadStat(label: "5m", value: snapshot.load5)
                                loadStat(label: "15m", value: snapshot.load15)
                            }
                        }
                    }
                    
                    // Temperature
                    if let temp = snapshot.cpuTemperature {
                        GlassCard(padding: 16) {
                            HStack {
                                Label("Temperature", systemImage: "thermometer.medium")
                                    .font(AppTypography.headline)
                                Spacer()
                                if let current = temp.current {
                                    Text(String(format: "%.1f°C", current))
                                        .font(AppTypography.title3.monospacedDigit())
                                        .foregroundStyle(tempColor(current))
                                } else {
                                    Text("—")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    
                    // Cores
                    GlassCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Per Core")
                                .font(AppTypography.headline)
                            
                            if snapshot.cpuCores.isEmpty {
                                Text("Per-core data not reported")
                                    .font(AppTypography.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(snapshot.cpuCores) { core in
                                    CoreUsageRow(core: core)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
        }
        .navigationTitle("CPU Detail")
        .task {
            await viewModel.refreshTopProcesses()
        }
    }
    
    private func loadStat(label: String, value: Double) -> some View {
        VStack(alignment: .leading) {
            Text(label)
                .font(AppTypography.caption2)
                .foregroundStyle(.secondary)
            Text(String(format: "%.2f", value))
                .font(AppTypography.body.monospacedDigit().bold())
        }
    }
    
    private func tint(for percent: Double) -> Color {
        switch percent {
        case ..<60: return .semanticGreen
        case ..<85: return .semanticYellow
        default: return .semanticRed
        }
    }
    
    private func tempColor(_ temp: Double) -> Color {
        if temp >= 80 { return .semanticRed }
        if temp >= 60 { return .semanticYellow }
        return .semanticGreen
    }
}

private struct CoreUsageRow: View {
    let core: CpuCoreLoad

    var body: some View {
        HStack(spacing: 12) {
            Text("Core \(core.id)")
                .font(AppTypography.caption.monospacedDigit())
                .frame(width: 50, alignment: .leading)
            
            GeometryReader {
                geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.1))
                    
                    Capsule()
                        .fill(color(for: fraction))
                        .frame(width: max(0, min(geo.size.width * fraction, geo.size.width)))
                }
            }
            .frame(height: 6)
            
            Text(String(format: "%.0f%%", core.usagePercent))
                .font(AppTypography.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
    
    private var fraction: Double {
        max(0, min(core.usagePercent / 100, 1))
    }

    private func color(for fraction: Double) -> Color {
        switch fraction {
        case ..<0.6: return .semanticGreen
        case ..<0.85: return .semanticYellow
        default: return .semanticRed
        }
    }
}

struct MemoryDetailView: View {
    let snapshot: OverviewMetrics

    private var realUsed: Int64 {
        let available = snapshot.memAvailableBytes ?? (snapshot.memFreeBytes + snapshot.memBuffersBytes + snapshot.memCachedBytes)
        return max(0, snapshot.memTotalBytes - available)
    }
    
    private var cacheBytes: Int64 {
        snapshot.memBuffersBytes + snapshot.memCachedBytes
    }
    
    private var freeComponent: Int64 {
        max(0, snapshot.memTotalBytes - realUsed - cacheBytes)
    }

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(spacing: 16) {
                    GlassCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Memory Usage")
                                .font(AppTypography.headline)
                            
                            HStack {
                                ChartRing(value: Double(realUsed), total: Double(snapshot.memTotalBytes), color: .semanticBlue)
                                    .frame(width: 120, height: 120)
                                
                                Spacer()
                                
                                VStack(alignment: .trailing, spacing: 8) {
                                    statRow(label: "Total", value: ByteFormatter.bytes(snapshot.memTotalBytes), color: .primary)
                                    statRow(label: "Used", value: ByteFormatter.bytes(realUsed), color: .semanticBlue)
                                    statRow(label: "Cache", value: ByteFormatter.bytes(cacheBytes), color: .semanticYellow)
                                    statRow(label: "Free", value: ByteFormatter.bytes(freeComponent), color: .semanticGreen)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
        }
        .navigationTitle("Memory Detail")
    }

    private func percentage(_ value: Int64) -> String {
        guard snapshot.memTotalBytes > 0 else { return "0%" }
        let pct = (Double(value) / Double(snapshot.memTotalBytes)) * 100
        return String(format: "%.0f%%", pct)
    }
    
    private func statRow(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(label)
                .font(AppTypography.caption)
                .foregroundStyle(color.opacity(0.8))
            Text(value)
                .font(AppTypography.headline.monospacedDigit())
                .foregroundStyle(color)
        }
    }
}

struct DiskDetailView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let snapshot: OverviewMetrics
    @State private var showingSmartPassword = false
    @State private var sudoPassword = ""
    @State private var isLoadingSmart = false

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(spacing: 16) {
                    GlassCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Volumes")
                                .font(AppTypography.headline)
                            ForEach(volumesSorted) { volume in
                                VolumeRow(volume: volume)
                            }
                        }
                    }
                    
                    smartHealthSection
                }
                .padding()
            }
        }
        .navigationTitle("Disk Detail")
        .alert("SMART Health Check", isPresented: $showingSmartPassword) {
            SecureField("Sudo Password", text: $sudoPassword)
                .textContentType(.oneTimeCode)
            Button("Cancel", role: .cancel) {
                sudoPassword = ""
            }
            Button("Check") {
                loadSmartHealth()
            }
        } message: {
            Text("Enter your sudo password to read SMART health data from disks")
        }
    }

    private var volumesSorted: [DiskVolume] {
        snapshot.volumes.sorted { $0.usagePercent > $1.usagePercent }
    }
    
    @ViewBuilder
    private var smartHealthSection: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("SMART Health")
                        .font(AppTypography.headline)
                    Spacer()
                    if !viewModel.smartHealth.isEmpty {
                        Button {
                            showingSmartPassword = true
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
                
                if viewModel.capabilities?.hasSmart != true {
                    HStack {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Text("smartmontools not installed")
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if viewModel.smartHealth.isEmpty {
                    if isLoadingSmart {
                        HStack {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading SMART data...")
                                .font(AppTypography.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button {
                            showingSmartPassword = true
                        } label: {
                            Label("Check Disk Health", systemImage: "heart.text.square")
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    ForEach(viewModel.smartHealth) { device in
                        SmartDeviceRow(device: device)
                    }
                }
            }
        }
    }
    
    private func loadSmartHealth() {
        isLoadingSmart = true
        Task {
            await viewModel.refreshSmartHealth(sudoPassword: sudoPassword)
            await MainActor.run {
                isLoadingSmart = false
                sudoPassword = ""
            }
        }
    }
}

private struct SmartDeviceRow: View {
    let device: SmartDeviceHealth
    @State private var isExpanded = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(device.devicePath)
                                .font(AppTypography.headline)
                            healthBadge
                        }
                        if let model = device.model {
                            Text(model)
                                .font(AppTypography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            
            // Quick stats
            HStack(spacing: 16) {
                if let temp = device.temperature {
                    quickStat(icon: "thermometer", label: "Temp", value: String(format: "%.0f°C", temp), color: tempColor(temp))
                }
                if let hours = device.powerOnHours {
                    quickStat(icon: "clock", label: "Hours", value: formatHours(hours), color: .secondary)
                }
                if let sectors = device.reallocatedSectors {
                    quickStat(icon: "exclamationmark.triangle", label: "Bad Sectors", value: "\(sectors)", color: sectors > 0 ? .red : .green)
                }
            }
            
            // Expanded view with attributes
            if isExpanded && !device.attributes.isEmpty {
                Divider().background(Color.white.opacity(0.1))
                ForEach(device.attributes.prefix(10)) { attr in
                    HStack {
                        Text(attr.name)
                            .font(AppTypography.caption)
                        Spacer()
                        Text(attr.rawValue)
                            .font(AppTypography.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }
    
    private var healthBadge: some View {
        let color: Color = switch device.health {
        case .passed: .semanticGreen
        case .failed: .semanticRed
        case .unknown: .semanticYellow
        }
        return Chip(text: device.health.rawValue, color: color)
    }
    
    private func quickStat(icon: String, label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(value)
                    .font(AppTypography.caption.bold())
            }
            .foregroundStyle(color)
            Text(label)
                .font(AppTypography.caption2)
                .foregroundStyle(.secondary)
        }
    }
    
    private func tempColor(_ temp: Double) -> Color {
        if temp >= 60 { return .semanticRed }
        if temp >= 45 { return .semanticYellow }
        return .semanticGreen
    }
    
    private func formatHours(_ hours: Int) -> String {
        if hours >= 8760 {
            return String(format: "%.1f yr", Double(hours) / 8760)
        } else if hours >= 720 {
            return String(format: "%.0f mo", Double(hours) / 720)
        } else if hours >= 24 {
            return String(format: "%.0f d", Double(hours) / 24)
        }
        return "\(hours) h"
    }
}

private struct VolumeRow: View {
    let volume: DiskVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(volume.mountPoint)
                    .font(AppTypography.headline)
                if volume.mountPoint == "/" {
                    Chip(text: "root", color: .semanticBlue)
                }
                Spacer()
                Text(String(format: "%.0f%%", volume.usagePercent))
                    .font(AppTypography.subheadline.monospacedDigit())
                    .foregroundStyle(tint)
            }
            
            ProgressView(value: volume.usagePercent / 100)
                .tint(tint)
            
            HStack {
                Text(volume.fsType ?? "unknown")
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(ByteFormatter.bytes(volume.usedBytes)) / \(ByteFormatter.bytes(volume.totalBytes))")
                    .font(AppTypography.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var tint: Color {
        switch volume.usagePercent {
        case ..<60: return .semanticGreen
        case ..<80: return .semanticYellow
        default: return .semanticRed
        }
    }
}

struct ChartRing: View {
    let value: Double
    let total: Double
    let color: Color
    
    var body: some View {
        ZStack {
            Circle()
                .stroke(lineWidth: 12)
                .opacity(0.1)
                .foregroundColor(color)
            
            Circle()
                .trim(from: 0.0, to: CGFloat(min(value / total, 1.0)))
                .stroke(style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
                .foregroundColor(color)
                .rotationEffect(Angle(degrees: 270.0))
                .animation(.linear, value: value)
            
            VStack {
                Text(String(format: "%.0f%%", (value / total) * 100))
                    .font(AppTypography.title2.bold())
            }
        }
    }
}

struct Sparkline: View {
    let data: [Double]
    let color: Color
    
    var body: some View {
        Canvas { context, size in
            let width = size.width
            let height = size.height
            guard data.count > 1 else { return }
            let maxValue = max(data.max() ?? 1, 1)
            var path = Path()
            for (index, value) in data.enumerated() {
                let x = width * CGFloat(index) / CGFloat(max(data.count - 1, 1))
                let y = height - CGFloat(value / maxValue) * height
                if index == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            context.stroke(path, with: .color(color), lineWidth: 2)
            var fill = path
            fill.addLine(to: CGPoint(x: width, y: height))
            fill.addLine(to: CGPoint(x: 0, y: height))
            fill.closeSubpath()
            context.fill(fill, with: .color(color.opacity(0.12)))
        }
    }
}

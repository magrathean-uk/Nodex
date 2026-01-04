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
        ScreenScaffold {
            summarySection
            if snapshot.cpuTemperature != nil {
                temperatureSection
            }
            coreSection
        }
        .navigationTitle("CPU Detail")
        .task {
            await viewModel.refreshTopProcesses()
        }
    }
    
    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Summary")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Total Usage")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                    HStack(alignment: .center, spacing: 12) {
                        Text(String(format: "%.1f%%", snapshot.cpuUsagePercent))
                            .font(DS.heroMetricFont)
                            .foregroundStyle(tint(for: snapshot.cpuUsagePercent))
                        Spacer()
                        if !history.isEmpty {
                            Sparkline(data: history, color: tint(for: snapshot.cpuUsagePercent))
                                .frame(width: 120, height: 40)
                        }
                    }
                    CardDivider()
                    HStack(spacing: 24) {
                        loadStat(label: "1m", value: snapshot.load1)
                        loadStat(label: "5m", value: snapshot.load5)
                        loadStat(label: "15m", value: snapshot.load15)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private var temperatureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Temperature")
            Card {
                let temp = snapshot.cpuTemperature
                let current = temp?.current
                CardRow(
                    title: "CPU Temperature",
                    leadingIcon: "thermometer.medium",
                    leadingIconColor: current.map(tempColor) ?? DS.textSecondary,
                    accessory: {
                        Text(current.map { String(format: "%.1f°C", $0) } ?? "—")
                            .font(DS.metricValueFont)
                            .foregroundStyle(current.map(tempColor) ?? DS.textSecondary)
                    }
                )
            }
        }
    }

    private var coreSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Per Core")
            Card {
                VStack(spacing: 0) {
                    if snapshot.cpuCores.isEmpty {
                        Text("Per-core data not reported")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(DS.cardPadding)
                    } else {
                        ForEach(snapshot.cpuCores) { core in
                            CoreUsageRow(core: core)
                            if core.id != snapshot.cpuCores.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func loadStat(label: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(String(format: "%.2f", value))
                .font(DS.metricValueFont)
                .foregroundStyle(DS.textPrimary)
        }
    }

    private func tint(for percent: Double) -> Color {
        switch percent {
        case ..<60: return DS.success
        case ..<85: return DS.warning
        default: return DS.destructive
        }
    }
    
    private func tempColor(_ temp: Double) -> Color {
        if temp >= 80 { return DS.destructive }
        if temp >= 60 { return DS.warning }
        return DS.success
    }
}

private struct CoreUsageRow: View {
    let core: CpuCoreLoad

    var body: some View {
        HStack(spacing: 12) {
            Text("Core \(core.id)")
                .font(DS.rowSubtitleFont.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
                .frame(width: 52, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DS.cardFillElevated)
                    Capsule()
                        .fill(color(for: fraction))
                        .frame(width: max(0, min(geo.size.width * fraction, geo.size.width)))
                }
            }
            .frame(height: 6)

            Text(String(format: "%.0f%%", core.usagePercent))
                .font(DS.rowSubtitleFont.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
                .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .contentShape(Rectangle())
    }
    
    private var fraction: Double {
        max(0, min(core.usagePercent / 100, 1))
    }

    private func color(for fraction: Double) -> Color {
        switch fraction {
        case ..<0.6: return DS.success
        case ..<0.85: return DS.warning
        default: return DS.destructive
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
        ScreenScaffold {
            memorySection
        }
        .navigationTitle("Memory Detail")
    }
    
    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Memory Usage")
            Card {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        ChartRing(value: Double(realUsed), total: Double(snapshot.memTotalBytes), color: DS.accent)
                            .frame(width: 120, height: 120)

                        Spacer()

                        VStack(alignment: .trailing, spacing: 8) {
                            statRow(label: "Total", value: ByteFormatter.bytes(snapshot.memTotalBytes), color: DS.textPrimary)
                            statRow(label: "Used", value: ByteFormatter.bytes(realUsed), color: DS.accent)
                            statRow(label: "Cache", value: ByteFormatter.bytes(cacheBytes), color: DS.warning)
                            statRow(label: "Free", value: ByteFormatter.bytes(freeComponent), color: DS.success)
                        }
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private func statRow(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(color.opacity(0.8))
            Text(value)
                .font(DS.metricValueFont)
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
        ScreenScaffold {
            volumesSection
            smartHealthSection
        }
        .navigationTitle("Disk Detail")
        .sheet(isPresented: $showingSmartPassword) {
            PasswordPromptSheet(
                title: "SMART Health Check",
                message: "Enter your sudo password to read SMART health data from disks.",
                confirmTitle: "Check",
                password: $sudoPassword,
                onConfirm: { password in
                    sudoPassword = password
                    loadSmartHealth()
                },
                onCancel: {}
            )
            .presentationDetents([.height(280)])
        }
    }

    private var volumesSorted: [DiskVolume] {
        snapshot.volumes.sorted { $0.usagePercent > $1.usagePercent }
    }
    
    @ViewBuilder
    private var volumesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Volumes")
            Card {
                VStack(spacing: 0) {
                    ForEach(volumesSorted) { volume in
                        VolumeRow(volume: volume)
                        if volume.id != volumesSorted.last?.id {
                            CardDivider()
                        }
                    }
                }
            }
        }
    }

    private var smartHealthSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DSSectionHeader(title: "SMART Health")
                Spacer()
                if !viewModel.smartHealth.isEmpty {
                    Button {
                        showingSmartPassword = true
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DS.textSecondary)
                    }
                }
            }

            Card {
                VStack(spacing: 0) {
                    if viewModel.capabilities?.hasSmart != true {
                        CardRow(
                            title: "smartmontools not installed",
                            leadingIcon: "exclamationmark.triangle.fill",
                            leadingIconColor: DS.warning
                        )
                    } else if viewModel.smartHealth.isEmpty {
                        if isLoadingSmart {
                            CardRow(
                                title: "Loading SMART data...",
                                leadingIcon: "arrow.triangle.2.circlepath",
                                accessory: {
                                    ProgressView().controlSize(.small)
                                }
                            )
                        } else {
                            CardRow(
                                title: "Check Disk Health",
                                subtitle: "Run a SMART scan for connected disks",
                                leadingIcon: "heart.text.square",
                                action: { showingSmartPassword = true },
                                accessory: {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                        .foregroundStyle(DS.textTertiary)
                                }
                            )
                        }
                    } else {
                        ForEach(viewModel.smartHealth) { device in
                            SmartDeviceRow(device: device)
                            if device.id != viewModel.smartHealth.last?.id {
                                CardDivider()
                            }
                        }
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
    @Environment(\.displayScale) private var displayScale
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(device.devicePath)
                                .font(DS.rowTitleFont.weight(.semibold))
                                .foregroundStyle(DS.textPrimary)
                            healthBadge
                        }
                        if let model = device.model {
                            Text(model)
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                        }
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                        .foregroundStyle(DS.textTertiary)
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 16) {
                if let temp = device.temperature {
                    quickStat(icon: "thermometer", label: "Temp", value: String(format: "%.0f°C", temp), color: tempColor(temp))
                }
                if let hours = device.powerOnHours {
                    quickStat(icon: "clock", label: "Hours", value: formatHours(hours), color: DS.textSecondary)
                }
                if let sectors = device.reallocatedSectors {
                    quickStat(icon: "exclamationmark.triangle", label: "Bad Sectors", value: "\(sectors)", color: sectors > 0 ? DS.destructive : DS.success)
                }
            }

            if isExpanded && !device.attributes.isEmpty {
                Rectangle()
                    .fill(DS.divider)
                    .frame(height: 1 / displayScale)
                VStack(spacing: 6) {
                    ForEach(device.attributes.prefix(10)) { attr in
                        HStack {
                            Text(attr.name)
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                            Spacer()
                            Text(attr.rawValue)
                                .font(DS.rowSubtitleFont.monospacedDigit())
                                .foregroundStyle(DS.textSecondary)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .contentShape(Rectangle())
    }
    
    private var healthBadge: some View {
        let style: DSChipStyle = switch device.health {
        case .passed: .statusSuccess
        case .failed: .statusDanger
        case .unknown: .statusWarning
        }
        return DSChip(text: device.health.rawValue, style: style)
    }
    
    private func quickStat(icon: String, label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(value)
                    .font(DS.rowTitleFont.monospacedDigit())
            }
            .foregroundStyle(color)
            Text(label)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
        }
    }
    
    private func tempColor(_ temp: Double) -> Color {
        if temp >= 60 { return DS.destructive }
        if temp >= 45 { return DS.warning }
        return DS.success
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
                    .font(DS.rowTitleFont.weight(.semibold))
                if volume.mountPoint == "/" {
                    DSChip(text: "root", style: .tagAccent)
                }
                Spacer()
                Text(String(format: "%.0f%%", volume.usagePercent))
                    .font(DS.metricValueFont)
                    .foregroundStyle(tint)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DS.cardFillElevated)
                    Capsule()
                        .fill(tint)
                        .frame(width: max(0, min(geo.size.width * (volume.usagePercent / 100), geo.size.width)))
                }
            }
            .frame(height: 6)

            HStack {
                Text(volume.fsType ?? "unknown")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                Spacer()
                Text("\(ByteFormatter.bytes(volume.usedBytes)) / \(ByteFormatter.bytes(volume.totalBytes))")
                    .font(DS.rowSubtitleFont.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }

    private var tint: Color {
        switch volume.usagePercent {
        case ..<60: return DS.success
        case ..<80: return DS.warning
        default: return DS.destructive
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
                    .font(DS.metricValueFont)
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

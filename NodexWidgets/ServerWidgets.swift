//
//  ServerWidgets.swift
//  NodexWidgets
//
//  Widget Extension for Nodex - displays server status on the home screen
//
//  To add this widget to your project:
//  1. In Xcode, go to File > New > Target
//  2. Select "Widget Extension"
//  3. Name it "NodexWidgets"
//  4. Copy these files to the widget extension folder
//  5. Add App Groups capability to both main app and widget
//  6. Use shared UserDefaults with the app group for data sharing
//

import WidgetKit
import SwiftUI

// MARK: - Widget Data Model

struct ServerSnapshot: Codable {
    let serverName: String
    let hostname: String
    let isConnected: Bool
    let cpuUsage: Double
    let memoryUsage: Double
    let diskUsage: Double
    let uptime: Int64
    let lastUpdated: Date
    
    static let placeholder = ServerSnapshot(
        serverName: "My Server",
        hostname: "192.168.1.100",
        isConnected: true,
        cpuUsage: 45.0,
        memoryUsage: 62.0,
        diskUsage: 55.0,
        uptime: 86400 * 7,
        lastUpdated: Date()
    )
}

// MARK: - Timeline Provider

struct ServerTimelineProvider: TimelineProvider {
    typealias Entry = ServerEntry
    
    func placeholder(in context: Context) -> ServerEntry {
        ServerEntry(date: Date(), snapshot: .placeholder)
    }
    
    func getSnapshot(in context: Context, completion: @escaping (ServerEntry) -> Void) {
        let entry = ServerEntry(date: Date(), snapshot: loadSnapshot() ?? .placeholder)
        completion(entry)
    }
    
    func getTimeline(in context: Context, completion: @escaping (Timeline<ServerEntry>) -> Void) {
        let snapshot = loadSnapshot() ?? .placeholder
        let entry = ServerEntry(date: Date(), snapshot: snapshot)
        
        // Refresh every 15 minutes
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 15, to: Date())!
        let timeline = Timeline(entries: [entry], policy: .after(nextUpdate))
        completion(timeline)
    }
    
    private func loadSnapshot() -> ServerSnapshot? {
        // Load from shared UserDefaults (App Group)
        guard let defaults = UserDefaults(suiteName: "group.com.nodex.shared") else {
            return nil
        }
        
        guard let data = defaults.data(forKey: "widgetSnapshot"),
              let snapshot = try? JSONDecoder().decode(ServerSnapshot.self, from: data) else {
            return nil
        }
        
        return snapshot
    }
}

// MARK: - Timeline Entry

struct ServerEntry: TimelineEntry {
    let date: Date
    let snapshot: ServerSnapshot
}

// MARK: - Small Widget View

struct SmallServerWidget: View {
    let entry: ServerEntry
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(entry.snapshot.isConnected ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(entry.snapshot.serverName)
                    .font(.headline)
                    .lineLimit(1)
            }
            
            Spacer()
            
            VStack(alignment: .leading, spacing: 4) {
                MetricRow(icon: "cpu", label: "CPU", value: entry.snapshot.cpuUsage)
                MetricRow(icon: "memorychip", label: "MEM", value: entry.snapshot.memoryUsage)
                MetricRow(icon: "internaldrive", label: "DISK", value: entry.snapshot.diskUsage)
            }
            
            Text(entry.snapshot.lastUpdated, style: .relative)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: - Medium Widget View

struct MediumServerWidget: View {
    let entry: ServerEntry
    
    var body: some View {
        HStack(spacing: 16) {
            // Left side - server info
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle()
                        .fill(entry.snapshot.isConnected ? Color.green : Color.red)
                        .frame(width: 10, height: 10)
                    Text(entry.snapshot.serverName)
                        .font(.headline)
                }
                
                Text(entry.snapshot.hostname)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                Spacer()
                
                Text("Uptime: \(formatUptime(entry.snapshot.uptime))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                Text(entry.snapshot.lastUpdated, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            
            Spacer()
            
            // Right side - metrics
            VStack(spacing: 12) {
                CircularGauge(value: entry.snapshot.cpuUsage, label: "CPU")
                CircularGauge(value: entry.snapshot.memoryUsage, label: "MEM")
                CircularGauge(value: entry.snapshot.diskUsage, label: "DISK")
            }
        }
        .padding()
    }
    
    private func formatUptime(_ seconds: Int64) -> String {
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        return "\(hours)h"
    }
}

// MARK: - Large Widget View

struct LargeServerWidget: View {
    let entry: ServerEntry
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                VStack(alignment: .leading) {
                    HStack {
                        Circle()
                            .fill(entry.snapshot.isConnected ? Color.green : Color.red)
                            .frame(width: 10, height: 10)
                        Text(entry.snapshot.serverName)
                            .font(.title3.bold())
                    }
                    Text(entry.snapshot.hostname)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("Uptime")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(formatUptime(entry.snapshot.uptime))
                        .font(.subheadline.bold())
                }
            }
            
            Divider()
            
            // Metrics
            VStack(spacing: 16) {
                LargeMetricRow(
                    icon: "cpu",
                    label: "CPU Usage",
                    value: entry.snapshot.cpuUsage,
                    color: colorForValue(entry.snapshot.cpuUsage)
                )
                
                LargeMetricRow(
                    icon: "memorychip",
                    label: "Memory Usage",
                    value: entry.snapshot.memoryUsage,
                    color: colorForValue(entry.snapshot.memoryUsage)
                )
                
                LargeMetricRow(
                    icon: "internaldrive",
                    label: "Disk Usage",
                    value: entry.snapshot.diskUsage,
                    color: colorForValue(entry.snapshot.diskUsage)
                )
            }
            
            Spacer()
            
            // Footer
            HStack {
                Text("Last updated")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(entry.snapshot.lastUpdated, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
    }
    
    private func formatUptime(_ seconds: Int64) -> String {
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        return "\(hours)h"
    }
    
    private func colorForValue(_ value: Double) -> Color {
        if value >= 90 { return .red }
        if value >= 75 { return .orange }
        return .green
    }
}

// MARK: - Helper Views

struct MetricRow: View {
    let icon: String
    let label: String
    let value: Double
    
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            
            Spacer()
            
            Text("\(Int(value))%")
                .font(.caption.monospacedDigit().bold())
                .foregroundStyle(colorForValue(value))
        }
    }
    
    private func colorForValue(_ value: Double) -> Color {
        if value >= 90 { return .red }
        if value >= 75 { return .orange }
        return .green
    }
}

struct CircularGauge: View {
    let value: Double
    let label: String
    
    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 4)
                
                Circle()
                    .trim(from: 0, to: value / 100)
                    .stroke(colorForValue(value), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                
                Text("\(Int(value))")
                    .font(.caption.monospacedDigit().bold())
            }
            .frame(width: 36, height: 36)
            
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
    
    private func colorForValue(_ value: Double) -> Color {
        if value >= 90 { return .red }
        if value >= 75 { return .orange }
        return .green
    }
}

struct LargeMetricRow: View {
    let icon: String
    let label: String
    let value: Double
    let color: Color
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(color)
                Text(label)
                    .font(.subheadline)
                Spacer()
                Text("\(Int(value))%")
                    .font(.subheadline.monospacedDigit().bold())
                    .foregroundStyle(color)
            }
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color)
                        .frame(width: geo.size.width * (value / 100))
                }
            }
            .frame(height: 8)
        }
    }
}

// MARK: - Widget Configuration

struct ServerStatusWidget: Widget {
    let kind: String = "ServerStatusWidget"
    
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ServerTimelineProvider()) { entry in
            ServerWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Server Status")
        .description("Monitor your server's CPU, memory, and disk usage at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct ServerWidgetEntryView: View {
    @Environment(\.widgetFamily) var family
    let entry: ServerEntry
    
    var body: some View {
        switch family {
        case .systemSmall:
            SmallServerWidget(entry: entry)
        case .systemMedium:
            MediumServerWidget(entry: entry)
        case .systemLarge:
            LargeServerWidget(entry: entry)
        default:
            SmallServerWidget(entry: entry)
        }
    }
}

// MARK: - Widget Bundle

@main
struct NodexWidgetBundle: WidgetBundle {
    var body: some Widget {
        ServerStatusWidget()
    }
}

// MARK: - Previews

#Preview("Small Widget", as: .systemSmall) {
    ServerStatusWidget()
} timeline: {
    ServerEntry(date: .now, snapshot: .placeholder)
}

#Preview("Medium Widget", as: .systemMedium) {
    ServerStatusWidget()
} timeline: {
    ServerEntry(date: .now, snapshot: .placeholder)
}

#Preview("Large Widget", as: .systemLarge) {
    ServerStatusWidget()
} timeline: {
    ServerEntry(date: .now, snapshot: .placeholder)
}


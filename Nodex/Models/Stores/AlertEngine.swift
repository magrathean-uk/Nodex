import Foundation
import NodexCore

struct AlertEngine: Sendable {
    func aggregateAlerts(
        events: [LogEvent],
        services: [ServiceInfo],
        lookbackMinutes: Int
    ) -> [AlertItem] {
        // A service that is not loaded has no state of its own here, so its critical entries still count.
        let listedServices = Set(
            services.filter { $0.loadState != InstalledServiceUnit.loadState }.map(\.name))
        let failedServices = Set(services.filter { $0.state == .failed }.map(\.name))
        var failedServiceEvents: [String: [LogEvent]] = [:]
        var grouped: [String: [LogEvent]] = [:]
        for event in events {
            if let source = event.sourceService, listedServices.contains(source) {
                // A failed service gets one critical alert below, with its log lines attached.
                if failedServices.contains(source) { failedServiceEvents[source, default: []].append(event) }
                continue
            }
            if isPasswordCheck(event) { continue }
            let key = "\(event.sourceService ?? "system")|\(event.message)"
            grouped[key, default: []].append(event)
        }

        var items: [AlertItem] = []

        for (_, groupedEvents) in grouped {
            guard let last = groupedEvents.max(by: { $0.timestamp < $1.timestamp }) else {
                continue
            }
            let severity = highestSeverity(in: groupedEvents)
            // Sources that are not a listed service: keep critical entries, and the errors of the kernel, which
            // logs out-of-memory kills and disk errors below critical. Its warnings (priority 4) stay out: every
            // packet a firewall drops is one.
            let isKernel = last.sourceService == nil || last.sourceService == "kernel"
            let hasError = groupedEvents.contains { $0.severity == .warning && ($0.priority ?? 3) <= 3 }
            guard severity == .critical || (isKernel && hasError) else {
                continue
            }
            let firstSeen = groupedEvents.compactMap { $0.timestamp }.min() ?? last.timestamp
            let lastSeen = groupedEvents.compactMap { $0.timestamp }.max() ?? last.timestamp
            let item = AlertItem(
                id: UUID(),
                title: last.message,
                // Not a service: a name here would be looked up in the service list and read as inactive.
                serviceName: nil,
                severity: severity,
                category: last.category == .service ? .system : last.category,
                timestamp: last.timestamp,
                message: last.message,
                rawLog: rawLog(of: groupedEvents),
                currentServiceState: .other("unknown"),
                firstSeen: firstSeen,
                lastSeen: lastSeen,
                occurrenceCount: groupedEvents.count,
                relatedLogs: relatedLogs(of: groupedEvents)
            )
            items.append(item)
        }

        // Every failed service is critical, whatever it logged
        for service in services where service.state == .failed {
            let serviceEvents = failedServiceEvents[service.name] ?? []
            let now = Date()
            let item = AlertItem(
                id: UUID(),
                title: "Service failed: \(service.name)",
                serviceName: service.name,
                severity: .critical,
                category: .service,
                timestamp: now,
                message: service.description.isEmpty ? "Service failed" : service.description,
                rawLog: serviceEvents.isEmpty ? service.description : rawLog(of: serviceEvents),
                currentServiceState: .failed,
                firstSeen: now,
                lastSeen: now,
                occurrenceCount: 1,
                relatedLogs: relatedLogs(of: serviceEvents)
            )
            items.append(item)
        }

        let cutoff = Date().addingTimeInterval(-Double(max(1, lookbackMinutes)) * 60.0)
        let filtered = items.filter { $0.lastSeen >= cutoff || !$0.isResolved }
        return filtered.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// sudo logs every refusal at alert level, Nodex's own check for passwordless sudo included. That says what
    /// someone typed, not how the server is. Judged by the program, not by the login session it ran in: cron jobs
    /// can run in such a session too, and their critical entries count.
    private func isPasswordCheck(_ event: LogEvent) -> Bool {
        ["sudo", "su"].contains(event.program ?? event.sourceService)
    }

    private func highestSeverity(in events: [LogEvent]) -> AlertSeverity {
        if events.contains(where: { $0.severity == .critical }) { return .critical }
        if events.contains(where: { $0.severity == .warning }) { return .warning }
        return .info
    }

    private func rawLog(of events: [LogEvent]) -> String {
        events
            .sorted(by: { $0.timestamp < $1.timestamp })
            .map {
                "[\($0.timestamp.formatted(date: .abbreviated, time: .standard))] \($0.message)"
            }
            .joined(separator: "\n")
    }

    private func relatedLogs(of events: [LogEvent]) -> [String] {
        events
            .sorted(by: { $0.timestamp < $1.timestamp })
            .suffix(10)
            .map {
                "\($0.timestamp.formatted(date: .omitted, time: .standard)) — \($0.message)"
            }
    }
}

import Foundation
import NodexCore
import os

// MARK: - Network Streaming

actor NetworkMonitorService {
    private var streamTask: Task<Void, Never>?
    private var lastSnapshot: [String: (rx: Int64, tx: Int64, timestamp: Date)] = [:]
    private var continuations: [UUID: AsyncStream<[String: (rx: Int64, tx: Int64)]>.Continuation] =
        [:]

    func updates() -> AsyncStream<[String: (rx: Int64, tx: Int64)]> {
        AsyncStream { continuation in
            let id = UUID()
            self.continuations[id] = continuation

            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeContinuation(id: id)
                }
            }
        }
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    /// Streams through the view model's gated client, so a server held for a rejected credential or host key
    /// opens no connection (D42). A rejected credential or key, or the hold's refusal, ends the stream instead of
    /// retrying it; `onStop` hands that error to the view model.
    func startMonitoring(
        host: HostConfig,
        client: HostKeyGatedSSHClient,
        onStop: @escaping @Sendable (Error) async -> Void
    ) {
        cancelStream(resetSnapshot: true)
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.monitorLoop(host: host, client: client, onStop: onStop)
        }
    }

    func stopMonitoring() {
        cancelStream(resetSnapshot: true)
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }

    private func cancelStream(resetSnapshot: Bool) {
        streamTask?.cancel()
        streamTask = nil
        if resetSnapshot {
            lastSnapshot = [:]
        }
    }

    private func monitorLoop(
        host: HostConfig,
        client: HostKeyGatedSSHClient,
        onStop: @Sendable (Error) async -> Void
    ) async {
        let command =
            "while true; do cat /proc/net/dev; printf '\\n__NDX_END__\\n'; sleep 0.5; done"

        while !Task.isCancelled {
            lastSnapshot = [:]
            var parser = NetworkStreamFrameParser(marker: "__NDX_END__", maxBufferedBytes: 256 * 1_024)
            do {
                let stream = try await client.executeStream(on: host, command: command)
                for try await chunk in stream {
                    if Task.isCancelled { break }
                    let snapshots = parser.appendString(chunk)
                    for snapshot in snapshots {
                        await processSnapshot(snapshot)
                    }
                }
            } catch {
                if Task.isCancelled { break }
                if Self.endsStream(error) {
                    for continuation in continuations.values { continuation.finish() }
                    continuations.removeAll()
                    await onStop(error)
                    return
                }
                Logger.network.error("Network stream error: \(error)")
            }

            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    /// Another connection would meet the same rejection, or the hold refuses it.
    private static func endsStream(_ error: Error) -> Bool {
        if error is HostKeyHoldRefusal { return true }
        switch error as? SSHError {
        case .authenticationFailed?, .hostKeyMismatch?, .hostKeyNotTrusted?, .hostKeyStoreFailed?: return true
        default: return false
        }
    }

    /// Clamped: counters come from the server, and a rate above Int64.max would trap on conversion.
    private static func bytesPerSecond(_ bytes: Int64, over seconds: TimeInterval) -> Int64 {
        let rate = Double(bytes) / seconds
        return rate < 9.2e18 ? Int64(rate) : Int64.max
    }

    private func processSnapshot(_ raw: String) async {
        let now = Date()
        var newRates: [String: (rx: Int64, tx: Int64)] = [:]
        var sawInterface = false

        let lines = raw.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            guard let colonIndex = trimmed.firstIndex(of: ":") else { continue }
            let name = String(trimmed[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let statsPart = String(trimmed[trimmed.index(after: colonIndex)...])

            let stats = statsPart.split(separator: " ", omittingEmptySubsequences: true)

            guard stats.count >= 9,
                let rxBytes = Int64(stats[0]),
                let txBytes = Int64(stats[8]),
                rxBytes >= 0, txBytes >= 0
            else { continue }
            sawInterface = true

            if let previous = lastSnapshot[name] {
                let timeDiff = now.timeIntervalSince(previous.timestamp)
                if timeDiff > 0 {
                    let rxDiff = rxBytes - previous.rx
                    let txDiff = txBytes - previous.tx

                    if rxDiff >= 0 && txDiff >= 0 {
                        // Calculate rate per second
                        let rxRate = Self.bytesPerSecond(rxDiff, over: timeDiff)
                        let txRate = Self.bytesPerSecond(txDiff, over: timeDiff)
                        newRates[name] = (rx: rxRate, tx: txRate)
                    }
                }
            }

            lastSnapshot[name] = (rx: rxBytes, tx: txBytes, timestamp: now)
        }

        // A frame without a single readable interface is not a reading, so it never counts as live.
        guard sawInterface else { return }
        // Broadcast updates
        for continuation in continuations.values {
            continuation.yield(newRates)
        }
    }
}

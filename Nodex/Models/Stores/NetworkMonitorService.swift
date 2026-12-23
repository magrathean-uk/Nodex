import Foundation
import NodexCore
import os

// MARK: - Network Streaming

actor NetworkMonitorService {
    private var streamTask: Task<Void, Never>?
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
        cancelStream()
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.monitorLoop(host: host, client: client, onStop: onStop)
        }
    }

    func stopMonitoring() {
        cancelStream()
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }

    private func cancelStream() {
        streamTask?.cancel()
        streamTask = nil
    }

    private func monitorLoop(
        host: HostConfig,
        client: HostKeyGatedSSHClient,
        onStop: @Sendable (Error) async -> Void
    ) async {
        // Attempts in a row that ended without a single reading.
        var failures = 0
        while !Task.isCancelled {
            var meter = NetworkStreamRateMeter()
            var parser = NetworkStreamFrameParser(
                marker: NetworkStreamRateMeter.marker, maxBufferedBytes: 256 * 1_024)
            var hasReading = false
            do {
                let stream = try await client.executeStream(on: host, command: NetworkStreamRateMeter.command)
                for try await chunk in stream {
                    if Task.isCancelled { break }
                    for frame in parser.appendString(chunk) {
                        guard let rates = meter.rates(from: frame, receivedAt: Date()) else { continue }
                        hasReading = true
                        publish(rates)
                    }
                }
                if !hasReading, !Task.isCancelled {
                    Logger.network.error("Network stream ended without a reading")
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
            failures = hasReading ? 0 : failures + 1
            try? await Task.sleep(for: .seconds(NetworkStreamPolicy.retryDelay(afterFailures: failures)))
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

    /// Every update is one reading, also a first one without rates.
    private func publish(_ rates: [String: (rx: Int64, tx: Int64)]) {
        for continuation in continuations.values {
            continuation.yield(rates)
        }
    }
}

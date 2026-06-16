//
//  ExternalProbe.swift
//  Nodex
//
//  Phone-side probes for background health checks. Deliberately credential-free:
//  these run while the device is locked, when the SSH credential Keychain tier
//  (WhenUnlockedThisDeviceOnly) makes authenticated checks impossible.
//  No SSH, no NIOSSH, no SwiftUI imports — guarded by LogicChecks source scans.
//

import Foundation
import Network
import os

enum ExternalProbe {

    /// One-shot network-path check so a wake cycle on a device with no
    /// connectivity skips silently instead of declaring every server down.
    static func isNetworkAvailable() async -> Bool {
        let monitor = NWPathMonitor()
        let available = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            monitor.pathUpdateHandler = { path in
                let isFirst = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                guard isFirst else { return }
                continuation.resume(returning: path.status == .satisfied)
            }
            monitor.start(queue: .global(qos: .utility))
        }
        monitor.cancel()
        return available
    }

    /// TCP-dials the server's SSH endpoint. A refused or unanswered connection
    /// both count as unreachable: either way the monitored service entry point
    /// is down from this vantage.
    static func tcpReachable(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        guard port > 0, port <= 65_535, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return false
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: .tcp
        )

        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    connection.stateUpdateHandler = { state in
                        let outcome: Bool?
                        switch state {
                        case .ready:
                            outcome = true
                        case .failed, .cancelled:
                            outcome = false
                        case .waiting:
                            // No viable route or connection refused; NW would
                            // keep retrying past our window — treat as down.
                            outcome = false
                        case .setup, .preparing:
                            outcome = nil
                        @unknown default:
                            outcome = nil
                        }
                        guard let outcome else { return }
                        let isFirst = resumed.withLock { done -> Bool in
                            if done { return false }
                            done = true
                            return true
                        }
                        guard isFirst else { return }
                        continuation.resume(returning: outcome)
                    }
                    connection.start(queue: .global(qos: .utility))
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                return false
            }

            let first = await group.next() ?? false
            // Cancelling resolves the pending state-handler continuation (via
            // .cancelled) so the implicit drain below cannot hang.
            connection.cancel()
            group.cancelAll()
            return first
        }
    }

    /// GET against a public health URL; healthy mirrors the on-host
    /// `curl -fsS` semantics (any non-error status below 400).
    static func httpHealthy(urlString: String, timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (_, response) = try await session.data(for: URLRequest(url: url))
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<400).contains(http.statusCode)
        } catch {
            return false
        }
    }
}

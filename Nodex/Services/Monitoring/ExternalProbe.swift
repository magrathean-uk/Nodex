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
import NodexCore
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

    /// Maps the error a waiting or failed connection carries.
    static func dialOutcome(for error: NWError) -> BackgroundDialOutcome {
        switch error {
        case .dns:
            return .nameNotResolved
        case .posix(let code):
            return BackgroundDialOutcome(posixError: code.rawValue)
        default:
            return .timedOut
        }
    }

    /// Dials the server's SSH endpoint and waits for the server's greeting. The open port alone proves little:
    /// the kernel answers for a hung server, and a proxy for one that is off. Nothing is sent. A refused or
    /// unanswered connection both count as unreachable: either way the monitored service entry point
    /// is down from this vantage. See `BackgroundDialOutcome` for the rest.
    static func sshProbe(host: String, port: Int, timeout: TimeInterval) async -> BackgroundDialOutcome {
        guard port > 0, port <= 65_535, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return .timedOut
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: .tcp
        )
        // What a timeout reports: the reason the connection is still waiting, or a port without a greeting.
        let pendingReason = OSAllocatedUnfairLock<BackgroundDialOutcome?>(initialState: nil)

        return await withTaskGroup(of: BackgroundDialOutcome.self) { group in
            group.addTask {
                await withCheckedContinuation { (continuation: CheckedContinuation<BackgroundDialOutcome, Never>) in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    let finish: @Sendable (BackgroundDialOutcome) -> Void = { outcome in
                        let isFirst = resumed.withLock { done -> Bool in
                            if done { return false }
                            done = true
                            return true
                        }
                        guard isFirst else { return }
                        continuation.resume(returning: outcome)
                    }
                    connection.stateUpdateHandler = { [weak connection] state in
                        switch state {
                        case .ready:
                            pendingReason.withLock { $0 = .sshNotAnswering }
                            guard let connection else { return }
                            ExternalProbe.readGreeting(
                                from: connection, openedAt: ContinuousClock.now, received: Data(), finish: finish)
                        case .cancelled:
                            finish(.cancelled)
                        case .failed(let error):
                            finish(ExternalProbe.dialOutcome(for: error))
                        case .waiting(let error):
                            // A refusal is the host's answer. Anything else (no route
                            // yet, DNS not ready) may clear while the network settles:
                            // NW retries, and the timeout below reports the last reason.
                            let reason = ExternalProbe.dialOutcome(for: error)
                            pendingReason.withLock { $0 = reason }
                            if reason == .refused { finish(reason) }
                        case .preparing:
                            // Trying again: an earlier reason no longer explains a timeout.
                            pendingReason.withLock { $0 = nil }
                        case .setup:
                            break
                        @unknown default:
                            break
                        }
                    }
                    connection.start(queue: .global(qos: .utility))
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                // A cancelled sleep ends early: that is not a timeout.
                if Task.isCancelled { return .cancelled }
                return pendingReason.withLock { $0 } ?? .timedOut
            }

            let first = await group.next() ?? .cancelled
            // Cancelling resolves the pending state-handler continuation (via
            // .cancelled) so the implicit drain below cannot hang.
            connection.cancel()
            group.cancelAll()
            return first
        }
    }

    /// Reads until the greeting is recognised, the server closes or too much else has arrived. A fault on the
    /// phone's side (its network went away) stays that, and is not blamed on the server.
    private static func readGreeting(
        from connection: NWConnection, openedAt: ContinuousClock.Instant, received: Data,
        finish: @escaping @Sendable (BackgroundDialOutcome) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, isComplete, error in
            let all = received + (data ?? Data())
            if let isSSH = SSHGreetingPolicy.isSSHServer(all) {
                finish(isSSH ? .connected : .sshNotAnswering)
            } else if let error {
                let outcome = ExternalProbe.dialOutcome(for: error)
                finish(outcome.judgesServer ? .sshNotAnswering : outcome)
            } else if isComplete {
                let seconds = (ContinuousClock.now - openedAt) / .seconds(1)
                finish(SSHGreetingPolicy.dialOutcome(closedAfter: seconds, received: all))
            } else {
                readGreeting(from: connection, openedAt: openedAt, received: all, finish: finish)
            }
        }
    }

    /// Follows a redirect only within the probed host, judged against the hop
    /// being redirected (not the first request): the target must be https on the
    /// same port, an http to https step on the default ports (80 to 443), or the
    /// same scheme and port. Any https to http step is refused, as is another
    /// host (a public URL that 302s to a LAN address), so the 3xx response
    /// itself is what gets classified.
    static func redirectAllowed(from hop: URL?, to target: URL?) -> Bool {
        guard let hop, let target,
            let hopHost = hop.host?.lowercased(), let targetHost = target.host?.lowercased(),
            let hopScheme = hop.scheme?.lowercased(), let targetScheme = target.scheme?.lowercased()
        else { return false }
        func port(_ url: URL, _ scheme: String) -> Int? { url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil) }
        guard hopHost == targetHost, let hopPort = port(hop, hopScheme), let targetPort = port(target, targetScheme)
        else { return false }
        if targetScheme == hopScheme { return hopPort == targetPort }
        return hopScheme == "http" && targetScheme == "https" && (hopPort == targetPort || (hopPort == 80 && targetPort == 443))
    }

    private final class SameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        // Completion-handler form: the async form of this Objective-C
        // requirement crashes swift-frontend 6.4.2 when emitting the module
        // for the iOS app target (SILGen native-to-foreign thunk).
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(
                ExternalProbe.redirectAllowed(
                    from: task.currentRequest?.url ?? task.originalRequest?.url, to: request.url) ? request : nil)
        }
    }

    /// GET against a public health URL; healthy mirrors the on-host
    /// `curl -fsS` semantics (any non-error status below 400). Redirects are
    /// followed only within the same origin (see `redirectAllowed`).
    /// `protocolClasses` is a test seam for URLProtocol stubs.
    static func httpHealthy(
        urlString: String, timeout: TimeInterval, protocolClasses: [AnyClass]? = nil
    ) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        // A delegate session retains its delegate until invalidated.
        let session = URLSession(
            configuration: configuration, delegate: SameOriginRedirectDelegate(), delegateQueue: nil)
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

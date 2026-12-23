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

    /// Why a TCP dial of the SSH endpoint ended the way it did.
    enum TCPOutcome: Equatable, Sendable {
        case connected
        case refused
        case timedOut
        case nameNotResolved
        case noRoute
        case cancelled

        /// False when the dial failed on the phone's side (DNS, routing) or was
        /// cancelled: that says nothing about the server, so it was not checked.
        var judgesServer: Bool {
            switch self {
            case .connected, .refused, .timedOut: return true
            case .nameNotResolved, .noRoute, .cancelled: return false
            }
        }

        /// Alert text for an outcome that counts as unreachable, else nil.
        func failureMessage(serverName: String) -> String? {
            switch self {
            case .refused: return "\(serverName): the SSH port refused the connection."
            case .timedOut: return "\(serverName): no answer from this device on the SSH endpoint."
            case .connected, .nameNotResolved, .noRoute, .cancelled: return nil
            }
        }
    }

    /// Maps the error a waiting or failed connection carries. EHOSTDOWN (a host
    /// on this network that does not respond) and any unlisted error stay
    /// "no answer"; only known DNS and routing faults are the phone's.
    static func tcpOutcome(for error: NWError) -> TCPOutcome {
        switch error {
        case .dns:
            return .nameNotResolved
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return .refused
            case .ENETDOWN, .ENETUNREACH, .EHOSTUNREACH, .EADDRNOTAVAIL: return .noRoute
            case .ECANCELED: return .cancelled
            default: return .timedOut
            }
        default:
            return .timedOut
        }
    }

    /// TCP-dials the server's SSH endpoint. A refused or unanswered connection
    /// both count as unreachable: either way the monitored service entry point
    /// is down from this vantage. See `TCPOutcome.judgesServer` for the rest.
    static func tcpProbe(host: String, port: Int, timeout: TimeInterval) async -> TCPOutcome {
        guard port > 0, port <= 65_535, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return .timedOut
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: .tcp
        )

        return await withTaskGroup(of: TCPOutcome.self) { group in
            group.addTask {
                await withCheckedContinuation { (continuation: CheckedContinuation<TCPOutcome, Never>) in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    connection.stateUpdateHandler = { state in
                        let outcome: TCPOutcome?
                        switch state {
                        case .ready:
                            outcome = .connected
                        case .cancelled:
                            outcome = .cancelled
                        case .failed(let error), .waiting(let error):
                            // Waiting: NW would keep retrying past our window,
                            // so its error is taken as the answer.
                            outcome = ExternalProbe.tcpOutcome(for: error)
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
                // A cancelled sleep ends early: that is not a timeout.
                return Task.isCancelled ? .cancelled : .timedOut
            }

            let first = await group.next() ?? .cancelled
            // Cancelling resolves the pending state-handler continuation (via
            // .cancelled) so the implicit drain below cannot hang.
            connection.cancel()
            group.cancelAll()
            return first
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

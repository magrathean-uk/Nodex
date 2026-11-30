import Foundation
import NodexCore
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

actor SSHClient {
    static let shared = SSHClient()
    private static let didRegisterRSAAlgorithms: Void = {
        RSAKeySupport.registerAlgorithms()
    }()

    enum CommandChannel {
        case fast
        case ops
        case logs
    }

    private init() {
        _ = Self.didRegisterRSAAlgorithms
    }
    // iOS requires single-threaded NIO — multi-threading causes scheduler issues.
    private let sharedEventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)


    private var connections: [SSHServerID: SSHActiveConnection] = [:]
    private var authTrackers: [SSHServerID: AuthAttemptTracker] = [:]
    private var shellRunners: [SSHServerID: [CommandChannel: PTYCommandRunner]] = [:]
    private let sudoSessions = SudoSessionCache()
    private var commandMetricsRecorder = CommandMetricsRecorder(maxEntries: 200)

    // MARK: - Sudo Password Caching

    func cacheSudoPassword(for server: HostConfig, password: String) async {
        await sudoSessions.cachePassword(password, for: SSHServerID(server))
    }

    func getCachedSudoPassword(for server: HostConfig) async -> String? {
        await sudoSessions.cachedPassword(for: SSHServerID(server))
    }

    func commandMetricsSnapshot() -> [CommandMetricSample] {
        commandMetricsRecorder.recent
    }

    // MARK: - Public API

    func execute(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops
    ) async throws -> String {
        return try await execute(
            on: server, rawCommand: command.raw, timeout: timeout, channel: channel)
    }

    /// Execute a command with automatic retry on transient failures.
    /// Uses exponential backoff between attempts.
    func executeWithRetry(
        on server: HostConfig,
        rawCommand: String,
        maxRetries: Int = 2,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops
    ) async throws -> String {
        var lastError: Error?
        for attempt in 0...maxRetries {
            try Task.checkCancellation()
            do {
                return try await execute(
                    on: server, rawCommand: rawCommand, timeout: timeout, channel: channel)
            } catch let error as SSHError {
                lastError = error

                // Don't retry auth failures or parse errors
                switch error {
                case .authenticationFailed:
                    throw error
                case .parseError:
                    throw error
                case .timeout, .connectionFailed, .commandFailed:
                    // These are retriable
                    if attempt < maxRetries {
                        let delay = pow(2.0, Double(attempt)) * 0.5  // 0.5s, 1s, 2s...
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    }
                default:
                    throw error
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                throw error
            }
        }
        throw lastError ?? SSHError.commandFailed("Max retries exceeded")
    }

    /// A command sent this way is treated as mutating: the shell losing it is never followed by a re-send.
    func execute(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops
    ) async throws -> String {
        try await execute(on: server, rawCommand: rawCommand, timeout: timeout, channel: channel, readOnly: false)
    }

    /// Runs a command on a shell channel. When the shell loses it (a timeout, a closed shell session or an
    /// unreadable exit status), a read-only command is sent again on a direct exec channel; any other ends with
    /// RemoteCommandOutcomeUnknown and is never sent twice (#7).
    func execute(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval,
        channel: CommandChannel,
        readOnly: Bool
    ) async throws -> String {
        let started = Date()
        let runner = try await runner(for: server, channel: channel)
        try HostKeyHoldCheck.verify()
        do {
            let output = try await runner.run(command: rawCommand, timeout: timeout)
            recordCommandMetric(
                label: "shell.\(channel.metricLabel)",
                started: started,
                output: output,
                error: nil,
                fallbackUsed: false
            )
            return output
        } catch {
            if let authError = authFailureError(for: server) {
                recordCommandMetric(
                    label: "shell.\(channel.metricLabel)",
                    started: started,
                    output: nil,
                    error: authError,
                    fallbackUsed: false
                )
                throw authError
            }
            if SSHRuntimePolicy.shouldFallback(for: error, command: rawCommand, readOnly: readOnly) {
                await resetRunner(for: server, channel: channel)
                let connection = try await resolveConnection(for: server)
                do {
                    let output = try await runDirectCommand(rawCommand, using: connection, timeout: timeout)
                    recordCommandMetric(
                        label: "shell.\(channel.metricLabel)",
                        started: started,
                        output: output,
                        error: nil,
                        fallbackUsed: true
                    )
                    return output
                } catch {
                    recordCommandMetric(
                        label: "shell.\(channel.metricLabel)",
                        started: started,
                        output: nil,
                        error: error,
                        fallbackUsed: true
                    )
                    throw error
                }
            }
            if SSHRuntimePolicy.shouldResetRunner(for: error) {
                await resetRunner(for: server, channel: channel)
            }
            recordCommandMetric(
                label: "shell.\(channel.metricLabel)",
                started: started,
                output: nil,
                error: error,
                fallbackUsed: false
            )
            if !readOnly, let unknown = SSHRuntimePolicy.outcomeUnknown(after: error) {
                throw unknown
            }
            throw error
        }
    }

    func execute(
        on server: HostConfig,
        plan: RemoteCommandPlan,
        sudoPassword: String? = nil
    ) async throws -> String {
        if plan.privilege == .sudo {
            let session = sudoSession(for: server)
            if let sudoPassword {
                try await session.prime(password: sudoPassword, channel: plan.sudoChannel)
            }
            return try await session.run(
                rawCommand: plan.rawCommand,
                timeout: plan.timeout,
                transport: plan.transport
            )
        }

        switch plan.transport {
        case .direct:
            return try await executeDirect(
                on: server,
                rawCommand: plan.rawCommand,
                timeout: plan.timeout
            )
        case .shell(let channel):
            return try await execute(
                on: server,
                rawCommand: plan.rawCommand,
                timeout: plan.timeout,
                channel: SSHClient.CommandChannel(channel),
                readOnly: plan.isReadOnly
            )
        }
    }

    func executeDirect(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval = 10
    ) async throws -> String {
        return try await executeDirect(on: server, rawCommand: command.raw, timeout: timeout)
    }

    func executeDirect(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10
    ) async throws -> String {
        let started = Date()
        let connection = try await resolveConnection(for: server)
        try HostKeyHoldCheck.verify()
        do {
            let output = try await runDirectCommand(rawCommand, using: connection, timeout: timeout)
            recordCommandMetric(
                label: "direct",
                started: started,
                output: output,
                error: nil,
                fallbackUsed: false
            )
            return output
        } catch {
            recordCommandMetric(
                label: "direct",
                started: started,
                output: nil,
                error: error,
                fallbackUsed: false
            )
            throw error
        }
    }

    func executeDirectWithRetry(
        on server: HostConfig,
        rawCommand: String,
        maxRetries: Int = 1,
        timeout: TimeInterval = 10
    ) async throws -> String {
        var lastError: Error?
        for attempt in 0...maxRetries {
            try Task.checkCancellation()
            do {
                return try await executeDirect(
                    on: server, rawCommand: rawCommand, timeout: timeout)
            } catch let error as SSHError {
                lastError = error
                try Task.checkCancellation()
                switch error {
                case .authenticationFailed, .parseError, .hostKeyMismatch, .hostKeyNotTrusted:
                    throw error
                default:
                    await disconnect(server: server)
                    if attempt < maxRetries {
                        continue
                    }
                    throw error
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                await disconnect(server: server)
                try Task.checkCancellation()
                if attempt < maxRetries {
                    continue
                }
                throw error
            }
        }
        throw lastError ?? SSHError.commandFailed("Max retries exceeded")
    }

    /// One command on a private connection that is never pooled: the onboarding authentication test must
    /// prove its own draft credential, so no saved-server poll can join or reuse it and its rejection
    /// reaches only this caller. It makes the checks and host-key contacts of resolveConnection, keeps
    /// no entry in `connections` or `authTrackers`, and closes the connection on every path. Only a
    /// transport error is tried again (never a rejected credential or a host-key error).
    func executeOnPrivateConnection(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        maxRetries: Int = 1
    ) async throws -> String {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await runOnPrivateConnection(on: server, rawCommand: rawCommand, timeout: timeout)
            } catch let error as SSHError {
                switch error {
                case .authenticationFailed, .parseError, .hostKeyMismatch, .hostKeyNotTrusted:
                    throw error
                default:
                    if attempt >= maxRetries { throw error }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if attempt >= maxRetries { throw error }
            }
            attempt += 1
        }
    }

    private func runOnPrivateConnection(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval
    ) async throws -> String {
        guard await MainActor.run(body: { KnownHostsStore.shared.isAvailable }) else {
            throw SSHError.connectionFailed(KnownHostsStoreError.notConfigured.localizedDescription)
        }
        try HostKeyHoldCheck.verify()
        let connection = SSHActiveConnection(
            hostConfig: server,
            authTracker: SSHAuthenticationCoordinator.makeTracker(for: server),
            group: sharedEventLoopGroup
        )
        defer { Task { await connection.close() } }
        let task = Task<Channel, Error> {
            try HostKeyHoldCheck.verify()
            return try await performConnect(
                to: server, group: connection.group, authTracker: connection.authTracker)
        }
        connection.connectionTask = task
        connection.channel = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        connection.connectionTask = nil
        try HostKeyHoldCheck.verify()
        return try await runDirectCommand(rawCommand, using: connection, timeout: timeout)
    }

    func executeWithStatus(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops,
        input: String? = nil,
        readOnly: Bool = false
    ) async throws -> PTYCommandResult {
        // Only a read-only probe without input or sudo is sent again on a direct channel, and only once (#7, D48).
        let runner = try await runner(for: server, channel: channel)
        try HostKeyHoldCheck.verify()
        do {
            let result = try await runner.runWithStatus(
                command: rawCommand, timeout: timeout, input: input)
            if result.exitCode != -1 || !SSHRuntimePolicy.mayResend(rawCommand, readOnly: readOnly, input: input) {
                return result
            }
        } catch {
            if let authError = authFailureError(for: server) {
                throw authError
            }
            if SSHRuntimePolicy.shouldFallback(for: error, command: rawCommand, readOnly: readOnly, input: input) {
                await resetRunner(for: server, channel: channel)
                return try await runWithStatusFallback(
                    on: server,
                    rawCommand: rawCommand,
                    timeout: timeout
                )
            }
            if SSHRuntimePolicy.shouldResetRunner(for: error) {
                await resetRunner(for: server, channel: channel)
            }
            throw error
        }
        // The status line was unreadable: one direct attempt, outside the catch above, so its failure is final.
        return try await runWithStatusFallback(on: server, rawCommand: rawCommand, timeout: timeout)
    }

    func executeWithSudo(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops
    ) async throws -> String {
        try await sudoSession(for: server).run(
            rawCommand: rawCommand,
            timeout: timeout,
            transport: .shell(channel: RemoteCommandChannel(channel))
        )
    }

    func primeSudoTicket(
        on server: HostConfig,
        password: String,
        channel: CommandChannel = .ops
    ) async throws {
        try await sudoSessions.prime(
            sudoSession(for: server), password: password, for: SSHServerID(server), channel: channel)
    }

    func disconnect(server: HostConfig) async {
        let id = SSHServerID(server)
        let runners = shellRunners.removeValue(forKey: id)
        let connection = connections.removeValue(forKey: id)
        authTrackers.removeValue(forKey: id)

        await sudoSessions.clear(for: id)
        if let runners {
            for runner in runners.values {
                await runner.close()
            }
        }
        if let connection {
            await connection.close()
        }
    }

    // MARK: - Connection Management

    func resolveConnection(for server: HostConfig) async throws -> SSHActiveConnection {
        // The single SSH entry point: refuse while the host-key trust store is
        // unavailable, or a changed key would be offered as a first-contact key.
        guard await MainActor.run(body: { KnownHostsStore.shared.isAvailable }) else {
            throw SSHError.connectionFailed(KnownHostsStoreError.notConfigured.localizedDescription)
        }
        // The host-key hold of a call that came through the app's gate, checked again at each point of
        // contact (here, before a new connection opens and before a command is sent), so a call admitted
        // before a hold makes no contact after it (D35).
        try HostKeyHoldCheck.verify()

        let id = SSHServerID(server)
        let connection: SSHActiveConnection

        if let existing = connections[id] {
            connection = existing
        } else {
            let tracker = SSHAuthenticationCoordinator.makeTracker(for: server)
            connection = SSHActiveConnection(
                hostConfig: server,
                authTracker: tracker,
                group: sharedEventLoopGroup
            )
            connections[id] = connection
            if let tracker {
                authTrackers[id] = tracker
            } else {
                authTrackers.removeValue(forKey: id)
            }
        }

        // Return existing channel if active
        if let channel = connection.channel, channel.isActive {
            return connection
        }

        // If a connection attempt is already in progress, await it
        if let task = connection.connectionTask,
            let attemptID = connection.connectionAttemptID
        {
            let waiters = connection.connectionWaiters
            if waiters.join() {
                return try await finishConnectionAttempt(
                    task,
                    attemptID: attemptID,
                    waiters: waiters,
                    connection: connection,
                    serverID: id
                )
            }
            // Its last waiter cancelled it: the attempt is gone, so this caller starts its own (D90).
            if connection.connectionAttemptID == attemptID {
                connection.connectionTask = nil
                connection.connectionAttemptID = nil
                // The replacement gets its own authentication state: a rejection the cancelled attempt recorded is
                // not the new attempt's (D93).
                let fresh = SSHAuthenticationCoordinator.makeTracker(for: server)
                connection.authTracker = fresh
                authTrackers[id] = fresh
            }
        }

        // Start new connection task
        let attemptTracker = connection.authTracker
        let attemptID = UUID()
        let task = Task<Channel, Error> {
            try HostKeyHoldCheck.verify()
            return try await performConnect(
                to: server,
                group: connection.group,
                authTracker: attemptTracker
            )
        }

        connection.connectionTask = task
        connection.connectionAttemptID = attemptID
        let waiters = connection.connectionWaiters
        _ = waiters.join()
        return try await finishConnectionAttempt(
            task,
            attemptID: attemptID,
            waiters: waiters,
            connection: connection,
            serverID: id
        )
    }

    private func finishConnectionAttempt(
        _ task: Task<Channel, Error>,
        attemptID: UUID,
        waiters: SSHConnectWaiters,
        connection: SSHActiveConnection,
        serverID: SSHServerID
    ) async throws -> SSHActiveConnection {
        do {
            let completed = try await waiters.value(of: task)  // every waiter gone: cancelled (D75)
            // Only the current attempt with a live waiter publishes; a superseded or cancelled one closes (D93).
            // Shared only while no newer attempt is in flight: a stale (closed) channel of an earlier attempt that a
            // replacement is now reconnecting must take the superseded close-and-cancel path (D97).
            let published =
                connections[serverID] === connection && connection.connectionAttemptID == nil ? connection.channel : nil
            let channel = try await waiters.channelToPublish(
                completed,
                isCurrent: connections[serverID] === connection && connection.connectionAttemptID == attemptID,
                published: published)
            // The first waiter already published and cleared the attempt; later waiters share it unchanged (D94).
            if published === channel { return connection }
            connection.channel = channel
            connection.connectionTask = nil
            connection.connectionAttemptID = nil
            return connection
        } catch {
            if connections[serverID] === connection,
                connection.connectionAttemptID == attemptID
            {
                connections.removeValue(forKey: serverID)
                authTrackers.removeValue(forKey: serverID)
                await connection.close()
            }
            throw error
        }
    }

    private func runner(for server: HostConfig, channel: CommandChannel) async throws
        -> PTYCommandRunner
    {
        let id = SSHServerID(server)
        if let runner = shellRunners[id]?[channel] {
            return runner
        }

        let runner = PTYCommandRunner { [weak self] in
            guard let self else {
                throw SSHError.connectionFailed("SSH client unavailable")
            }
            return try await self.openShellSession(for: server)
        }

        var runners = shellRunners[id] ?? [:]
        runners[channel] = runner
        shellRunners[id] = runners
        return runner
    }

    /// Open the .fast and .ops channels in parallel so the first poll has no cold-start delay.
    func prewarmChannels(for server: HostConfig) async {
        async let fastRunner = try? runner(for: server, channel: .fast)
        async let opsRunner = try? runner(for: server, channel: .ops)
        _ = await (fastRunner, opsRunner)
    }

    private func resetRunner(for server: HostConfig, channel: CommandChannel) async {
        let id = SSHServerID(server)
        guard var runners = shellRunners[id],
            let runner = runners.removeValue(forKey: channel)
        else {
            return
        }
        if runners.isEmpty {
            shellRunners.removeValue(forKey: id)
        } else {
            shellRunners[id] = runners
        }
        await runner.close()
    }

    private func authFailureError(for server: HostConfig) -> SSHError? {
        let id = SSHServerID(server)
        guard let tracker = authTrackers[id],
            let reason = tracker.failureReason
        else {
            return nil
        }
        return .authenticationFailed(
            SSHAuthenticationCoordinator.failureMessage(for: tracker, reason: reason)
        )
    }

    private func recordCommandMetric(
        label: String,
        started: Date,
        output: String?,
        error: Error?,
        fallbackUsed: Bool
    ) {
        let timedOut: Bool
        if let sshError = error as? SSHError, case .timeout = sshError {
            timedOut = true
        } else {
            timedOut = error?.localizedDescription.localizedCaseInsensitiveContains("timed out") == true
        }
        commandMetricsRecorder.record(
            CommandMetricSample(
                label: label,
                duration: Date().timeIntervalSince(started),
                outputBytes: output?.utf8.count ?? 0,
                timedOut: timedOut,
                fallbackUsed: fallbackUsed,
                timestamp: Date()
            )
        )
    }


    private func performConnect(
        to server: HostConfig,
        group: MultiThreadedEventLoopGroup,
        authTracker: AuthAttemptTracker?
    ) async throws -> Channel {
        // This server's lines only: another server's connect keeps its own (D74).
        let diagnostics = SSHDiagnosticLog.shared.begin(for: server)
        diagnostics.log("performConnect: \(server.username)@\(server.hostname):\(server.port) auth=\(server.authMethod.diagnosticDescription)")
        let authAttempts = SSHAuthPromiseBox()
        let timing = SSHConnectTimingRecorder()
        // Stops the auth timeout during host-key checks (the trust prompt); cancels a pending one on exit (D74).
        let authPause = SSHTimeoutPause()
        defer { authPause.finish() }
        let userRejected = HostKeyHoldCheck.userRejected  // the calling gate's, for a trust prompt (D40)

        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(30))
            // TCP-level keepalive: tells the OS to probe and detect dead connections.
            // The app's 60s heartbeat prevents NAT timeouts; SO_KEEPALIVE ensures OS-level detection.
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelInitializer { channel in
                let authDelegate: NIOSSHClientUserAuthenticationDelegate
                do {
                    authDelegate = try SSHAuthenticationCoordinator.createDelegate(
                        for: server, tracker: authTracker, diagnostics: diagnostics)
                    diagnostics.log("performConnect: authDelegate created OK — \(type(of: authDelegate))")
                } catch {
                    diagnostics.log("performConnect: createAuthDelegate FAILED — \(error)")
                    return channel.eventLoop.makeFailedFuture(error)
                }

                let serverAuth = HostKeyVerifier(server: server, timing: timing, userRejected: userRejected, pause: authPause, diagnostics: diagnostics)
                let handler = NIOSSHHandler(
                    role: .client(
                        .init(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil
                )

                do {
                    // Happy Eyeballs runs this once per connection attempt: each keeps its own auth promise (D42).
                    try authAttempts.installHandlers(handler, on: channel, tracker: authTracker, diagnostics: diagnostics)
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }

        let channel: Channel
        do {
            diagnostics.log("performConnect: TCP connecting...")
            timing.markStart(.tcp)
            channel = try await bootstrap.connect(host: server.hostname, port: server.port).get()
            timing.markEnd(.tcp, andStart: .auth)
            diagnostics.log("performConnect: TCP connected, waiting for SSH auth...")
        } catch {
            diagnostics.log("performConnect: TCP connect FAILED — \(error)")
            throw SSHConnectionErrorMapper.map(error, server: server, authTracker: authTracker)
        }

        // The authentication of the attempt that won the connection race, never another attempt's (D42).
        guard let authResult = authAttempts.authenticationResult(for: channel) else {
            try? await channel.close()
            throw SSHError.connectionFailed("The connection opened without its authentication handler.")
        }
        do {
            try await withSSHTimeout(
                seconds: 30,
                future: authResult,
                pause: authPause,
                onCancel: { channel.close(promise: nil) }
            )
            timing.markEnd(.auth)
            diagnostics.log("performConnect: SSH auth SUCCEEDED")
        } catch {
            diagnostics.log("performConnect: SSH auth FAILED — \(error)")
            try? await channel.close()
            throw SSHConnectionErrorMapper.map(error, server: server, authTracker: authTracker)
        }

        timing.emitIfEnabled(to: diagnostics)
        return channel
    }

    private func openShellSession(for host: HostConfig) async throws -> PTYShellSession {
        let connection = try await resolveConnection(for: host)
        return try await openShellSession(using: connection, host: host)
    }

    private func openShellSession(using connection: SSHActiveConnection, host: HostConfig) async throws
        -> PTYShellSession
    {
        guard let rootChannel = connection.channel, rootChannel.isActive else {
            throw SSHError.connectionFailed("No active connection")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let outputBox = StreamContinuationBox<[UInt8]>()
            let outputStream = AsyncStream<[UInt8]> { streamContinuation in
                outputBox.continuation = streamContinuation
            }

            rootChannel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { handlerResult in
                switch handlerResult {
                case .failure(let error):
                    outputBox.finish()
                    continuation.resume(throwing: error)
                case .success(let sshHandler):
                    let childPromise = rootChannel.eventLoop.makePromise(of: Channel.self)
                    sshHandler.createChannel(childPromise, channelType: .session) {
                        childChannel, channelType in
                        guard case .session = channelType else {
                            return childChannel.eventLoop.makeFailedFuture(
                                SSHError.commandFailed("Invalid channel type"))
                        }
                        return childChannel.pipeline.addHandler(
                            PTYInboundHandler(outputBox: outputBox))
                    }

                    childPromise.futureResult.whenComplete { result in
                        switch result {
                        case .success(let child):
                            let session = PTYShellSession(
                                channel: child,
                                output: outputStream,
                                outputBox: outputBox
                            )
                            continuation.resume(returning: session)
                        case .failure(let error):
                            outputBox.finish()
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

}

private extension SSHClient.CommandChannel {
    var metricLabel: String {
        switch self {
        case .fast: return "fast"
        case .ops: return "ops"
        case .logs: return "logs"
        }
    }
}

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
    let sharedEventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)


    // The four below are also read by RealSSHExecutor+ShellSession.swift.
    var connections: [SSHServerID: SSHActiveConnection] = [:]
    var authTrackers: [SSHServerID: AuthAttemptTracker] = [:]
    var shellRunners: [SSHServerID: [CommandChannel: PTYCommandRunner]] = [:]
    /// Replaced after they lost a command, but still at work on others.
    var retiredRunners: [SSHServerID: [PTYCommandRunner]] = [:]
    private let sudoSessions = SudoSessionCache()
    private var commandMetricsRecorder = CommandMetricsRecorder(maxEntries: 200)

    // MARK: - Sudo Password Caching

    func getCachedSudoPassword(for server: HostConfig) async -> String? {
        await sudoSessions.cachedPassword(for: SSHServerID(server))
    }

    /// Forgets what is known about the server's sudo password, after it was changed or with the server. The tickets
    /// it gave the open shells end as well, as soon as no command relies on them: sudo would go on without a password,
    /// and the next one typed would be neither checked nor kept.
    func clearCachedSudoPassword(for server: HostConfig) async {
        let id = SSHServerID(server)
        let runners = (shellRunners[id] ?? [:]).values
        await sudoSessions.credentialsChanged(for: id)
        for runner in runners {
            Task {
                await sudoSessions.waitUntilTicketsAreUnused(on: id)
                await runner.endSudoTicket()
            }
        }
    }

    /// Whether sudo rejected this password, on this connection or an earlier one.
    func sudoRejected(_ password: String, for server: HostConfig) async -> Bool {
        await sudoSessions.wasRejected(password, for: SSHServerID(server))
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
                for: server, label: "shell.\(channel.metricLabel)",
                started: started,
                output: output,
                error: nil,
                fallbackUsed: false
            )
            return output
        } catch {
            if let authError = authFailureError(for: server) {
                recordCommandMetric(
                    for: server, label: "shell.\(channel.metricLabel)",
                    started: started,
                    output: nil,
                    error: authError,
                    fallbackUsed: false
                )
                throw authError
            }
            if SSHRuntimePolicy.shouldFallback(for: error, command: rawCommand, readOnly: readOnly) {
                await resetRunner(runner, for: server, channel: channel)
                let connection = try await resolveConnection(for: server)
                do {
                    // Without the shell runner the account's own login shell reads the command.
                    let output = try await runDirectCommand(
                        LoginShellPolicy.portableScript(rawCommand), using: connection, timeout: timeout)
                    recordCommandMetric(
                        for: server, label: "shell.\(channel.metricLabel)",
                        started: started,
                        output: output,
                        error: nil,
                        fallbackUsed: true
                    )
                    return output
                } catch {
                    recordCommandMetric(
                        for: server, label: "shell.\(channel.metricLabel)",
                        started: started,
                        output: nil,
                        error: error,
                        fallbackUsed: true
                    )
                    throw error
                }
            }
            if SSHRuntimePolicy.shouldResetRunner(for: error) {
                await resetRunner(runner, for: server, channel: channel)
            }
            recordCommandMetric(
                for: server, label: "shell.\(channel.metricLabel)",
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
        try await execute(on: server, plan: plan, sudoPassword: sudoPassword, passwordIsTyped: false)
    }

    /// `passwordIsTyped`: the user has just entered the password, so it is tried even when sudo rejected it before.
    func execute(
        on server: HostConfig,
        plan: RemoteCommandPlan,
        sudoPassword: String?,
        passwordIsTyped: Bool
    ) async throws -> String {
        if plan.privilege == .sudo {
            let id = SSHServerID(server)
            await sudoSessions.beginTicketUse(on: id)
            let result: Result<String, any Error>
            do {
                let session = sudoSession(for: server)
                if let sudoPassword {
                    try await sudoSessions.prime(
                        session, password: sudoPassword, typed: passwordIsTyped, for: id, channel: plan.sudoChannel)
                }
                result = .success(
                    try await session.run(
                        rawCommand: plan.rawCommand,
                        timeout: plan.timeout,
                        transport: plan.transport
                    ))
            } catch {
                result = .failure(error)
            }
            await sudoSessions.endTicketUse(on: id)
            return try result.get()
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
                for: server, label: "direct",
                started: started,
                output: output,
                error: nil,
                fallbackUsed: false
            )
            return output
        } catch {
            recordCommandMetric(
                for: server, label: "direct",
                started: started,
                output: nil,
                error: error,
                fallbackUsed: false
            )
            throw error
        }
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
                await resetRunner(runner, for: server, channel: channel)
                return try await runWithStatusFallback(
                    on: server,
                    rawCommand: rawCommand,
                    timeout: timeout
                )
            }
            if SSHRuntimePolicy.shouldResetRunner(for: error) {
                await resetRunner(runner, for: server, channel: channel)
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
        passwordIsTyped: Bool,
        channel: CommandChannel = .ops
    ) async throws {
        try await sudoSessions.prime(
            sudoSession(for: server), password: password, typed: passwordIsTyped, for: SSHServerID(server),
            channel: channel)
    }

    func disconnect(server: HostConfig) async {
        let id = SSHServerID(server)
        let connection = connections.removeValue(forKey: id)
        authTrackers.removeValue(forKey: id)

        await sudoSessions.connectionEnded(for: id)
        await closeRunners(for: id)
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
        for server: HostConfig, label: String,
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
                serverID: server.id, label: label,
                duration: Date().timeIntervalSince(started),
                outputBytes: output?.utf8.count ?? 0,
                timedOut: timedOut,
                fallbackUsed: fallbackUsed,
                timestamp: Date()
            )
        )
    }


    func performConnect(
        to server: HostConfig,
        group: MultiThreadedEventLoopGroup,
        authTracker: AuthAttemptTracker?
    ) async throws -> Channel {
        // This server's lines only: another server's connect keeps its own (D74).
        let diagnostics = SSHDiagnosticLog.shared.begin(for: server)
        diagnostics.log("performConnect: \(server.hostname):\(server.port) auth=\(server.authMethod.diagnosticDescription)")
        let authAttempts = SSHAuthPromiseBox()
        let timing = SSHConnectTimingRecorder.makeIfRequested()
        // Stops the auth timeout during host-key checks (the trust prompt); cancels a pending one on exit (D74).
        let authPause = SSHTimeoutPause()
        defer { authPause.finish() }
        let userRejected = HostKeyHoldCheck.userRejected  // the calling gate's, for a trust prompt (D40)
        // A server with several host keys presents the first type the client lists: ask for the trusted one first,
        // or a key added beside it would look like a changed one.
        let savedKeyType = await KnownHostsStore.shared.savedKeyType(
            host: server.hostname, port: server.port, username: server.username)

        // Off the event loop and off this actor: decrypting a key can take seconds, and every connection would
        // wait for it. Once for the connect, not once for each address NIO tries.
        let signIn: SSHSignInOffers
        do {
            signIn = try await Task.detached(priority: .userInitiated) {
                try SSHAuthenticationCoordinator.loadOffers(for: server, diagnostics: diagnostics)
            }.value
        } catch {
            diagnostics.log("performConnect: credentials not ready: \(error)")
            throw SSHConnectionErrorMapper.map(error, server: server, authTracker: authTracker)
        }
        try Task.checkCancellation()
        try HostKeyHoldCheck.verify()  // a hold can have been set meanwhile
        let trust = KnownHostsTrustAdapter(mayPrompt: HostKeyTrustMode.mayPrompt)

        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(30))
            // TCP-level keepalive: tells the OS to probe and detect dead connections.
            // The core poll prevents NAT timeouts; SO_KEEPALIVE ensures OS-level detection.
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelInitializer { channel in
                let authDelegate = signIn.makeDelegate(tracker: authTracker, diagnostics: diagnostics)
                let serverAuth = HostKeyVerifier(server: server, trust: trust, timing: timing, userRejected: userRejected, pause: authPause, diagnostics: diagnostics)
                var configuration = SSHClientConfiguration(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)
                configuration.preferredHostKeyAlgorithms = savedKeyType.map { [$0] } ?? []
                let handler = NIOSSHHandler(
                    role: .client(configuration),
                    allocator: channel.allocator,
                    // A client refuses channels that the server opens (RFC 4254, 6.1). Without this NIOSSH accepts
                    // each one, so a hostile server could open them until the app runs out of memory.
                    inboundChildChannelInitializer: { inbound, _ in
                        inbound.eventLoop.makeFailedFuture(
                            SSHError.connectionFailed("Nodex accepts no channel from the server."))
                    }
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
            timing?.markStart(.tcp)
            channel = try await bootstrap.connect(host: server.hostname, port: server.port).get()
            timing?.markEnd(.tcp, andStart: .auth)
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
            timing?.markEnd(.auth)
            diagnostics.log("performConnect: SSH auth SUCCEEDED")
        } catch {
            diagnostics.log("performConnect: SSH auth FAILED — \(error)")
            try? await channel.close()
            throw SSHConnectionErrorMapper.map(error, server: server, authTracker: authTracker)
        }

        timing?.emit(to: diagnostics)
        return channel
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

import CryptoKit
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import os.log
@preconcurrency import NIOSSH

private let sshLog = Logger.ssh

/// Thread-safe collector for SSH diagnostic messages during connection attempts.
/// Captured messages are included in error output so the user can see exactly where auth failed.
final class SSHDiagnosticLog: @unchecked Sendable {
    static let shared = SSHDiagnosticLog()
    private static let maxMessages = 1000
    private var messages: [String] = []
    private let lock = NSLock()

    func reset() {
        lock.lock()
        messages.removeAll()
        lock.unlock()
    }

    func log(_ msg: String) {
        let redacted = redactedSSHLogMessage(msg)
        lock.lock()
        messages.append(redacted)
        if messages.count > Self.maxMessages {
            messages.removeFirst(messages.count - Self.maxMessages)
        }
        lock.unlock()
        sshLog.info("\(redacted, privacy: .public)")
    }

    func dump() -> String {
        lock.lock()
        let result = messages.joined(separator: "\n")
        lock.unlock()
        return result
    }
}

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
        NIOSSHDiagnostics.shared.setCallback { msg in
            SSHDiagnosticLog.shared.log("[NIOSSH] \(msg)")
        }
    }
    // iOS requires single-threaded NIO — multi-threading causes scheduler issues.
    private let sharedEventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private struct ServerID: Hashable {
        let host: String
        let port: Int
        let username: String

        init(_ config: HostConfig) {
            host = config.hostname
            port = config.port
            username = config.username
        }
    }

    private class ActiveConnection {
        let hostConfig: HostConfig
        let group: MultiThreadedEventLoopGroup
        var channel: Channel?
        var connectionTask: Task<Channel, Error>?
        let authTracker: AuthAttemptTracker?

        init(
            hostConfig: HostConfig,
            authTracker: AuthAttemptTracker?,
            group: MultiThreadedEventLoopGroup
        ) {
            self.hostConfig = hostConfig
            self.group = group
            self.authTracker = authTracker
        }

        func close() async {
            connectionTask?.cancel()
            channel?.close(promise: nil)
            channel = nil
        }
        
        deinit {
            connectionTask?.cancel()
        }
    }

    private var connections: [ServerID: ActiveConnection] = [:]
    private var authTrackers: [ServerID: AuthAttemptTracker] = [:]
    private var shellRunners: [ServerID: [CommandChannel: PTYCommandRunner]] = [:]
    private var sessionSudoPasswords: [ServerID: String] = [:]  // Session-cached sudo passwords

    // MARK: - Sudo Password Caching

    func cacheSudoPassword(for server: HostConfig, password: String) {
        let id = ServerID(server)
        sessionSudoPasswords[id] = password
    }

    func getCachedSudoPassword(for server: HostConfig) -> String? {
        let id = ServerID(server)
        return sessionSudoPasswords[id]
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
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    }
                default:
                    throw error
                }
            } catch {
                lastError = error
                throw error
            }
        }
        throw lastError ?? SSHError.commandFailed("Max retries exceeded")
    }

    func execute(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops
    ) async throws -> String {
        let runner = try await runner(for: server, channel: channel)
        do {
            return try await runner.run(command: rawCommand, timeout: timeout)
        } catch {
            if let authError = authFailureError(for: server) {
                throw authError
            }
            if shouldFallback(for: error) {
                await resetRunner(for: server, channel: channel)
                let connection = try await resolveConnection(for: server)
                return try await run(command: rawCommand, using: connection, timeout: timeout)
            }
            if shouldResetRunner(for: error) {
                await resetRunner(for: server, channel: channel)
            }
            throw error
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
        let connection = try await resolveConnection(for: server)
        return try await run(command: rawCommand, using: connection, timeout: timeout)
    }

    func executeDirectWithRetry(
        on server: HostConfig,
        rawCommand: String,
        maxRetries: Int = 1,
        timeout: TimeInterval = 10
    ) async throws -> String {
        var lastError: Error?
        for attempt in 0...maxRetries {
            do {
                return try await executeDirect(
                    on: server, rawCommand: rawCommand, timeout: timeout)
            } catch let error as SSHError {
                lastError = error
                switch error {
                case .authenticationFailed, .parseError:
                    throw error
                default:
                    await disconnect(server: server)
                    if attempt < maxRetries {
                        continue
                    }
                    throw error
                }
            } catch {
                lastError = error
                await disconnect(server: server)
                if attempt < maxRetries {
                    continue
                }
                throw error
            }
        }
        throw lastError ?? SSHError.commandFailed("Max retries exceeded")
    }

    func executeWithStatus(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops,
        input: String? = nil
    ) async throws -> PTYCommandResult {
        let runner = try await runner(for: server, channel: channel)
        do {
            let result = try await runner.runWithStatus(
                command: rawCommand, timeout: timeout, input: input)
            if result.exitCode != -1 || !(input?.isEmpty ?? true) {
                return result
            }
            return try await runWithStatusFallback(
                on: server,
                rawCommand: rawCommand,
                timeout: timeout
            )
        } catch {
            if let authError = authFailureError(for: server) {
                throw authError
            }
            if input?.isEmpty ?? true, shouldFallback(for: error) {
                await resetRunner(for: server, channel: channel)
                return try await runWithStatusFallback(
                    on: server,
                    rawCommand: rawCommand,
                    timeout: timeout
                )
            }
            if shouldResetRunner(for: error) {
                await resetRunner(for: server, channel: channel)
            }
            throw error
        }
    }

    func executeWithSudo(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        channel: CommandChannel = .ops
    ) async throws -> String {
        if server.username.lowercased() == "root" {
            return try await execute(
                on: server, rawCommand: rawCommand, timeout: timeout, channel: channel)
        }
        return try await execute(
            on: server,
            rawCommand: sudoWrapped(rawCommand),
            timeout: timeout,
            channel: channel
        )
    }

    func primeSudoTicket(
        on server: HostConfig,
        password: String,
        channel: CommandChannel = .ops
    ) async throws {
        if server.username.lowercased() == "root" {
            return
        }
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        // Reverting optimization: "Optimistic" sudo -S -v caused auth failures.
        // Restoring the "Check First" pattern which is more robust.

        let check = try await executeWithStatus(
            on: server,
            rawCommand: "sudo -n true",
            timeout: 5,
            channel: channel
        )
        if check.exitCode == 0 {
            return  // Ticket is valid, no need to re-auth
        }

        let lower = check.output.lowercased()
        if lower.contains("command not found") || lower.contains("sudo: not found") {
            throw SSHError.commandFailed("sudo is not available on this host.")
        }

        let result = try await executeWithStatus(
            on: server,
            rawCommand: "sudo -S -p '' -v",
            timeout: 10,
            channel: channel,
            input: trimmed
        )
        guard result.exitCode == 0 else {
            throw SSHError.commandFailed("sudo -v failed: \(result.output)")
        }
        // ... (rest of function)
    }

    func disconnect(server: HostConfig) async {
        let id = ServerID(server)
        if let runners = shellRunners.removeValue(forKey: id) {
            for runner in runners.values {
                Task { await runner.close() }
            }
        }
        authTrackers.removeValue(forKey: id)
        sessionSudoPasswords.removeValue(forKey: id)  // Clear cached sudo password
        if let connection = connections.removeValue(forKey: id) {
            await connection.close()
        }
    }

    // MARK: - Connection Management

    private func resolveConnection(for server: HostConfig) async throws -> ActiveConnection {
        let id = ServerID(server)
        let connection: ActiveConnection

        if let existing = connections[id] {
            connection = existing
        } else {
            let tracker = Self.makeAuthTracker(for: server)
            connection = ActiveConnection(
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
        if let task = connection.connectionTask {
            do {
                let _ = try await task.value
                return connection
            } catch {
                // If previous attempt failed, clear task and retry below
                connection.connectionTask = nil
            }
        }

        // Start new connection task
        let task = Task<Channel, Error> {
            return try await performConnect(
                to: server,
                group: connection.group,
                authTracker: connection.authTracker
            )
        }

        connection.connectionTask = task

        do {
            let channel = try await task.value
            connection.channel = channel
            connection.connectionTask = nil
            return connection
        } catch {
            connection.connectionTask = nil
            connections.removeValue(forKey: id)
            await connection.close()
            throw error
        }
    }

    private func runner(for server: HostConfig, channel: CommandChannel) async throws
        -> PTYCommandRunner
    {
        let id = ServerID(server)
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
        let id = ServerID(server)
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

    private func sudoWrapped(_ command: String) -> String {
        let escaped = command.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "sudo -n sh -c '\(escaped)'"
    }

    private func performConnect(
        to server: HostConfig,
        group: MultiThreadedEventLoopGroup,
        authTracker: AuthAttemptTracker?
    ) async throws -> Channel {
        SSHDiagnosticLog.shared.reset()
        SSHDiagnosticLog.shared.log("performConnect: \(server.username)@\(server.hostname):\(server.port) auth=\(server.authMethod.diagnosticDescription)")
        let authBox = SSHAuthPromiseBox()

        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(30))
            // TCP-level keepalive: tells the OS to probe and detect dead connections.
            // The app's 60s heartbeat prevents NAT timeouts; SO_KEEPALIVE ensures OS-level detection.
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelInitializer { channel in
                let authDelegate: NIOSSHClientUserAuthenticationDelegate
                do {
                    authDelegate = try Self.createAuthDelegate(for: server, tracker: authTracker)
                    SSHDiagnosticLog.shared.log("performConnect: authDelegate created OK — \(type(of: authDelegate))")
                } catch {
                    SSHDiagnosticLog.shared.log("performConnect: createAuthDelegate FAILED — \(error)")
                    return channel.eventLoop.makeFailedFuture(error)
                }

                let serverAuth = HostKeyVerificationDelegate(server: server)
                let handler = NIOSSHHandler(
                    role: .client(
                        .init(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil
                )

                let authPromise = channel.eventLoop.makePromise(of: Void.self)
                authBox.promise = authPromise
                let authHandler = SSHAuthCompletionHandler(promise: authPromise)

                do {
                    try channel.pipeline.syncOperations.addHandler(handler)
                    try channel.pipeline.syncOperations.addHandler(authHandler)
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }

        let channel: Channel
        do {
            SSHDiagnosticLog.shared.log("performConnect: TCP connecting...")
            channel = try await bootstrap.connect(host: server.hostname, port: server.port).get()
            SSHDiagnosticLog.shared.log("performConnect: TCP connected, waiting for SSH auth...")
        } catch {
            SSHDiagnosticLog.shared.log("performConnect: TCP connect FAILED — \(error)")
            throw Self.mapConnectionError(error, server: server, authTracker: authTracker)
        }

        if let authPromise = authBox.promise {
            do {
                try await withSSHTimeout(seconds: 30) {
                    try await authPromise.futureResult.get()
                }
                SSHDiagnosticLog.shared.log("performConnect: SSH auth SUCCEEDED")
            } catch {
                SSHDiagnosticLog.shared.log("performConnect: SSH auth FAILED — \(error)")
                try? await channel.close()
                throw Self.mapConnectionError(error, server: server, authTracker: authTracker)
            }
        }

        return channel
    }

    private func openShellSession(for host: HostConfig) async throws -> PTYShellSession {
        let connection = try await resolveConnection(for: host)
        return try await openShellSession(using: connection, host: host)
    }

    private func openShellSession(using connection: ActiveConnection, host: HostConfig) async throws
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

    // MARK: - Command Execution

    private func run(command: String, using connection: ActiveConnection, timeout: TimeInterval)
        async throws -> String
    {
        guard let channel = connection.channel, channel.isActive else {
            throw SSHError.connectionFailed("Connection lost")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let promise = channel.eventLoop.makePromise(of: String.self)
            let completionGate = PromiseCompletionGate()
            let childBox = NIOLockedValueBox<Channel?>(nil)

            // Timeout handling
            let timeoutTask = channel.eventLoop.scheduleTask(in: .seconds(Int64(timeout))) {
                if completionGate.tryComplete() {
                    promise.fail(SSHError.timeout)
                    if let child = childBox.withLockedValue({ $0 }) {
                        child.close(promise: nil)
                    }
                }
            }

            promise.futureResult.whenComplete { result in
                timeoutTask.cancel()
                switch result {
                case .success(let output):
                    continuation.resume(returning: output)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }

            channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
                let childPromise = channel.eventLoop.makePromise(of: Channel.self)
                sshHandler.createChannel(childPromise, channelType: .session) {
                    childChannel, channelType in
                    guard case .session = channelType else {
                        return childChannel.eventLoop.makeFailedFuture(
                            SSHError.commandFailed("Invalid channel type"))
                    }
                    do {
                        try childChannel.pipeline.syncOperations.addHandlers(
                            SSHSessionCommandHandler(
                                command: command,
                                resultPromise: promise,
                                completionGate: completionGate
                            ),
                            SSHSessionErrorHandler(
                                resultPromise: promise,
                                completionGate: completionGate
                            )
                        )
                        return childChannel.eventLoop.makeSucceededVoidFuture()
                    } catch {
                        return childChannel.eventLoop.makeFailedFuture(error)
                    }
                }
                return childPromise.futureResult.map { child in
                    childBox.withLockedValue { $0 = child }
                    return child
                }
            }.whenFailure { error in
                if completionGate.tryComplete() {
                    promise.fail(error)
                }
            }
        }
    }

    private func runWithStatusFallback(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval
    ) async throws -> PTYCommandResult {
        let marker = "__NODEX_STATUS__\(UUID().uuidString)__"
        let wrapped = "\(rawCommand); printf '\\n\(marker)%d\\n' \"$?\""
        let connection = try await resolveConnection(for: server)
        let output = try await run(command: wrapped, using: connection, timeout: timeout)
        if let range = output.range(of: marker, options: .backwards) {
            let after = output[range.upperBound...]
            if let newlineIndex = after.firstIndex(of: "\n") {
                let statusRaw = String(after[..<newlineIndex])
                let status = Int(statusRaw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
                let trimmedOutput = String(output[..<range.lowerBound])
                return PTYCommandResult(output: trimmedOutput, exitCode: status)
            }
        }
        return PTYCommandResult(output: output, exitCode: -1)
    }

    private func shouldFallback(for error: Error) -> Bool {
        guard let sshError = error as? SSHError else { return false }
        switch sshError {
        case .connectionFailed(let message):
            return message.localizedCaseInsensitiveContains("shell session closed")
        case .commandFailed(let message):
            let lower = message.lowercased()
            return lower.contains("exit -1") || lower.contains("__nodex")
                || lower.contains("printf")
        case .authenticationFailed:
            return false
        case .timeout:
            return true
        default:
            return false
        }
    }

    private func shouldResetRunner(for error: Error) -> Bool {
        guard let sshError = error as? SSHError else { return false }
        switch sshError {
        case .timeout:
            return true
        case .connectionFailed:
            return true
        case .commandFailed(let message):
            let lower = message.lowercased()
            return lower.contains("exit -1") || lower.contains("__nodex")
                || lower.contains("shell session closed")
        default:
            return false
        }
    }

    private func authFailureError(for server: HostConfig) -> SSHError? {
        let id = ServerID(server)
        guard let tracker = authTrackers[id],
            let reason = tracker.failureReason
        else {
            return nil
        }
        return .authenticationFailed(Self.authFailureMessage(for: tracker, reason: reason))
    }

    private static func mapConnectionError(
        _ error: Error,
        server: HostConfig,
        authTracker: AuthAttemptTracker?
    ) -> SSHError {
        let diagLog = SSHDiagnosticLog.shared.dump()
        if let reason = authTracker?.failureReason {
            let msg = authFailureMessage(for: authTracker, reason: reason)
            return .authenticationFailed("\(msg)\n\n--- SSH Log ---\n\(diagLog)")
        }
        let diag = SSHDiagnostic.from(error)
        let detail = diag.detail.isEmpty ? diag.summary : diag.detail
        let message = "\(diag.title): \(detail) — \(diag.suggestion)"
        if diag.title.lowercased().contains("auth") {
            return .authenticationFailed("\(message)\n\n--- SSH Log ---\n\(diagLog)")
        }
        return .connectionFailed("\(message)\n\n--- SSH Log ---\n\(diagLog)")
    }

    private static func makeAuthTracker(for server: HostConfig) -> AuthAttemptTracker? {
        let kind: AuthOfferKind
        switch server.authMethod {
        case .password:
            kind = .password
        case .keyFile, .keyData:
            kind = .key
        case .none:
            return nil
        }
        return AuthAttemptTracker(offerKind: kind)
    }

    private static func authFailureMessage(
        for tracker: AuthAttemptTracker?,
        reason: AuthFailureReason
    ) -> String {
        let offer = tracker?.offerKind ?? .password
        switch (offer, reason) {
        case (.password, .unsupportedMethod):
            return "Password authentication is not allowed by this server."
        case (.key, .unsupportedMethod):
            return "Key authentication is not allowed by this server."
        case (.password, .badCredentials):
            return "Wrong username or password."
        case (.key, .badCredentials):
            return "Wrong username or private key."
        case (.none, _):
            return "Authentication failed."
        }
    }

    // MARK: - Auth Helpers

    private static func createAuthDelegate(
        for host: HostConfig,
        tracker: AuthAttemptTracker?
    ) throws -> NIOSSHClientUserAuthenticationDelegate {
        SSHDiagnosticLog.shared.log("createAuthDelegate: username=\(host.username) authMethod=\(host.authMethod.diagnosticDescription)")
        switch host.authMethod {
        case .password(let id):
            guard let pwdData = KeychainHelper.read(id: id),
                let pwd = String(data: pwdData, encoding: .utf8)
            else {
                throw SSHError.connectionFailed("Password not found in Keychain")
            }
            return SSHAuthDelegate(
                offer: NIOSSHUserAuthenticationOffer(
                    username: host.username,
                    serviceName: "ssh-connection",
                    offer: .password(.init(password: pwd))
                ),
                tracker: tracker
            )
        case .keyFile(let path):
            SSHDiagnosticLog.shared.log("createAuthDelegate: loading key file")
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let passphrase = KeychainHelper.readString(id: KeychainID.authPassphrase(for: host.id))
            return try delegateForKeyData(
                data,
                username: host.username,
                passphrase: passphrase,
                tracker: tracker
            )
        case .keyData(let id):
            guard let keyData = KeychainHelper.read(id: id) else {
                SSHDiagnosticLog.shared.log("createAuthDelegate: keychain read FAILED")
                throw SSHError.connectionFailed("SSH Key not found in Keychain")
            }
            let passphrase = KeychainHelper.readString(id: KeychainID.passphraseCompanion(for: id))
            SSHDiagnosticLog.shared.log("createAuthDelegate: keychain read OK, keyData=\(keyData.count) bytes")
            return try delegateForKeyData(keyData, username: host.username, passphrase: passphrase, tracker: tracker)
        case .none:
            throw SSHError.connectionFailed("No authentication configured")
        }
    }

    private static func delegateForKeyData(
        _ data: Data,
        username: String,
        passphrase: String?,
        tracker: AuthAttemptTracker?
    ) throws -> NIOSSHClientUserAuthenticationDelegate {
        SSHDiagnosticLog.shared.log("delegateForKeyData: parsing \(data.count) bytes for user=\(username)")
        let keys: [NIOSSHPrivateKey]
        do {
            keys = try OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: normalizedPassphrase(passphrase))
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
            throw SSHError.connectionFailed(
                "This private key is encrypted. Enter its passphrase and try again.")
        } catch {
            SSHDiagnosticLog.shared.log("delegateForKeyData: parse FAILED — \(error)")
            throw SSHError.connectionFailed(
                "Could not parse SSH key: \(error.localizedDescription)")
        }
        SSHDiagnosticLog.shared.log("delegateForKeyData: parsed \(keys.count) key variant(s)")
        guard !keys.isEmpty else {
            throw SSHError.connectionFailed("No valid SSH key found in the imported file.")
        }
        // Log key fingerprint so user can verify it matches authorized_keys on the server.
        if let sshRsaKey = keys.last {
            // Use the ssh-rsa (SHA1) variant — same format as `ssh-keygen -l -E sha256`
            let fp = sshPublicKeyFingerprint(sshRsaKey)
            SSHDiagnosticLog.shared.log("delegateForKeyData: public key fingerprint = \(fp)")
        }
        let offers = keys.map { key in
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "ssh-connection",
                offer: .privateKey(.init(privateKey: key))
            )
        }
        return SSHMultiOfferAuthDelegate(offers: offers, tracker: tracker)
    }
}

// MARK: - Private Helpers

/// Returns a SHA256 fingerprint string matching `ssh-keygen -l -E sha256` output.
private func sshPublicKeyFingerprint(_ privateKey: NIOSSHPrivateKey) -> String {
    let line = String(openSSHPublicKey: privateKey.publicKey)
    let parts = line.split(separator: " ", maxSplits: 1)
    guard parts.count >= 2,
          let keyBytes = Data(base64Encoded: String(parts[1])) else { return "(error)" }
    let digest = SHA256.hash(data: keyBytes)
    let b64 = Data(digest).base64EncodedString()
    return normalizeSSHFingerprint("SHA256:\(b64)")
}

private func normalizedPassphrase(_ passphrase: String?) -> String? {
    guard let passphrase else { return nil }
    let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

func validatePrivateKeyData(_ data: Data, passphrase: String? = nil) throws {
    _ = try parsePrivateKey(from: data, passphrase: passphrase)
}

private func parsePrivateKey(from data: Data, passphrase: String? = nil) throws -> NIOSSHPrivateKey {
    do {
        return try OpenSSHPrivateKeyParser.parse(data, passphrase: normalizedPassphrase(passphrase))
    } catch OpenSSHKeyParserError.invalidFormat {
        // Fall back to traditional PEM parsing below.
    } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
        throw SSHError.connectionFailed(
            "This private key is encrypted. Enter its passphrase and try again."
        )
    } catch {
        throw SSHError.connectionFailed(error.localizedDescription)
    }

    guard let pem = String(data: data, encoding: .utf8) else {
        throw SSHError.connectionFailed("SSH key must be UTF-8 text data.")
    }
    return try parsePrivateKey(from: pem)
}

private func parsePrivateKey(from pem: String) throws -> NIOSSHPrivateKey {
    if let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p256Key: key)
    }
    if let key = try? P384.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p384Key: key)
    }
    if let key = try? P521.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p521Key: key)
    }
    throw SSHError.connectionFailed(
        "Unsupported private key format. Supported: OpenSSH Ed25519/RSA/ECDSA and unencrypted ECDSA PEM."
    )
}

// MARK: - Delegates & Handlers (Private to File)

private enum AuthOfferKind {
    case password
    case key
    case none
}

private enum AuthFailureReason {
    case badCredentials
    case unsupportedMethod
}

private final class AuthAttemptTracker: @unchecked Sendable {
    let offerKind: AuthOfferKind
    private let failureBox = NIOLockedValueBox<AuthFailureReason?>(nil)

    init(offerKind: AuthOfferKind) {
        self.offerKind = offerKind
    }

    var failureReason: AuthFailureReason? {
        failureBox.withLockedValue { $0 }
    }

    func markFailure(_ reason: AuthFailureReason) {
        failureBox.withLockedValue { value in
            if value == nil {
                value = reason
            }
        }
    }
}

private final class HostKeyVerificationDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let server: HostConfig

    init(server: HostConfig) {
        self.server = server
    }

    func validateHostKey(
        hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>
    ) {
        SSHDiagnosticLog.shared.log("HostKeyVerification: validateHostKey called")
        let host = server.hostname
        let port = server.port
        let username = server.username

        guard let info = HostKeyInfo(hostKey: hostKey) else {
            SSHDiagnosticLog.shared.log("HostKeyVerification: invalid host key")
            Self.complete(
                promise: validationCompletePromise,
                result: .failure(.connectionFailed("Invalid host key.")))
            return
        }

        Task { @MainActor in
            do {
                if let known = try KnownHostsStore.shared.fetch(
                    host: host, port: port, username: username)
                {
                    if known.fingerprint == info.fingerprint && known.keyType == info.keyType {
                        try KnownHostsStore.shared.markSeen(
                            host: host, port: port, username: username)
                        SSHDiagnosticLog.shared.log("HostKeyVerification: known host matched — succeeding")
                        Self.complete(promise: validationCompletePromise, result: .success(()))
                        return
                    }

                    let mismatch = HostKeyMismatchAlert(
                        id: UUID(),
                        host: host,
                        port: port,
                        username: username,
                        oldFingerprint: known.fingerprint,
                        newFingerprint: info.fingerprint,
                        keyType: info.keyType
                    )
                    HostKeyPromptCenter.shared.reportMismatch(mismatch)
                    let error = SSHError.hostKeyMismatch(
                        host: host,
                        oldFingerprint: known.fingerprint,
                        newFingerprint: info.fingerprint
                    )
                    Self.complete(promise: validationCompletePromise, result: .failure(error))
                    return
                }

                SSHDiagnosticLog.shared.log("HostKeyVerification: unknown host — requesting user trust")
                let prompt = HostKeyTrustPrompt(
                    id: UUID(),
                    host: host,
                    port: port,
                    username: username,
                    keyType: info.keyType,
                    fingerprint: info.fingerprint,
                    publicKey: info.publicKey
                )
                let trusted = await HostKeyPromptCenter.shared.requestTrust(prompt: prompt)
                if trusted {
                    try KnownHostsStore.shared.upsert(
                        host: host, port: port, username: username, info: info)
                    SSHDiagnosticLog.shared.log("HostKeyVerification: user TRUSTED host key — succeeding")
                    Self.complete(promise: validationCompletePromise, result: .success(()))
                } else {
                    SSHDiagnosticLog.shared.log("HostKeyVerification: user REJECTED host key")
                    let error = SSHError.hostKeyNotTrusted(host: host)
                    Self.complete(promise: validationCompletePromise, result: .failure(error))
                }
            } catch {
                SSHDiagnosticLog.shared.log("HostKeyVerification: error — \(error)")
                let failure =
                    (error as? SSHError) ?? SSHError.connectionFailed(error.localizedDescription)
                Self.complete(promise: validationCompletePromise, result: .failure(failure))
            }
        }
    }

    private static func complete(promise: EventLoopPromise<Void>, result: Result<Void, SSHError>) {
        SSHDiagnosticLog.shared.log("HostKeyVerification.complete: dispatching result=\(String(describing: result)) to event loop")
        promise.futureResult.eventLoop.execute {
            switch result {
            case .success:
                promise.succeed(())
            case .failure(let error):
                promise.fail(error)
            }
        }
    }
}

private final class SSHAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let offer: NIOSSHUserAuthenticationOffer
    private let tracker: AuthAttemptTracker?
    private var didOffer = false

    init(offer: NIOSSHUserAuthenticationOffer, tracker: AuthAttemptTracker?) {
        self.offer = offer
        self.tracker = tracker
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        SSHDiagnosticLog.shared.log("SSHAuthDelegate.nextAuth: didOffer=\(self.didOffer) available=\(availableMethods.rawValue)")
        nextChallengePromise.futureResult.eventLoop.execute {
            if self.didOffer {
                SSHDiagnosticLog.shared.log("SSHAuthDelegate.nextAuth: already offered, returning nil")
                self.tracker?.markFailure(.badCredentials)
                nextChallengePromise.succeed(nil)
                return
            }

            if !self.supports(availableMethods) {
                SSHDiagnosticLog.shared.log("SSHAuthDelegate.nextAuth: method not supported, returning nil")
                self.tracker?.markFailure(.unsupportedMethod)
                nextChallengePromise.succeed(nil)
                return
            }

            self.didOffer = true
            SSHDiagnosticLog.shared.log("SSHAuthDelegate.nextAuth: offering auth")
            nextChallengePromise.succeed(self.offer)
        }
    }

    private func supports(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> Bool {
        switch offer.offer {
        case .password:
            return methods.contains(.password)
        case .privateKey:
            return methods.contains(.publicKey)
        case .hostBased:
            return methods.contains(.hostBased)
        case .none:
            return true
        }
    }
}

private final class SSHMultiOfferAuthDelegate: NIOSSHClientUserAuthenticationDelegate,
    @unchecked Sendable
{
    private var remainingOffers: [NIOSSHUserAuthenticationOffer]
    private var hasOffered = false
    private let tracker: AuthAttemptTracker?

    init(offers: [NIOSSHUserAuthenticationOffer], tracker: AuthAttemptTracker?) {
        self.remainingOffers = offers
        self.tracker = tracker
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        SSHDiagnosticLog.shared.log("SSHMultiOfferDelegate.nextAuth: remaining=\(self.remainingOffers.count) available=\(availableMethods.rawValue)")
        nextChallengePromise.futureResult.eventLoop.execute {
            guard availableMethods.contains(.publicKey) else {
                SSHDiagnosticLog.shared.log("SSHMultiOfferDelegate.nextAuth: .publicKey NOT available, returning nil")
                self.tracker?.markFailure(.unsupportedMethod)
                nextChallengePromise.succeed(nil)
                return
            }
            guard !self.remainingOffers.isEmpty else {
                SSHDiagnosticLog.shared.log("SSHMultiOfferDelegate.nextAuth: no more offers, returning nil")
                self.tracker?.markFailure(.badCredentials)
                nextChallengePromise.succeed(nil)
                return
            }
            self.hasOffered = true
            let offer = self.remainingOffers.removeFirst()
            SSHDiagnosticLog.shared.log("SSHMultiOfferDelegate.nextAuth: offering key (remaining after=\(self.remainingOffers.count))")
            nextChallengePromise.succeed(offer)
        }
    }
}

private let maxOutputSize = 10 * 1024 * 1024  // 10 MB

private final class SSHSessionCommandHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let resultPromise: EventLoopPromise<String>
    private let completionGate: PromiseCompletionGate
    private var output = ""
    private var exitStatus: Int?

    init(
        command: String,
        resultPromise: EventLoopPromise<String>,
        completionGate: PromiseCompletionGate
    ) {
        self.command = command
        self.resultPromise = resultPromise
        self.completionGate = completionGate
    }

    func channelActive(context: ChannelHandlerContext) {
        let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(exec, promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        if case .byteBuffer(let buffer) = data.data {
            let str = String(buffer: buffer)
            if output.utf8.count < maxOutputSize {
                output += str
            }
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? SSHChannelRequestEvent.ExitStatus {
            exitStatus = event.exitStatus
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        guard completionGate.tryComplete() else { return }
        if let status = exitStatus {
            if status == 0 {
                resultPromise.succeed(output)
            } else {
                resultPromise.fail(SSHError.commandFailed("Exit \(status): \(output)"))
            }
        } else {
            resultPromise.fail(
                SSHError.connectionFailed("Session closed before receiving exit status"))
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        guard completionGate.tryComplete() else { return }
        if let sshError = error as? SSHError {
            resultPromise.fail(sshError)
        } else {
            resultPromise.fail(SSHError.connectionFailed(error.localizedDescription))
        }
        context.close(promise: nil)
    }
}

private final class SSHSessionErrorHandler: ChannelInboundHandler {
    typealias InboundIn = NIOAny
    private let promise: EventLoopPromise<String>
    private let completionGate: PromiseCompletionGate

    init(resultPromise: EventLoopPromise<String>, completionGate: PromiseCompletionGate) {
        self.promise = resultPromise
        self.completionGate = completionGate
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        guard completionGate.tryComplete() else { return }
        if let sshError = error as? SSHError {
            promise.fail(sshError)
        } else {
            promise.fail(SSHError.connectionFailed(error.localizedDescription))
        }
        context.close(promise: nil)
    }
}

final class PromiseCompletionGate: @unchecked Sendable {
    private let completed = NIOLockedValueBox(false)

    func tryComplete() -> Bool {
        completed.withLockedValue { value in
            if value {
                return false
            }
            value = true
            return true
        }
    }
}

private final class SSHSessionStreamHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private var completed = false

    init(command: String, continuation: AsyncThrowingStream<String, Error>.Continuation) {
        self.command = command
        self.continuation = continuation
    }

    func channelActive(context: ChannelHandlerContext) {
        let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(exec, promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        if case .byteBuffer(let buffer) = data.data {
            let str = String(buffer: buffer)
            continuation.yield(str)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !completed {
            completed = true
            continuation.finish()
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !completed {
            completed = true
            continuation.finish(throwing: error)
        }
        context.close(promise: nil)
    }
}

extension SSHClient {
    func executeStream(
        on server: HostConfig,
        command: String
    ) async throws -> AsyncThrowingStream<String, Error> {
        let connection = try await resolveConnection(for: server)
        guard let channel = connection.channel, channel.isActive else {
            throw SSHError.connectionFailed("No active connection")
        }

        return AsyncThrowingStream { continuation in
            let childBox = NIOLockedValueBox<Channel?>(nil)

            continuation.onTermination = { @Sendable _ in
                if let child = childBox.withLockedValue({ $0 }) {
                    child.eventLoop.execute {
                        child.close(promise: nil)
                    }
                }
            }

            channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
                let childPromise = channel.eventLoop.makePromise(of: Channel.self)
                sshHandler.createChannel(childPromise, channelType: .session) {
                    childChannel, channelType in
                    guard case .session = channelType else {
                        return childChannel.eventLoop.makeFailedFuture(
                            SSHError.commandFailed("Invalid channel type"))
                    }
                    do {
                        try childChannel.pipeline.syncOperations.addHandler(
                            SSHSessionStreamHandler(command: command, continuation: continuation)
                        )
                        return childChannel.eventLoop.makeSucceededVoidFuture()
                    } catch {
                        return childChannel.eventLoop.makeFailedFuture(error)
                    }
                }
                return childPromise.futureResult.map { child in
                    childBox.withLockedValue { $0 = child }
                    return child
                }
            }.whenFailure { error in
                continuation.finish(throwing: error)
            }
        }
    }
}

// MARK: - SSH Auth Completion Helpers

private final class SSHAuthPromiseBox: @unchecked Sendable {
    var promise: EventLoopPromise<Void>?
}

/// Listens for `UserAuthSuccessEvent` in the NIO pipeline and fulfils a promise when auth completes.
/// This lets `performConnect` wait until SSH authentication is fully done before returning the channel.
private final class SSHAuthCompletionHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = Any

    private let promise: EventLoopPromise<Void>
    private var completed = false

    init(promise: EventLoopPromise<Void>) {
        self.promise = promise
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        SSHDiagnosticLog.shared.log("SSHAuthCompletionHandler: event=\(String(describing: type(of: event)))")
        if event is UserAuthSuccessEvent {
            guard !completed else { return }
            completed = true
            SSHDiagnosticLog.shared.log("SSHAuthCompletionHandler: AUTH SUCCESS — fulfilling promise")
            promise.succeed(())
            _ = context.pipeline.syncOperations.removeHandler(self)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        SSHDiagnosticLog.shared.log("SSHAuthCompletionHandler: ERROR — \(error)")
        guard !completed else {
            context.fireErrorCaught(error)
            return
        }
        completed = true
        promise.fail(error)
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        SSHDiagnosticLog.shared.log("SSHAuthCompletionHandler: channelInactive (completed=\(self.completed))")
        guard !completed else {
            context.fireChannelInactive()
            return
        }
        completed = true
        promise.fail(SSHError.authenticationFailed("Authentication failed"))
        context.fireChannelInactive()
    }
}

private func withSSHTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            let delay = UInt64(max(seconds, 0) * 1_000_000_000)
            try await Task.sleep(nanoseconds: delay)
            throw SSHError.timeout
        }
        guard let result = try await group.next() else { throw SSHError.timeout }
        group.cancelAll()
        return result
    }
}

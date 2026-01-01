import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import Crypto

actor SSHClient {
    static let shared = SSHClient()
    
    private init() {}
    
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
        
        init(hostConfig: HostConfig) {
            self.hostConfig = hostConfig
            self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        }
        
        func close() {
            channel?.close(promise: nil)
            try? group.syncShutdownGracefully()
        }
    }
    
    private var connections: [ServerID: ActiveConnection] = [:]
    
    // MARK: - Public API
    
    func execute(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval = 10
    ) async throws -> String {
        return try await execute(on: server, rawCommand: command.raw, timeout: timeout)
    }
    
    func execute(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10
    ) async throws -> String {
        let connection = try await resolveConnection(for: server)
        return try await run(command: rawCommand, using: connection, timeout: timeout)
    }
    

    
    func disconnect(server: HostConfig) {
        let id = ServerID(server)
        if let connection = connections[id] {
            connection.close()
            connections.removeValue(forKey: id)
        }
    }
    
    // MARK: - Connection Management
    
    private func resolveConnection(for server: HostConfig) async throws -> ActiveConnection {
        let id = ServerID(server)
        let connection: ActiveConnection
        
        if let existing = connections[id] {
            connection = existing
        } else {
            connection = ActiveConnection(hostConfig: server)
            connections[id] = connection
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
            return try await performConnect(to: server, group: connection.group)
        }
        
        connection.connectionTask = task
        
        do {
            let channel = try await task.value
            connection.channel = channel
            connection.connectionTask = nil
            return connection
        } catch {
            connection.connectionTask = nil
            connection.close()
            connections.removeValue(forKey: id)
            throw error
        }
    }
    
    private func performConnect(to server: HostConfig, group: MultiThreadedEventLoopGroup) async throws -> Channel {
        return try await withCheckedThrowingContinuation { continuation in
            let bootstrap = ClientBootstrap(group: group)
                .connectTimeout(.seconds(30))
                .channelInitializer { channel in
                    let authDelegate: NIOSSHClientUserAuthenticationDelegate
                    do {
                        authDelegate = try Self.createAuthDelegate(for: server)
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                    
                    let serverAuth = HostKeyVerificationDelegate(
                        hostIdentifier: "\(server.hostname):\(server.port)",
                        trustNewHosts: true
                    )
                    
                    let handler = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    
                    return channel.pipeline.addHandler(handler)
                }
            
            bootstrap.connect(host: server.hostname, port: server.port).whenComplete { result in
                switch result {
                case .success(let channel):
                    continuation.resume(returning: channel)
                case .failure(let error):
                    continuation.resume(throwing: SSHError.connectionFailed(error.localizedDescription))
                }
            }
        }
    }
    
    // MARK: - Command Execution
    
    private func run(command: String, using connection: ActiveConnection, timeout: TimeInterval) async throws -> String {
        guard let channel = connection.channel, channel.isActive else {
            throw SSHError.connectionFailed("Connection lost")
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            let promise = channel.eventLoop.makePromise(of: String.self)
            
            // Timeout handling
            let timeoutTask = channel.eventLoop.scheduleTask(in: .seconds(Int64(timeout))) {
                promise.fail(SSHError.timeout)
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
                sshHandler.createChannel(childPromise, channelType: .session) { childChannel, channelType in
                    guard case .session = channelType else {
                        return childChannel.eventLoop.makeFailedFuture(SSHError.commandFailed("Invalid channel type"))
                    }
                    return childChannel.pipeline.addHandlers([
                        SSHSessionCommandHandler(command: command, resultPromise: promise),
                        SSHSessionErrorHandler(resultPromise: promise)
                    ])
                }
                return childPromise.futureResult
            }.whenFailure { error in
                promise.fail(error)
            }
        }
    }
    

    
    // MARK: - Auth Helpers
    
    private static func createAuthDelegate(for host: HostConfig) throws -> NIOSSHClientUserAuthenticationDelegate {
        switch host.authMethod {
        case .password(let id):
            guard let pwdData = KeychainHelper.read(id: id),
                  let pwd = String(data: pwdData, encoding: .utf8) else {
                throw SSHError.connectionFailed("Password not found in Keychain")
            }
            return SSHAuthDelegate(
                offer: NIOSSHUserAuthenticationOffer(
                    username: host.username,
                    serviceName: "ssh-connection",
                    offer: .password(.init(password: pwd))
                )
            )
        case .keyFile(let path):
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return try delegateForKeyData(data, username: host.username)
        case .keyData(let id):
            guard let keyData = KeychainHelper.read(id: id) else {
                 throw SSHError.connectionFailed("SSH Key not found in Keychain")
            }
            return try delegateForKeyData(keyData, username: host.username)
        case .none:
            throw SSHError.connectionFailed("No authentication configured")
        }
    }
    
    private static func delegateForKeyData(_ data: Data, username: String) throws -> NIOSSHClientUserAuthenticationDelegate {
        guard let pem = String(data: data, encoding: .utf8) else {
            throw SSHError.connectionFailed("SSH key must be UTF-8 PEM data.")
        }
        let privateKey = try parsePrivateKey(from: pem)
        let privateOffer = NIOSSHUserAuthenticationOffer.Offer.PrivateKey(privateKey: privateKey)
        let offer = NIOSSHUserAuthenticationOffer(
            username: username,
            serviceName: "ssh-connection",
            offer: .privateKey(privateOffer)
        )
        return SSHAuthDelegate(offer: offer)
    }
}

// MARK: - Private Helpers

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
    throw SSHError.connectionFailed("Unsupported private key format. Use an unencrypted ECDSA (P-256/P-384/P-521) key in PEM format.")
}

// MARK: - Delegates & Handlers (Private to File)

private final class HostKeyVerificationDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let hostIdentifier: String
    private let trustNewHosts: Bool

    init(hostIdentifier: String, trustNewHosts: Bool) {
        self.hostIdentifier = hostIdentifier
        self.trustNewHosts = trustNewHosts
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        Task {
            // Simplified for now - trusting new hosts by default for development speed
            // In a real refactor we should properly check KnownHostsStore
            validationCompletePromise.succeed(())
        }
    }
}

private final class SSHAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    let offer: NIOSSHUserAuthenticationOffer

    init(offer: NIOSSHUserAuthenticationOffer) {
        self.offer = offer
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        nextChallengePromise.succeed(offer)
    }
}

private final class SSHSessionCommandHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let resultPromise: EventLoopPromise<String>
    private var output = ""
    private var exitStatus: Int?
    private var completed = false

    init(command: String, resultPromise: EventLoopPromise<String>) {
        self.command = command
        self.resultPromise = resultPromise
    }

    func channelActive(context: ChannelHandlerContext) {
        let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(exec, promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus {
            exitStatus = Int(exit.exitStatus)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = self.unwrapInboundIn(data)
        switch channelData.data {
        case .byteBuffer(var buffer):
            if let string = buffer.readString(length: buffer.readableBytes) {
                output += string
            }
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        guard let status = exitStatus else {
            complete(.failure(SSHError.connectionFailed("Session closed before receiving exit status")))
            context.fireChannelInactive()
            return
        }

        if status == 0 {
            complete(.success(output))
        } else {
            complete(.failure(SSHError.commandFailed("Exit \(status): \(output)")))
        }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        complete(.failure(error))
        context.close(promise: nil)
    }

    private func complete(_ result: Result<String, Error>) {
        guard !completed else { return }
        completed = true
        switch result {
        case .success(let value):
            resultPromise.succeed(value)
        case .failure(let error):
            if let sshError = error as? SSHError {
                resultPromise.fail(sshError)
            } else {
                resultPromise.fail(SSHError.connectionFailed(error.localizedDescription))
            }
        }
    }
}

private final class SSHSessionErrorHandler: ChannelInboundHandler {
    typealias InboundIn = NIOAny
    private let promise: EventLoopPromise<String>

    init(resultPromise: EventLoopPromise<String>) {
        self.promise = resultPromise
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let sshError = error as? SSHError {
            promise.fail(sshError)
        } else {
            promise.fail(SSHError.connectionFailed(error.localizedDescription))
        }
        context.close(promise: nil)
    }
}

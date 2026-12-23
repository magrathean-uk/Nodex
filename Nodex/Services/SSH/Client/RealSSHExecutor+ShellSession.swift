import Foundation
import NodexCore
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

// The shell runner of each command channel, and the interactive shell sessions they open.
extension SSHClient {
    /// How long a server may take to answer the request for a shell. sshd answers it at once, without starting
    /// anything, so silence means that the connection is dead although its socket still looks open.
    private static let shellOpenTimeout: TimeInterval = 15

    func runner(for server: HostConfig, channel: CommandChannel) async throws -> PTYCommandRunner {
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

    /// Opens the .fast and .ops shells in parallel, so that the first poll has no cold-start delay. Only on a
    /// connection that is open: a server the user has just left is not dialled again for this.
    func prewarmChannels(for server: HostConfig) async {
        guard connections[SSHServerID(server)]?.channel?.isActive == true,
            let fast = try? await runner(for: server, channel: .fast),
            let ops = try? await runner(for: server, channel: .ops)
        else { return }
        async let fastReady: Void? = try? fast.prepare()
        async let opsReady: Void? = try? ops.prepare()
        _ = await (fastReady, opsReady)
    }

    /// Replaces the runner that lost a command. A caller whose runner was already replaced changes nothing, and
    /// other commands on the failed one finish before its shell closes.
    func resetRunner(_ failed: PTYCommandRunner, for server: HostConfig, channel: CommandChannel) async {
        let id = SSHServerID(server)
        guard shellRunners[id]?[channel] === failed else { return }
        shellRunners[id]?[channel] = nil
        if shellRunners[id]?.isEmpty == true { shellRunners[id] = nil }
        var retired: [PTYCommandRunner] = []
        for runner in retiredRunners[id] ?? [] where await !runner.isFinished { retired.append(runner) }
        retiredRunners[id] = retired + [failed]
        await failed.retire()
    }

    /// Closes every shell of a server, also the retired ones that still run a command. It has to come before the
    /// connection closes: a command cut off by Nodex is one with an unknown outcome, but when only the socket
    /// closes it reads as a server that went down after the command arrived (D48).
    func closeRunners(for id: SSHServerID) async {
        let runners = Array((shellRunners.removeValue(forKey: id) ?? [:]).values)
            + (retiredRunners.removeValue(forKey: id) ?? [])
        for runner in runners { await runner.close() }
    }

    /// The network round trip that the last core poll measured. Nothing else uses the .fast shell, so a slow
    /// container or log command is not mistaken for a slow network.
    func roundTrip(for server: HostConfig) async -> TimeInterval? {
        await shellRunners[SSHServerID(server)]?[.fast]?.lastRoundTrip
    }

    /// Takes a connection that does not answer out of the pool, so that the next command dials again instead of
    /// waiting on it.
    func dropUnanswering(_ connection: SSHActiveConnection, channel: Channel) async {
        let id = SSHServerID(connection.hostConfig)
        guard connections[id] === connection, connection.channel === channel else { return }
        connections.removeValue(forKey: id)
        authTrackers.removeValue(forKey: id)
        await closeRunners(for: id)
        channel.close(promise: nil)
    }

    func openShellSession(for host: HostConfig) async throws -> PTYShellSession {
        let connection = try await resolveConnection(for: host)
        return try await openShellSession(using: connection, host: host)
    }

    func openShellSession(using connection: SSHActiveConnection, host: HostConfig) async throws
        -> PTYShellSession
    {
        guard let rootChannel = connection.channel, rootChannel.isActive else {
            throw SSHError.connectionFailed("No active connection")
        }

        let outputBox = StreamContinuationBox<[UInt8]>()
        let outputStream = AsyncStream<[UInt8]> { streamContinuation in
            outputBox.continuation = streamContinuation
        }

        let opened: EventLoopFuture<Channel> = rootChannel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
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
            return childPromise.futureResult
        }

        do {
            let child = try await withSSHTimeout(seconds: Self.shellOpenTimeout, future: opened) {
                // Nobody waits any more: a shell that still opens is closed at once.
                opened.whenSuccess { $0.close(promise: nil) }
            }
            let faults = try? await rootChannel.pipeline.handler(type: SSHConnectionFaultHandler.self).get()
            return PTYShellSession(
                channel: child, output: outputStream, outputBox: outputBox,
                connectionFault: { faults?.hasFault ?? false })
        } catch {
            outputBox.finish()
            if let sshError = error as? SSHError, case .timeout = sshError {
                await dropUnanswering(connection, channel: rootChannel)
                // No command was written, so a read-only one may use the new connection.
                throw SSHError.connectionFailed("Not sent: the server did not open a shell in time; nothing ran.")
            }
            throw error
        }
    }
}

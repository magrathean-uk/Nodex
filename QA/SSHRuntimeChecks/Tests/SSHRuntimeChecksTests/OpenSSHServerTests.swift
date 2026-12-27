import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// Sign-in and commands against the system's own sshd, started for each case on a port of this Mac with throwaway keys.
/// It is the judge of the wire format: a test with our library on both sides would accept a mistake made twice.
@Suite(.serialized)
struct OpenSSHServerTests {
    /// The server takes one algorithm only, for its own key and for the user's, so a sign-in proves both directions.
    @Test(arguments: [2047, 2048, 3072, 4096, 8192], ["rsa-sha2-256", "rsa-sha2-512"])
    func rsaKeysOfBothSidesWork(bits: Int, algorithm: String) async throws {
        let recipe = GeneratedKey.Recipe.sshKeygen(["-t", "rsa", "-b", "\(bits)"])
        let user = try GeneratedKey.make(recipe)
        let server = try LocalSSHServer(
            hostKey: try GeneratedKey.make(recipe), user: user,
            options: ["HostKeyAlgorithms \(algorithm)", "PubkeyAcceptedAlgorithms \(algorithm)"])
        defer { server.stop() }
        #expect(try await server.run("echo signed-in", as: user) == "signed-in\n")
    }

    /// Several megabytes each way of a block cipher's counter, over new keys after every megabyte.
    @Test(arguments: [
        ("aes128-ctr", "hmac-sha2-256-etm@openssh.com"), ("aes128-ctr", "hmac-sha2-512-etm@openssh.com"),
        ("aes256-ctr", "hmac-sha2-256-etm@openssh.com"), ("aes256-ctr", "hmac-sha2-512-etm@openssh.com"),
        ("aes128-gcm@openssh.com", "hmac-sha2-256-etm@openssh.com"),
        ("aes256-gcm@openssh.com", "hmac-sha2-256-etm@openssh.com"),
    ])
    func ciphersCarryLargeAnswersAndCommands(cipher: String, mac: String) async throws {
        let user = try GeneratedKey.make(.sshKeygen(["-t", "ed25519"]))
        let server = try LocalSSHServer(
            hostKey: try GeneratedKey.make(.sshKeygen(["-t", "ed25519"])), user: user,
            options: ["Ciphers \(cipher)", "MACs \(mac)", "RekeyLimit 1M"])
        defer { server.stop() }
        let answer = try await server.run("yes 0123456789abcde | head -n 200000", as: user)
        #expect(answer == String(repeating: "0123456789abcde\n", count: 200_000))
        let text = String(repeating: "x", count: 30_000)
        #expect(try await server.run("printf %s \(text)", as: user) == text)
    }

    /// A host key that Nodex cannot check is not called a wrong one, and nobody is told to give up a good pin.
    @Test(arguments: [(1024, "short"), (8200, "long")])
    func hostKeyOfAnotherSizeNamesTheLimit(bits: Int, word: String) async throws {
        let user = try GeneratedKey.make(.sshKeygen(["-t", "ed25519"]))
        let server = try LocalSSHServer(
            hostKey: try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "\(bits)"])), user: user, options: [])
        defer { server.stop() }
        let failure = await #expect(throws: UnsupportedHostKeySize.self) { try await server.run("echo signed-in", as: user) }
        #expect(failure?.bytes == bits / 8)
        let shown = SSHConnectionErrorMapper.map(
            try #require(failure), server: HostConfig(authMethod: .keyData(keychainID: "none")), authTracker: nil)
        guard case .connectionFailed(let message) = shown else {
            Issue.record("\(shown)")
            return
        }
        #expect(message.contains("\(bits) bits") && message.contains("2048 to 8192 bits"), "\(message)")
        #expect(!message.contains("signature"), "\(message)")
        #expect(SSHDiagnostic.from(try #require(failure)).summary.contains(word))
    }

    /// The server has the last word on a key that is not the user's.
    @Test
    func anotherKeyIsRefused() async throws {
        let recipe = GeneratedKey.Recipe.sshKeygen(["-t", "rsa", "-b", "2048"])
        let user = try GeneratedKey.make(recipe)
        let server = try LocalSSHServer(hostKey: try GeneratedKey.make(recipe), user: user, options: [])
        defer { server.stop() }
        let other = try GeneratedKey.make(recipe)
        await #expect(throws: (any Error).self) { try await server.run("echo signed-in", as: other) }
        #expect(try await server.run("echo signed-in", as: user) == "signed-in\n")
    }
}

/// Keeps the first error of a connection and closes it, as the app's own handler does. Used on its event loop only.
private final class HandshakeFailure: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    private(set) var error: Error?

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if self.error == nil { self.error = error }
        context.close(promise: nil)
    }
}

private final class LocalSSHServer: @unchecked Sendable {
    private let directory: URL
    private let process = Process()
    private let port: Int

    init(hostKey: GeneratedKey, user: GeneratedKey, options: [String]) throws {
        RSAKeySupport.registerAlgorithms()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-sshd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The kernel names a free port; sshd takes it a moment later.
        let probe = try ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: "127.0.0.1", port: 0).wait()
        port = try #require(probe.localAddress?.port)
        try probe.close().wait()

        let hostKeyFile = directory.appendingPathComponent("host"), userFile = directory.appendingPathComponent("user")
        #expect(
            FileManager.default.createFile(
                atPath: hostKeyFile.path, contents: hostKey.privateKey, attributes: [.posixPermissions: 0o600]))
        try Data((user.publicKeyLine + "\n").utf8).write(to: userFile)
        let configuration = [
            "ListenAddress 127.0.0.1:\(port)", "HostKey \"\(hostKeyFile.path)\"", "AuthorizedKeysFile \"\(userFile.path)\"",
            "PidFile none", "UsePAM no", "StrictModes no", "PasswordAuthentication no", "KbdInteractiveAuthentication no",
        ] + options
        let file = directory.appendingPathComponent("config")
        try Data((configuration.joined(separator: "\n") + "\n").utf8).write(to: file)
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        process.arguments = ["-D", "-f", file.path, "-E", directory.appendingPathComponent("log").path]
        try process.run()
    }

    func stop() {
        // waitUntilExit() can miss the end of the process on a thread of the concurrency pool and wait for ever.
        process.terminate()
        for _ in 0..<500 where process.isRunning { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(at: directory)
    }

    func run(_ command: String, as user: GeneratedKey) async throws -> String {
        let id = "sshd-\(UUID().uuidString)"
        try AppCredentialStore.live.saveData(user.privateKey, id: id)
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        var account = HostConfig(authMethod: .keyData(keychainID: id))
        account.username = NSUserName()
        let host = account
        let handshake = HandshakeFailure()
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton).channelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                let configuration = SSHClientConfiguration(
                    userAuthDelegate: try SSHAuthenticationCoordinator.createDelegate(for: host, tracker: nil),
                    serverAuthDelegate: HostKeyAnswer(.accepts))
                try channel.pipeline.syncOperations.addHandler(
                    NIOSSHHandler(
                        role: .client(configuration), allocator: channel.allocator, inboundChildChannelInitializer: nil))
                try channel.pipeline.syncOperations.addHandler(handshake)
            }
        }
        var connection: Channel?
        for attempt in 0..<100 where connection == nil {
            do { connection = try await bootstrap.connect(host: "127.0.0.1", port: port).get() } catch {
                guard attempt < 99, process.isRunning else { throw error }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        let channel = try #require(connection)
        defer { channel.close(promise: nil) }
        let result = channel.eventLoop.makePromise(of: String.self)
        let gate = PromiseCompletionGate()
        // A refused sign-in closes the connection before there is a session to report it.
        channel.closeFuture.whenComplete { _ in if gate.tryComplete() { result.fail(handshake.error ?? ChannelError.eof) } }
        let limit = channel.eventLoop.scheduleTask(in: .seconds(60)) {
            if gate.tryComplete() { result.fail(SSHError.timeout) }
        }
        defer { limit.cancel() }
        channel.pipeline.handler(type: NIOSSHHandler.self).whenSuccess { handler in
            handler.createChannel(nil, channelType: .session) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(
                        SSHSessionCommandHandler(
                            command: command, resultPromise: result, completionGate: gate, child: StreamChildCloser()))
                }
            }
        }
        return try await result.futureResult.get()
    }
}

import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NodexCore
import os

// Minimal stand-ins for the app types the symlinked sources reference. No parsing or
// authentication logic lives here; that all comes from the app files.

enum SSHError: Error, Sendable {
    case notImplemented
    case connectionFailed(String)
    case commandFailed(String)
    case authenticationFailed(String)
    case parseError(String)
    case timeout
    case hostKeyMismatch(host: String, oldFingerprint: String, newFingerprint: String)
    case hostKeyNotTrusted(host: String)
    case hostKeyStoreFailed(String)
}

enum AuthMethod: Sendable {
    case password(keychainID: String)
    case keyFile(String)
    case keyData(keychainID: String)
    case none

    var diagnosticDescription: String { "stub" }
}

struct HostConfig: Sendable {
    var id = UUID()
    var hostname = "host.example"
    var port = 22
    var username = "tester"
    var authMethod: AuthMethod
}

extension Logger {
    static let ssh = Logger(subsystem: "NodexSSHRuntimeChecks", category: "ssh")
}

/// HostKeyVerifier.swift's collaborators: the trust adapter (HostKeyTrusting.swift needs the app's stores and
/// prompt presenter, so only its protocol is stood in for) and the gate's task-local hold.
struct HostKeyInfo: Equatable, Sendable {
    var keyType: String
    var fingerprint: String
    var publicKey: String
}

protocol HostKeyTrusting: Sendable {
    @MainActor
    func validate(host: String, port: Int, username: String, info: HostKeyInfo) async throws
}

struct KnownHostsTrustAdapter: HostKeyTrusting {
    @MainActor
    func validate(host: String, port: Int, username: String, info: HostKeyInfo) async throws {
        throw SSHError.notImplemented
    }
}

enum HostKeyHoldCheck {
    @TaskLocal static var userRejected: (@MainActor @Sendable (SSHError) -> Void)?
}

final class MemorySecureStore: SecureStoreAdapter, @unchecked Sendable {
    private let items = NIOLockedValueBox<[String: Data]>([:])
    func save(id: String, data: Data) throws { items.withLockedValue { $0[id] = data } }
    func read(id: String) -> Data? { items.withLockedValue { $0[id] } }
    func presence(id: String) -> SecureItemPresence { read(id: id) == nil ? .absent : .present }
    func delete(id: String) { _ = items.withLockedValue { $0.removeValue(forKey: id) } }
    func deleteAll() { items.withLockedValue { $0.removeAll() } }
}

/// What SSHDirectCommandRunner.swift returns for a command with a status.
struct PTYCommandResult {
    let output: String
    let exitCode: Int
}

/// SSHStreamSession.swift and SSHDirectCommandRunner.swift extend the transport actor; only its pool is stood in for.
actor SSHClient {
    func resolveConnection(for server: HostConfig) async throws -> SSHActiveConnection {
        throw SSHError.notImplemented
    }
    func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval) async throws -> String {
        throw SSHError.notImplemented
    }
    func dropUnanswering(_ connection: SSHActiveConnection, channel: Channel) {}
}

final class SSHActiveConnection: @unchecked Sendable {
    let channel: Channel? = nil
}

enum AppCredentialStore {
    static let live = CredentialStore(secureStore: MemorySecureStore())
}

enum BcryptKDF {
    /// The real KDF (Citadel's C bcrypt) is not in this package, so tests assert which round counts reach it.
    static let requestedRounds = NIOLockedValueBox<[UInt32]>([])

    static func deriveKey(password: Data, salt: Data, rounds: UInt32, length: Int) throws -> Data {
        requestedRounds.withLockedValue { $0.append(rounds) }
        throw OpenSSHKeyParserError.unsupportedCipher
    }
}

func redactedSSHLogMessage(_ message: String) -> String {
    RedactionLogic.redactedSSHLogMessage(message)
}

func normalizeSSHFingerprint(_ fingerprint: String) -> String {
    HostKeyTrustLogic.normalizeFingerprint(fingerprint)
}

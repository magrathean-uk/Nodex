import Foundation
import NodexCore

protocol HostKeyTrusting: Sendable {
    @MainActor
    func validate(host: String, port: Int, username: String, info: HostKeyInfo) async throws
}

protocol HostKeyTrustRecordPersisting: Sendable {
    @MainActor
    func snapshots(host: String, port: Int, username: String) throws -> [KnownHostRecordSnapshot]

    @MainActor
    func markSeen(host: String, port: Int, username: String) throws

    @MainActor
    func upsert(host: String, port: Int, username: String, info: HostKeyInfo) throws

    @MainActor
    func recordRejected(host: String, port: Int, username: String, info: HostKeyInfo) throws

    @MainActor
    func recordMismatch(
        host: String,
        port: Int,
        username: String,
        keyType: String,
        oldFingerprint: String,
        newFingerprint: String
    ) throws
}

protocol HostKeyPrompting: Sendable {
    @MainActor
    func requestTrust(prompt: HostKeyTrustPrompt) async -> HostKeyTrustAnswer

    @MainActor
    func reportMismatch(_ alert: HostKeyMismatchAlert)
}

struct SwiftDataHostKeyTrustRecordAdapter: HostKeyTrustRecordPersisting {
    @MainActor
    func snapshots(host: String, port: Int, username: String) throws -> [KnownHostRecordSnapshot] {
        try KnownHostsStore.shared.candidateSnapshots(host: host, port: port, username: username)
    }

    @MainActor
    func markSeen(host: String, port: Int, username: String) throws {
        try KnownHostsStore.shared.markSeen(host: host, port: port, username: username)
    }

    @MainActor
    func upsert(host: String, port: Int, username: String, info: HostKeyInfo) throws {
        try KnownHostsStore.shared.upsert(host: host, port: port, username: username, info: info)
    }

    @MainActor
    func recordRejected(host: String, port: Int, username: String, info: HostKeyInfo) throws {
        try KnownHostsStore.shared.recordRejected(host: host, port: port, username: username, info: info)
    }

    @MainActor
    func recordMismatch(
        host: String,
        port: Int,
        username: String,
        keyType: String,
        oldFingerprint: String,
        newFingerprint: String
    ) throws {
        try KnownHostsStore.shared.recordMismatch(
            host: host,
            port: port,
            username: username,
            keyType: keyType,
            oldFingerprint: oldFingerprint,
            newFingerprint: newFingerprint
        )
    }
}

struct HostKeyPromptCenterAdapter: HostKeyPrompting {
    @MainActor
    func requestTrust(prompt: HostKeyTrustPrompt) async -> HostKeyTrustAnswer {
        await HostKeyPromptCenter.shared.requestTrust(prompt: prompt)
    }

    @MainActor
    func reportMismatch(_ alert: HostKeyMismatchAlert) {
        HostKeyPromptCenter.shared.reportMismatch(alert)
    }
}

/// Whether the caller's connection may show the user something. A background check runs without the user, so it
/// binds false: an unknown key then fails at once, with no prompt, hold or "rejected" entry.
enum HostKeyTrustMode {
    @TaskLocal static var mayPrompt: Bool = true
}

struct KnownHostsTrustAdapter: HostKeyTrusting {
    private let records: any HostKeyTrustRecordPersisting
    private let prompts: any HostKeyPrompting
    private let mayPrompt: Bool

    init(
        records: any HostKeyTrustRecordPersisting = SwiftDataHostKeyTrustRecordAdapter(),
        prompts: any HostKeyPrompting = HostKeyPromptCenterAdapter(),
        mayPrompt: Bool = true
    ) {
        self.records = records
        self.prompts = prompts
        self.mayPrompt = mayPrompt
    }

    @MainActor
    func validate(host: String, port: Int, username: String, info: HostKeyInfo) async throws {
        let result = HostKeyTrustLogic.evaluate(
            host: host,
            port: port,
            username: username,
            presentedKeyType: info.keyType,
            presentedFingerprint: info.fingerprint,
            records: try records.snapshots(host: host, port: port, username: username)
        )

        switch result {
        case .trusted:
            try records.markSeen(host: host, port: port, username: username)
            SSHDiagnosticLog.shared.log("HostKeyVerification: known host matched — succeeding")

        case .mismatch(let known):
            let mismatch = HostKeyMismatchAlert(
                id: UUID(),
                host: host,
                port: port,
                username: username,
                oldFingerprint: known.fingerprint,
                newFingerprint: info.fingerprint,
                keyType: info.keyType
            )
            try? records.recordMismatch(
                host: host,
                port: port,
                username: username,
                keyType: info.keyType,
                oldFingerprint: known.fingerprint,
                newFingerprint: info.fingerprint
            )
            if mayPrompt { prompts.reportMismatch(mismatch) }
            throw SSHError.hostKeyMismatch(
                host: host,
                oldFingerprint: known.fingerprint,
                newFingerprint: info.fingerprint
            )

        case .promptRequired where !mayPrompt:
            SSHDiagnosticLog.shared.log("HostKeyVerification: unknown host, and nobody to ask")
            throw SSHError.hostKeyNotTrusted(host: host)

        case .promptRequired:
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
            // A verifier whose connect has ended asks nothing and records nothing (D90).
            try Task.checkCancellation()
            // An answer stands as the user gave it, even if the connect has ended since; a prompt withdrawn
            // before any answer (timeout, cancel, close) is no rejection (D74, D75).
            switch await prompts.requestTrust(prompt: prompt) {
            case .withdrawn:
                throw CancellationError()
            case .trusted:
                try records.upsert(host: host, port: port, username: username, info: info)
                SSHDiagnosticLog.shared.log("HostKeyVerification: user TRUSTED host key — succeeding")
            case .rejected:
                // The user's decision holds the server now, even if the connection that asked has closed (D40).
                HostKeyHoldCheck.userRejected?(.hostKeyNotTrusted(host: host))
                try? records.recordRejected(host: host, port: port, username: username, info: info)
                SSHDiagnosticLog.shared.log("HostKeyVerification: user REJECTED host key")
                throw SSHError.hostKeyNotTrusted(host: host)
            }
        }
    }
}

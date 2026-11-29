import Foundation

public enum RedactionPolicy {
    public static func redact(_ input: String) -> String {
        var value = input
        value = replaceRegex(
            value,
            pattern: #"(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----"#,
            with: "[REDACTED PRIVATE KEY]"
        )
        // Env-style names run before the field pass: that pass has no word boundary and would
        // stop at the first comma or space of a quoted value.
        value = RedactionLogic.redactingEnvStyleSecrets(value, marker: "[REDACTED]")
        value = replaceRegex(
            value,
            pattern: #"(?i)(password|passphrase|sudoPassword|authSecret|privateKey)\s*[:=]\s*[^\s,;]+"#,
            with: "$1=[REDACTED]"
        )
        value = replaceRegex(
            value,
            pattern: #"(?i)\b(authorization)\s*:\s*bearer\s+[^\s,;'"]+"#,
            with: "Authorization: Bearer [REDACTED]"
        )
        value = replaceRegex(
            value,
            pattern: #"(?i)(ssh-rsa|ssh-ed25519|ecdsa-[^\s]+)\s+[A-Za-z0-9+/=]{40,}"#,
            with: "[REDACTED SSH PUBLIC KEY]"
        )
        value = replaceRegex(
            value,
            pattern: #"SHA256:[A-Za-z0-9+/=]{20,}"#,
            with: "SHA256:[REDACTED]"
        )
        return value
    }

    private static func replaceRegex(_ input: String, pattern: String, with replacement: String) -> String {
        input.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression])
    }
}

public enum RemoteAction: Hashable, Sendable {
    case coreDiagnostics
    case serviceLogs
    case dockerRead
    case dockerMutate
    case serviceMutate
    case processKill
    case serverPower
    case tmuxSend
    case historyExport
}

public struct EntitlementSnapshot: Equatable, Sendable {
    public let premiumUnlocked: Bool

    public init(premiumUnlocked: Bool) {
        self.premiumUnlocked = premiumUnlocked
    }
}

public enum EntitlementActionPolicy {
    public static func isAllowed(_ action: RemoteAction, entitlement: EntitlementSnapshot) -> Bool {
        switch action {
        case .coreDiagnostics, .serviceLogs, .dockerRead:
            return true
        case .dockerMutate, .serviceMutate, .processKill, .serverPower, .tmuxSend, .historyExport:
            return entitlement.premiumUnlocked
        }
    }
}

public struct ActionAuthorizationGuard {
    public let entitlement: EntitlementSnapshot

    public init(entitlement: EntitlementSnapshot) {
        self.entitlement = entitlement
    }

    public func require(_ action: RemoteAction) throws {
        guard EntitlementActionPolicy.isAllowed(action, entitlement: entitlement) else {
            throw ActionAuthorizationError.premiumRequired
        }
    }
}

public enum ActionAuthorizationError: LocalizedError, Equatable {
    case premiumRequired

    public var errorDescription: String? {
        "This action requires an active premium entitlement."
    }
}

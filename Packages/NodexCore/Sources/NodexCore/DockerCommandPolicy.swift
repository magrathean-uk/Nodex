import Foundation

public enum DockerCommandAction: String, CaseIterable, Sendable {
    case start
    case stop
    case restart
    case removeForce = "rm -f"
}

public enum DockerCommandPolicy {
    public static func sanitizeContainerIdentifier(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let sanitized = String(trimmed.unicodeScalars.filter { allowed.contains($0) })
        guard !sanitized.isEmpty, sanitized == trimmed else { return nil }
        return sanitized
    }

    public static func validatedAction(_ value: String) -> DockerCommandAction? {
        DockerCommandAction(rawValue: value)
    }

    public static func sanitizedLogTail(_ lines: Int) -> Int {
        max(1, lines)
    }
}

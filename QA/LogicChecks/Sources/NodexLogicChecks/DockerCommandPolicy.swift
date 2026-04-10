import Foundation

public enum DockerCommandAction: String, CaseIterable {
    case start
    case stop
    case restart
    case removeForce = "rm -f"
}

public enum DockerCommandPolicy {
    public static func sanitizeContainerIdentifier(_ value: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let sanitized = String(value.unicodeScalars.filter { allowed.contains($0) })
        return sanitized.isEmpty ? nil : sanitized
    }

    public static func validatedAction(_ value: String) -> DockerCommandAction? {
        DockerCommandAction(rawValue: value)
    }

    public static func sanitizedLogTail(_ lines: Int) -> Int {
        max(1, lines)
    }
}

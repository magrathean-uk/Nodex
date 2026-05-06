import Foundation

public enum DockerCommandAction: String, CaseIterable, Sendable {
    case start
    case stop
    case restart
    case removeForce = "rm -f"
}

public enum DockerCommandPolicy {
    public static func sanitizeContainerIdentifier(_ value: String) -> String? {
        try? DockerObjectReference(value).rawValue
    }

    public static func validatedAction(_ value: String) -> DockerCommandAction? {
        DockerCommandAction(rawValue: value)
    }

    public static func validatedRuntimeBinary(_ value: String) -> ContainerRuntimeBinary? {
        try? ContainerRuntimeBinary(discovered: value)
    }

    public static func sanitizedLogTail(_ lines: Int) -> Int {
        BoundedRemoteInt.clamped(lines, min: 1, max: 2_000).value
    }
}

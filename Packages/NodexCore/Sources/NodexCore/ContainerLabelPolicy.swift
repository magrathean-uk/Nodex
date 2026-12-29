import Foundation

/// How the container list and the container detail show a Compose service or a pod, so that a label is either on
/// both screens or on neither. Grouping has its own private rule; the stored labels stay as the server gave them.
public enum ContainerLabelPolicy {
    /// The label without surrounding white space and line breaks, or nil when nothing is left.
    public static func shown(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

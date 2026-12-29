/// The SF Symbol of a row in a container's recent events.
public enum ContainerEventIcon {
    /// `action` is what Docker prints as Action and Podman as Status.
    public static func symbolName(for action: String) -> String {
        let lower = action.lowercased()
        // The whole word, because Docker's exec events carry a command line that may mention a restart.
        if lower == "restart" { return "arrow.clockwise.circle" }
        if lower.contains("die") || lower.contains("kill") || lower.contains("oom") { return "xmark.octagon" }
        if lower.contains("start") || lower.contains("unpause") { return "play.circle" }
        if lower.contains("stop") || lower.contains("pause") { return "pause.circle" }
        if lower.contains("health") { return "heart.text.square" }
        return "clock.arrow.circlepath"
    }
}

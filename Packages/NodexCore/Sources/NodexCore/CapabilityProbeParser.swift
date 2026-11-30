import Foundation

/// Facts parsed from the output of the `.capabilities` probe command (SSHCommands.swift).
public struct ParsedCapabilities: Equatable, Sendable {
    public var kernel: String?
    public var hasLsblk = false
    public var hasLsblkJSON = false
    public var hasIPJSON = false
    public var hasSystemctl = false
    public var hasJournalctl = false
    public var hasSudo = false
    public var passwordlessSudo = false
    /// Raw `PACKAGE_MANAGER=` value; the app maps it onto its own enum.
    public var packageManager: String?
    public var hasSysstat = false
    public var hasSensors = false
    public var hasNvme = false
    public var hasEthtool = false
    public var hasDocker = false
    public var dockerNeedsSudo = false
    public var isPodman = false
    public var hasTmux = false
    public var tmuxWorks = false

    public init() {}
}

public enum CapabilityProbeParser {
    /// Every line is trimmed, then its token (the text before any "=") must equal a marker exactly,
    /// so no marker can swallow a longer one (HAS_LSBLK vs HAS_LSBLK_JSON).
    public static func parse(_ raw: String) -> ParsedCapabilities {
        var caps = ParsedCapabilities()
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
            switch token {
            case "HAS_LSBLK":
                caps.hasLsblk = true
            case "HAS_LSBLK_JSON":
                caps.hasLsblkJSON = true
            case "HAS_IP_JSON":
                caps.hasIPJSON = true
            case "HAS_SYSTEMCTL":
                caps.hasSystemctl = true
            case "HAS_JOURNALCTL":
                caps.hasJournalctl = true
            case "HAS_SUDO":
                caps.hasSudo = true
            case "PASSWORDLESS_SUDO":
                caps.hasSudo = true
                caps.passwordlessSudo = true
            case "PACKAGE_MANAGER" where trimmed.contains("="):
                caps.packageManager = String(trimmed.dropFirst("PACKAGE_MANAGER=".count))
            case "HAS_SYSSTAT":
                caps.hasSysstat = true
            case "HAS_SENSORS":
                caps.hasSensors = true
            case "HAS_NVME":
                caps.hasNvme = true
            case "HAS_ETHTOOL":
                caps.hasEthtool = true
            case "HAS_TMUX":
                caps.hasTmux = true
            case "TMUX_WORKS":
                caps.hasTmux = true
                caps.tmuxWorks = true
            case "HAS_DOCKER":
                caps.hasDocker = true
            case "DOCKER_NEEDS_SUDO":
                caps.dockerNeedsSudo = true
            case "IS_PODMAN":
                caps.isPodman = true
            default:
                // The first line of real probe output is `uname -r`; unknown markers are never a kernel.
                if caps.kernel == nil
                    && !trimmed.isEmpty
                    && !trimmed.hasPrefix("HAS_")
                    && !trimmed.hasPrefix("PACKAGE_MANAGER=")
                {
                    caps.kernel = trimmed
                }
            }
        }
        return caps
    }
}

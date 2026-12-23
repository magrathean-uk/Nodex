public struct OnboardingPreflightCapabilities: Equatable, Sendable {
    public var hasSystemctl: Bool
    public var hasJournalctl: Bool
    public var hasSudo: Bool
    public var passwordlessSudo: Bool
    public var hasSensors: Bool
    public var hasDocker: Bool
    public var dockerNeedsSudo: Bool
    public var hasTmux: Bool
    public var tmuxWorks: Bool

    public init(
        hasSystemctl: Bool = false,
        hasJournalctl: Bool = false,
        hasSudo: Bool = false,
        passwordlessSudo: Bool = false,
        hasSensors: Bool = false,
        hasDocker: Bool = false,
        dockerNeedsSudo: Bool = false,
        hasTmux: Bool = false,
        tmuxWorks: Bool = false
    ) {
        self.hasSystemctl = hasSystemctl
        self.hasJournalctl = hasJournalctl
        self.hasSudo = hasSudo
        self.passwordlessSudo = passwordlessSudo
        self.hasSensors = hasSensors
        self.hasDocker = hasDocker
        self.dockerNeedsSudo = dockerNeedsSudo
        self.hasTmux = hasTmux
        self.tmuxWorks = tmuxWorks
    }
}

public enum OnboardingPreflightSeverity: Equatable, Sendable {
    case ready
    case info
    case warning
}

public struct OnboardingPreflightItem: Equatable, Sendable {
    public var severity: OnboardingPreflightSeverity
    public var message: String
    public var blocksContinue: Bool

    public init(
        severity: OnboardingPreflightSeverity,
        message: String,
        blocksContinue: Bool = false
    ) {
        self.severity = severity
        self.message = message
        self.blocksContinue = blocksContinue
    }
}

public struct OnboardingPreflightReport: Equatable, Sendable {
    public var items: [OnboardingPreflightItem]

    public init(items: [OnboardingPreflightItem]) {
        self.items = items
    }

    public var requiresAttention: Bool {
        items.contains { $0.severity == .warning }
    }

    public var blockingItem: OnboardingPreflightItem? {
        items.first { $0.blocksContinue }
    }
}

public enum OnboardingPreflightPolicy {
    /// `unlistedDistro` names a distribution Nodex has no family for. Monitoring does not depend on it, so it
    /// is an information line and never blocks.
    public static func report(
        capabilities: OnboardingPreflightCapabilities,
        tmuxEnabled: Bool,
        hasSudoPassword: Bool,
        passwordlessSudo: Bool,
        unlistedDistro: String? = nil
    ) -> OnboardingPreflightReport {
        var items: [OnboardingPreflightItem] = []

        if let unlistedDistro {
            items.append(
                OnboardingPreflightItem(
                    severity: .info,
                    message: "\(unlistedDistro) is not tested with Nodex. Some features may be missing."
                )
            )
        }

        if tmuxEnabled && !capabilities.tmuxWorks {
            items.append(
                OnboardingPreflightItem(
                    severity: .warning,
                    message: "tmux workspace is on, but tmux could not start on this server.",
                    blocksContinue: true
                )
            )
        }

        if !capabilities.hasSystemctl {
            items.append(
                OnboardingPreflightItem(
                    severity: .info,
                    message: "Service status is unavailable until systemctl is present on the host."
                )
            )
        }

        if !capabilities.hasJournalctl {
            items.append(
                OnboardingPreflightItem(
                    severity: .info,
                    message: "Journal search is unavailable until journalctl is present on the host."
                )
            )
        }

        let privilegedPathReady = hasSudoPassword || passwordlessSudo || capabilities.passwordlessSudo
        if capabilities.hasDocker && capabilities.dockerNeedsSudo && !privilegedPathReady {
            items.append(
                OnboardingPreflightItem(
                    severity: .warning,
                    message: "Container actions will need sudo. Save a sudo password now or use passwordless sudo."
                )
            )
        }

        if (capabilities.hasJournalctl || capabilities.hasDocker) && !capabilities.hasSudo && !privilegedPathReady {
            items.append(
                OnboardingPreflightItem(
                    severity: .info,
                    message: "Privileged journal and container actions may stay limited until sudo is installed."
                )
            )
        }

        if !capabilities.hasDocker {
            items.append(
                OnboardingPreflightItem(
                    severity: .info,
                    message: "Container status is unavailable until Docker or Podman is installed."
                )
            )
        }

        if !capabilities.hasSensors {
            items.append(
                OnboardingPreflightItem(
                    severity: .info,
                    message: "CPU temperature will stay hidden until lm-sensors is available."
                )
            )
        }

        if items.isEmpty {
            items.append(
                OnboardingPreflightItem(
                    severity: .ready,
                    message: "Server checks look good for first sync."
                )
            )
        }

        return OnboardingPreflightReport(items: items)
    }
}

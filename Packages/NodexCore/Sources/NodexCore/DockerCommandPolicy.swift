import Foundation

public enum DockerCommandAction: String, CaseIterable, Sendable {
    case start
    case stop
    case restart
    case unpause
    /// Without force: the runtime refuses to delete a container that started since the last list was read.
    case remove = "rm"

    /// The name on its button.
    public var displayName: String {
        switch self {
        case .start: return "Start"
        case .stop: return "Stop"
        case .restart: return "Restart"
        case .unpause: return "Resume"
        case .remove: return "Remove"
        }
    }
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

    /// The actions that make sense for a container in this state, in reading order. A restarting or paused
    /// container still holds its processes, so it can be stopped but not started or removed.
    public static func actions(forState state: String) -> [DockerCommandAction] {
        switch state.lowercased() {
        case "running", "restarting": return [.stop, .restart]
        case "paused": return [.unpause, .stop]
        case "exited", "created", "dead": return [.start, .remove]
        case "removing": return []
        default: return [.start, .stop, .remove]
        }
    }

    /// Comes before every container command. The probe also looks in these folders, but the app keeps only which
    /// runtime it found, so each command has to find the runtime by its name again. `/usr/local/bin` comes last:
    /// a runtime that was found before stays the one that runs. Where PATH is readonly, the attempt to change it
    /// would end the shell, so it stays as it is there.
    static let runtimePath = "\(probePath):/usr/local/bin"
    static let probePath =
        "(PATH=$PATH) 2>&- && export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin"

    /// The part of the capability probe that finds the container runtime. Sudo is reported as needed only when
    /// the socket refuses the account or when sudo is what makes the runtime answer: a stopped daemon fails for
    /// everybody and says nothing about permissions.
    public static let runtimeProbe = #"""
        DOCKER_BIN=""
        if command -v docker >/dev/null 2>&1; then DOCKER_BIN="docker";
        elif command -v podman >/dev/null 2>&1; then DOCKER_BIN="podman";
        elif [ -x /snap/bin/docker ]; then DOCKER_BIN="/snap/bin/docker";
        elif [ -x /usr/bin/docker ]; then DOCKER_BIN="/usr/bin/docker";
        elif [ -x /usr/local/bin/docker ]; then DOCKER_BIN="/usr/local/bin/docker";
        fi

        if [ -n "$DOCKER_BIN" ]; then
          echo HAS_DOCKER
          "$DOCKER_BIN" --version 2>/dev/null | grep -qi podman && echo IS_PODMAN
          [ "$DOCKER_BIN" = "podman" ] && echo IS_PODMAN
          if ! _NODEX_DOCKER_INFO=$("$DOCKER_BIN" info 2>&1 </dev/null); then
            if printf '%s\n' "$_NODEX_DOCKER_INFO" | grep -qi 'permission denied'; then
              echo DOCKER_NEEDS_SUDO
            elif sudo -n "$DOCKER_BIN" info </dev/null >/dev/null 2>&1; then
              echo DOCKER_NEEDS_SUDO
            fi
          fi
          unset _NODEX_DOCKER_INFO
        fi
        """#
}

/// How a container command is sent: as the login user, or through sudo.
public struct ContainerAccess: Sendable {
    public let privilege: RemoteCommandPrivilege
    /// One line of terminal input for sudo, never part of a command, a log or an error. Nil sends none.
    public let sudoPassword: String?

    public static let loginUser = ContainerAccess(privilege: .user, sudoPassword: nil)

    public static func sudo(password: String?) -> ContainerAccess {
        ContainerAccess(privilege: .sudo, sudoPassword: password)
    }
}

/// Why a container command failed, read from the error text.
public enum ContainerRuntimeFailure: Equatable, Sendable {
    /// Sudo itself refused: a missing or wrong password, or an account that may not use sudo.
    case sudoRefused
    /// The runtime refused the account.
    case permissionDenied
    /// The daemon does not answer.
    case unreachable
    case other

    public init(message: String) {
        let text = message.lowercased()
        let sudoWords = [
            "sudo:", "sudo -v failed",
            SSHRuntimePolicyLogic.sudoWrongPasswordMessage.lowercased(),
            SSHRuntimePolicyLogic.sudoNotInSudoersMessage.lowercased(),
            SSHRuntimePolicyLogic.sudoUnavailableMessage.lowercased(),
        ]
        // Docker 29 speaks of "the docker API", earlier versions of "the Docker daemon".
        let unreachableWords = [
            "cannot connect to the docker daemon", "is the docker daemon running",
            "failed to connect to the docker api", "cannot connect to podman",
        ]
        if sudoWords.contains(where: { text.contains($0) }) {
            self = .sudoRefused
        } else if text.contains("permission denied") {
            self = .permissionDenied
        } else if unreachableWords.contains(where: { text.contains($0) }) {
            self = .unreachable
        } else {
            self = .other
        }
    }
}

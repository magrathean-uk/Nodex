import Foundation

public enum SecurityUpdateProbe: String, CaseIterable, Sendable {
    case updates
    case openPorts
    case failedLogins
    case reboot
}

public struct SecurityUpdateReport: Equatable, Sendable {
    public var pendingUpdates: Int
    public var rebootRequired: Bool
    public var openPorts: [Int]
    public var failedLoginCount: Int
    public var findings: [LinuxMonitorFinding]
    /// Why a value could not be measured. The field of a probe listed here is a placeholder, not a reading.
    public var notChecked: [SecurityUpdateProbe: String] = [:]

    /// The four readings as text, with "not checked" and the reason in place of a placeholder.
    public var summaryLines: [String] {
        func line(_ label: String, _ probe: SecurityUpdateProbe, _ value: String) -> String {
            "\(label): " + (notChecked[probe].map { "not checked (\($0))" } ?? value)
        }
        return [
            line("Updates", .updates, "\(pendingUpdates)"),
            line("Open ports", .openPorts, openPorts.isEmpty ? "none" : openPorts.map(String.init).joined(separator: ", ")),
            line("Failed SSH logins", .failedLogins, "\(failedLoginCount)"),
            line("Reboot required", .reboot, rebootRequired ? "yes" : "no")
        ]
    }
}

public enum SecurityUpdatePolicy {
    public static var command: String {
        // Each section ends in its ProbeState. check-update exits 100 when updates exist and 1 on an error;
        // checkupdates exits 2 when there are none. `</dev/null` keeps a prompt from reading the next lines.
        """
        set +e
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[UPDATES]\\n'; _nx_st=no-tool; _nx_out=
        if command -v apt >/dev/null 2>&1; then
          _nx_out=$(LC_ALL=C apt list --upgradable 2>/dev/null </dev/null) && _nx_st=ok || _nx_st=failed
          _nx_out=$(printf '%s\\n' "$_nx_out" | grep 'upgradable from')
        elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
          _nx_pm=yum; command -v dnf >/dev/null 2>&1 && _nx_pm=dnf
          _nx_out=$(LC_ALL=C timeout 25 "$_nx_pm" -q check-update 2>/dev/null </dev/null); _nx_rc=$?
          _nx_out=$(printf '%s\\n' "$_nx_out" | awk '/^Obsoleting/ {exit} /^[^ ]+\\.[A-Za-z0-9_]+( |$)/ {print $1}')
          case "$_nx_rc:$_nx_out" in 0:*|100:?*) _nx_st=ok ;; *) _nx_st=failed ;; esac
        elif command -v zypper >/dev/null 2>&1; then
          _nx_out=$(LC_ALL=C timeout 25 zypper --non-interactive list-updates 2>/dev/null </dev/null) && _nx_st=ok || _nx_st=failed
          _nx_out=$(printf '%s\\n' "$_nx_out" | grep '^v ')
        elif command -v checkupdates >/dev/null 2>&1; then
          _nx_out=$(timeout 25 checkupdates 2>/dev/null </dev/null)
          case $? in 0|2) _nx_st=ok ;; *) _nx_st=failed ;; esac
        elif command -v pacman >/dev/null 2>&1; then
          _nx_out=$(pacman -Qu 2>/dev/null </dev/null)
          [ -n "$_nx_out" ] && _nx_st=ok || _nx_st=stale
        fi
        [ -n "$_nx_out" ] && printf '%s\\n' "$_nx_out"
        printf 'NODEX:%s\\n' "$_nx_st"
        printf '\\n[PORTS]\\n'; _nx_st=no-tool
        if command -v ss >/dev/null 2>&1; then ss -H -ltn 2>/dev/null && _nx_st=ok || _nx_st=failed
        elif command -v netstat >/dev/null 2>&1; then netstat -ltn 2>/dev/null && _nx_st=ok || _nx_st=failed; fi
        printf 'NODEX:%s\\n' "$_nx_st"
        printf '\\n[SSH_FAILURES]\\n'
        if ! command -v journalctl >/dev/null 2>&1; then printf 'NODEX:no-tool\\n'
        elif [ -z "$(journalctl -u ssh -u sshd --since='-24 hours' -q -n 1 --no-pager 2>/dev/null)" ]; then printf 'NODEX:denied\\n'
        else
          journalctl -u ssh -u sshd --since='-24 hours' -q --no-pager 2>/dev/null | grep -Ei 'failed password|invalid user' | tail -n 100
          printf 'NODEX:ok\\n'
        fi
        printf '\\n[REBOOT]\\n'; _nx_st=no-tool
        if [ -f /var/run/reboot-required ] || [ -f /run/reboot-needed ]; then printf 'required\\n'; _nx_st=ok
        elif command -v apt >/dev/null 2>&1; then
          if [ -e /etc/kernel/postinst.d/unattended-upgrades ] || [ -e /usr/share/update-notifier/notify-reboot-required ]; then _nx_st=ok; fi
        elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
          if command -v needs-restarting >/dev/null 2>&1; then _nx_out=$(LC_ALL=C timeout 10 needs-restarting -r 2>/dev/null </dev/null); _nx_rc=$?
          else _nx_out=$(LC_ALL=C timeout 10 dnf needs-restarting -r 2>/dev/null </dev/null); _nx_rc=$?; fi
          case "$_nx_rc:$_nx_out" in 0:*) _nx_st=ok ;; 1:*'Reboot is required'*) printf 'required\\n'; _nx_st=ok ;; esac
        elif command -v zypper >/dev/null 2>&1; then
          timeout 10 zypper --non-interactive needs-rebooting >/dev/null 2>&1 </dev/null
          case $? in 0) _nx_st=ok ;; 102) printf 'required\\n'; _nx_st=ok ;; esac
        elif command -v pacman >/dev/null 2>&1 && [ -n "$(command ls /usr/lib/modules 2>/dev/null)" ]; then
          [ -d "/usr/lib/modules/$(uname -r)" ] || printf 'required\\n'
          _nx_st=ok
        fi
        printf 'NODEX:%s\\n' "$_nx_st"
        """
    }

    public static func parse(_ raw: String) -> SecurityUpdateReport {
        let sections = splitSections(raw)
        var unread: [SecurityUpdateProbe: String] = [:]

        /// The section's lines when its probe succeeded; otherwise none, with the reason recorded.
        func lines(_ name: String, _ probe: SecurityUpdateProbe, noTool: String, denied: String = "") -> [String] {
            let section = sections[name] ?? ""
            switch probeState(section) {
            case .ok:
                return section.split(separator: "\n").map(String.init)
                    .filter { !$0.hasPrefix(ProbeState.prefix) && !isBlank($0) }
            case .noTool: unread[probe] = noTool
            case .denied: unread[probe] = denied
            case .stale: unread[probe] = "the package list may be old; checkupdates from pacman-contrib is not installed"
            default: unread[probe] = "the check failed on the server"
            }
            return []
        }

        let pending = lines("UPDATES", .updates, noTool: "no supported package manager").count
        let ports = Set(lines("PORTS", .openPorts, noTool: "ss and netstat are not installed").compactMap(listeningPort))
        let failedLogins = lines(
            "SSH_FAILURES", .failedLogins, noTool: "the server has no systemd journal",
            denied: "this login cannot read the SSH server's journal, or it has no entries for the last day"
        ).count
        let reboot = lines("REBOOT", .reboot, noTool: "the server has no tool that reports it").contains("required")

        var findings: [LinuxMonitorFinding] = []
        if pending > 0 {
            findings.append(.init(title: "Pending updates", message: "\(pending) package update\(pending == 1 ? "" : "s") available.", severity: pending >= 20 ? .critical : .warning))
        }
        if reboot {
            findings.append(.init(title: "Reboot required", message: "A package or kernel update requested reboot.", severity: .warning))
        }
        if failedLogins > 0 {
            findings.append(.init(title: "SSH login failures", message: "\(failedLogins) failed SSH login event\(failedLogins == 1 ? "" : "s") in the last day.", severity: failedLogins >= 10 ? .critical : .warning))
        }
        for (probe, title) in [
            (SecurityUpdateProbe.updates, "Updates"), (.openPorts, "Open ports"),
            (.failedLogins, "Failed SSH logins"), (.reboot, "Reboot status")
        ] {
            if let reason = unread[probe] { findings.append(notChecked(title, "\(reason).")) }
        }
        return SecurityUpdateReport(
            pendingUpdates: pending,
            rebootRequired: reboot,
            openPorts: ports.sorted(),
            failedLoginCount: failedLogins,
            findings: findings,
            notChecked: unread
        )
    }
}

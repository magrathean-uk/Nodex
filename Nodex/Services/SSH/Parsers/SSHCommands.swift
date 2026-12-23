import Foundation
import NodexCore

/// Commands used on Debian hosts for monitoring.
enum SSHCommand {
  case fastPoll  // full metrics (direct/onboarding)
  case fastPollCore  // core metrics every poll
  case staticPoll  // slow-changing metrics
  case slowPoll  // processes, services, public IP
  case services  // standalone services refresh
  case recentJournal(minutesBack: Int)  // recent log events
  case serviceJournal(unit: String, lines: Int)  // journal for a specific service
  case capabilities  // one-time capability detection
  case temperature  // temperature readings from lm-sensors
  case detectDistro  // Detect OS distribution
  case keepAlive
  case dockerList(binary: String)
  case dockerStats(binary: String)
  case dockerImages(binary: String)
  case dockerAction(binary: String, action: String, containerID: String)
  case dockerLogs(binary: String, containerID: String, lines: Int)

  var raw: String {
    switch self {
    case .detectDistro:
      return "cat /etc/os-release"
    case .fastPoll:
      // df comes last and with a limit: it waits without end on a network drive whose server is gone, and
      // the readings before it must still arrive.
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin
        printf '[UPTIME]\\n';        cat /proc/uptime;
        printf '\\n[LOAD]\\n';        cat /proc/loadavg;
        printf '\\n[MEMINFO]\\n';     cat /proc/meminfo;
        printf '\\n[CPU_STAT]\\n';    cat /proc/stat;
        printf '\\n[NET_DEV]\\n';     cat /proc/net/dev;
        printf '\\n[IP_ADDR]\\n';     ip -o addr show | cat;
        printf '\\n[IP_ROUTE]\\n';    ip route show default | cat;
        printf '\\n[DISKSTATS]\\n';   cat /proc/diskstats;
        printf '\\n[THERMAL]\\n';     sh -c 'for z in /sys/class/thermal/thermal_zone*; do t=$(cat "$z/temp" 2>/dev/null) && echo "$(cat "$z/type" 2>/dev/null):$t"; done' 2>/dev/null || true;
        printf '\\n[NET_SPEED]\\n';   grep -H "" /sys/class/net/*/speed 2>/dev/null || true;
        printf '\\n[NET_STATE]\\n';   grep -H "" /sys/class/net/*/operstate 2>/dev/null || true;
        printf '\\n[DF]\\n';
        if command -v timeout >/dev/null 2>&1; then timeout 5 df -B1 -PT 2>/dev/null || true; else df -B1 -PT 2>/dev/null || true; fi
        """
    case .fastPollCore:
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin
        printf '[UPTIME]\\n';        cat /proc/uptime;
        printf '\\n[LOAD]\\n';        cat /proc/loadavg;
        printf '\\n[MEMINFO]\\n';     cat /proc/meminfo;
        printf '\\n[CPU_STAT]\\n';    cat /proc/stat;
        printf '\\n[NET_DEV]\\n';     cat /proc/net/dev;
        printf '\\n[DISKSTATS]\\n';   cat /proc/diskstats;
        """
    case .staticPoll:
      // df comes last, as in fastPoll. When it does not answer, the local file systems are read on their own
      // and [DF_INCOMPLETE] says that the list is not complete.
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin
        printf '[IP_ADDR]\\n';     ip -o addr show | cat;
        printf '\\n[IP_ROUTE]\\n';  ip route show default | cat;
        printf '\\n[THERMAL]\\n';   sh -c 'for z in /sys/class/thermal/thermal_zone*; do t=$(cat "$z/temp" 2>/dev/null) && echo "$(cat "$z/type" 2>/dev/null):$t"; done' 2>/dev/null || true;
        printf '\\n[NET_SPEED]\\n'; grep -H "" /sys/class/net/*/speed 2>/dev/null || true;
        printf '\\n[NET_STATE]\\n'; grep -H "" /sys/class/net/*/operstate 2>/dev/null || true;
        printf '\\n[DF]\\n';
        if command -v timeout >/dev/null 2>&1; then
          _nodex_df=$(timeout 5 df -B1 -PT 2>/dev/null);
          if [ -n "$_nodex_df" ]; then
            printf '%s\\n' "$_nodex_df";
          else
            timeout 5 df -l -B1 -PT 2>/dev/null;
            printf '\\n[DF_INCOMPLETE]\\n';
          fi
        else
          df -B1 -PT 2>/dev/null || true;
        fi
        """
    case .slowPoll:
      // The wget of BusyBox knows neither --version nor -4. The pattern below rejects an IPv6 answer.
      return """
        printf '\\n[PUBLIC_IP]\\n';
        ip='';
        for url in https://api.ipify.org https://ipv4.icanhazip.com https://ifconfig.me/ip https://checkip.amazonaws.com; do
          [ -n "$ip" ] && break;
          if command -v curl >/dev/null 2>&1; then
            candidate=$(curl -4 -fsS --connect-timeout 2 --max-time 3 "$url" 2>/dev/null | tr -d '\\r\\n' | head -c 15);
          elif command -v wget >/dev/null 2>&1 && [ -z "$(wget --version 2>/dev/null)" ]; then
            candidate=$(wget -qO- -T 3 "$url" 2>/dev/null | tr -d '\\r\\n' | head -c 15);
          elif command -v wget >/dev/null 2>&1; then
            candidate=$(wget -4 -qO- --tries=1 --timeout=3 "$url" 2>/dev/null | tr -d '\\r\\n' | head -c 15);
          else
            candidate='';
          fi
          if printf '%s' "$candidate" | grep -Eq '^([0-9]{1,3}\\.){3}[0-9]{1,3}$'; then
            ip="$candidate";
          fi
        done
        if [ -z "$ip" ] && command -v dig >/dev/null 2>&1; then
          candidate=$(dig +short +time=2 +tries=1 -4 myip.opendns.com @resolver1.opendns.com 2>/dev/null | tr -d '\\r\\n' | head -c 15);
          if printf '%s' "$candidate" | grep -Eq '^([0-9]{1,3}\\.){3}[0-9]{1,3}$'; then
            ip="$candidate";
          fi
        fi
        printf '%s\\n' "${ip:-}";
        """
    case .services:
      // Interactive PTYs otherwise make some systemd versions colour JSON; systemd 219
      // ignores SYSTEMD_COLORS, so the listings also go through `cat` (stdout not a tty).
      // The pipe hides systemctl's status, so [SERVICES_END] is printed only when the full
      // listing exits 0. That listing includes failed units, so it alone decides success.
      // The unit files and their links add the installed services that are not in memory. Without
      // them the list holds what list-units printed.
      return """
        export SYSTEMD_COLORS=0
        printf '[SERVICES]\\n';
        if systemctl list-units --type=service --all --output=json --no-pager >/dev/null 2>&1; then
          { systemctl list-units --type=service --all --output=json --no-pager && printf '\\n[SERVICES_END]\\n'; } | cat || true;
        else
          { systemctl list-units --type=service --all --plain --no-legend --no-pager && printf '\\n[SERVICES_END]\\n'; } | cat || true;
        fi;

        printf '\\n[SERVICES_FAILED]\\n';
        if systemctl --failed --type=service --output=json --no-pager >/dev/null 2>&1; then
          systemctl --failed --type=service --output=json --no-pager | cat || true;
        else
          systemctl --failed --type=service --plain --no-legend --no-pager | cat || true;
        fi;

        printf '\\n[SERVICES_INSTALLED]\\n';
        systemctl list-unit-files --type=service --full --no-legend --no-pager 2>/dev/null | cat || true;
        printf '\\n[SERVICES_LINKS]\\n';
        find /etc/systemd/system /run/systemd/system /usr/local/lib/systemd/system /usr/lib/systemd/system \
          /lib/systemd/system -maxdepth 1 -type l -name '*.service' -printf '%f %l\\n' 2>/dev/null || true;
        """
    case .recentJournal(let minutesBack):
      guard let lookback = try? BoundedRemoteInt.journalLookbackMinutes(minutesBack).value else {
        return "printf '%s\\n' 'Invalid journal lookback' 1>&2; exit 64"
      }
      return "journalctl --since='-\(lookback) minutes' --output=json --no-pager --lines=400"
    case .serviceJournal(let unit, let lines):
      guard let command = try? HardenedCommandBuilder.serviceJournal(unit: unit, lines: lines, useRoot: false) else {
        return "printf '%s\\n' 'Unsupported service name' 1>&2; exit 64"
      }
      return command
    case .capabilities:
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin
        set +e
        uname -r || true
        command -v lsblk >/dev/null 2>&1 && echo HAS_LSBLK || true
        lsblk -J >/dev/null 2>&1 && echo HAS_LSBLK_JSON || true
        ip -j addr >/dev/null 2>&1 && echo HAS_IP_JSON || true
        command -v systemctl >/dev/null 2>&1 && echo HAS_SYSTEMCTL || true
        command -v journalctl >/dev/null 2>&1 && echo HAS_JOURNALCTL || true
        command -v sudo >/dev/null 2>&1 && echo HAS_SUDO || true
        sudo -n true </dev/null >/dev/null 2>&1 && echo PASSWORDLESS_SUDO || true
        if command -v apt-get >/dev/null 2>&1; then
          echo PACKAGE_MANAGER=apt
        elif command -v dnf >/dev/null 2>&1; then
          echo PACKAGE_MANAGER=dnf
        elif command -v zypper >/dev/null 2>&1; then
          echo PACKAGE_MANAGER=zypper
        elif command -v pacman >/dev/null 2>&1; then
          echo PACKAGE_MANAGER=pacman
        fi
        command -v iostat >/dev/null 2>&1 && echo HAS_SYSSTAT || true
        command -v sensors >/dev/null 2>&1 && echo HAS_SENSORS || true
        command -v nvme >/dev/null 2>&1 && echo HAS_NVME || true
        command -v ethtool >/dev/null 2>&1 && echo HAS_ETHTOOL || true
        command -v tmux >/dev/null 2>&1 && echo HAS_TMUX || true
        if command -v tmux >/dev/null 2>&1; then
          _NODEX_TMUX_PROBE="nodex-probe-$$"
          if tmux new-session -d -s "$_NODEX_TMUX_PROBE" 'printf nodex-tmux-ok; sleep 10' >/dev/null 2>&1; then
            for _NODEX_TRY in 1 2 3 4 5 6; do
              if tmux capture-pane -pt "$_NODEX_TMUX_PROBE" 2>/dev/null | grep -q nodex-tmux-ok; then
                echo TMUX_WORKS
                break
              fi
              sleep 0.3 2>/dev/null || sleep 1
            done
            tmux kill-session -t "$_NODEX_TMUX_PROBE" >/dev/null 2>&1 || true
          fi
        fi
        
        \(DockerCommandPolicy.runtimeProbe)
        true
        """
    case .temperature:
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[SENSORS]\\n';
        if command -v sensors >/dev/null 2>&1; then
          sensors -j 2>/dev/null || sensors 2>/dev/null || true;
        else
          echo 'NO_SENSORS';
        fi
        printf '\\n[THERMAL_ZONES]\\n';
        for zone in /sys/class/thermal/thermal_zone*; do
          if [ -d "$zone" ]; then
            name=$(cat "$zone/type" 2>/dev/null || echo "unknown");
            temp=$(cat "$zone/temp" 2>/dev/null) || continue;
            echo "$name:$temp";
          fi
        done
        printf '\\n[CPU_TEMP]\\n';
        for hw in /sys/class/hwmon/hwmon*; do
          hwname=$(cat "$hw/name" 2>/dev/null) || continue
          f="$hw/temp1_input";
          [ -r "$f" ] || f=$(find "$hw/" -maxdepth 1 -name 'temp*_input' 2>/dev/null | sort | head -n 1);
          [ -n "$f" ] && [ -r "$f" ] && echo "$hwname:$(cat "$f" 2>/dev/null)"
        done
        true
        """
    case .keepAlive:
      return "echo ok"
    case .dockerList(let binary):
      guard let runtime = DockerCommandPolicy.validatedRuntimeBinary(binary) else {
        return "printf '%s\\n' 'Unsupported Docker runtime' 1>&2; exit 64"
      }
      return HardenedCommandBuilder.dockerList(binary: runtime)
    case .dockerStats(let binary):
      guard let runtime = DockerCommandPolicy.validatedRuntimeBinary(binary) else {
        return "printf '%s\\n' 'Unsupported Docker runtime' 1>&2; exit 64"
      }
      return HardenedCommandBuilder.dockerStats(binary: runtime)
    case .dockerImages(let binary):
      guard let runtime = DockerCommandPolicy.validatedRuntimeBinary(binary) else {
        return "printf '%s\\n' 'Unsupported Docker runtime' 1>&2; exit 64"
      }
      return HardenedCommandBuilder.dockerImages(binary: runtime)
    case .dockerAction(let binary, let action, let containerID):
      guard let runtime = DockerCommandPolicy.validatedRuntimeBinary(binary) else {
        return "printf '%s\\n' 'Unsupported Docker runtime' 1>&2; exit 64"
      }
      guard let validatedAction = Self.validatedDockerAction(action) else {
        return "printf '%s\\n' 'Invalid Docker action' 1>&2; exit 64"
      }
      guard Self.sanitizeDockerContainerIdentifier(containerID) != nil else {
        return "printf '%s\\n' 'Invalid Docker container reference' 1>&2; exit 64"
      }
      guard let command = try? HardenedCommandBuilder.dockerAction(
        binary: runtime,
        action: validatedAction,
        container: containerID
      ) else {
        return "printf '%s\\n' 'Invalid Docker container reference' 1>&2; exit 64"
      }
      return command
    case .dockerLogs(let binary, let containerID, let lines):
      guard let runtime = DockerCommandPolicy.validatedRuntimeBinary(binary) else {
        return "printf '%s\\n' 'Unsupported Docker runtime' 1>&2; exit 64"
      }
      guard Self.sanitizeDockerContainerIdentifier(containerID) != nil else {
        return "printf '%s\\n' 'Invalid Docker container reference' 1>&2; exit 64"
      }
      guard let command = try? HardenedCommandBuilder.dockerLogs(
        binary: runtime,
        container: containerID,
        lines: lines
      ) else {
        return "printf '%s\\n' 'Invalid Docker log request' 1>&2; exit 64"
      }
      return command
    }
  }

  private static func validatedDockerAction(_ action: String) -> DockerCommandAction? {
    DockerCommandPolicy.validatedAction(action)
  }

  private static func sanitizeDockerContainerIdentifier(_ value: String) -> String? {
    DockerCommandPolicy.sanitizeContainerIdentifier(value)
  }
}

extension SSHCommand {
  func plan(
    timeout: TimeInterval,
    channel: SSHClient.CommandChannel = .ops,
    privilege: RemoteCommandPrivilege = .user,
    readOnly: Bool = false
  ) -> RemoteCommandPlan {
    RemoteCommandPlan.shell(
      raw,
      timeout: timeout,
      channel: RemoteCommandChannel(channel),
      privilege: privilege,
      readOnly: readOnly
    )
  }

  func directPlan(
    timeout: TimeInterval,
    privilege: RemoteCommandPrivilege = .user,
    readOnly: Bool = false
  ) -> RemoteCommandPlan {
    RemoteCommandPlan.direct(LoginShellPolicy.portableScript(raw), timeout: timeout, privilege: privilege, readOnly: readOnly)
  }
}

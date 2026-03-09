import Foundation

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
  case dockerList
  case dockerStats
  case dockerImages
  case dockerAction(action: String, containerID: String)
  case dockerLogs(containerID: String, lines: Int)

  var raw: String {
    switch self {
    case .detectDistro:
      return "cat /etc/os-release"
    case .fastPoll:
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[UPTIME]\\n';        cat /proc/uptime;
        printf '\\n[LOAD]\\n';        cat /proc/loadavg;
        printf '\\n[MEMINFO]\\n';     cat /proc/meminfo;
        printf '\\n[CPU_STAT]\\n';    cat /proc/stat;
        printf '\\n[NET_DEV]\\n';     cat /proc/net/dev;
        printf '\\n[IP_ADDR]\\n';     ip -o addr show;
        printf '\\n[IP_ROUTE]\\n';    ip route show default;
        printf '\\n[DISKSTATS]\\n';   cat /proc/diskstats;
        printf '\\n[DF]\\n';          df -B1 -PT 2>/dev/null;
        printf '\\n[THERMAL]\\n';     cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null || true;
        printf '\\n[NET_SPEED]\\n';   grep -H "" /sys/class/net/*/speed 2>/dev/null || true;
        """
    case .fastPollCore:
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[UPTIME]\\n';        cat /proc/uptime;
        printf '\\n[LOAD]\\n';        cat /proc/loadavg;
        printf '\\n[MEMINFO]\\n';     cat /proc/meminfo;
        printf '\\n[CPU_STAT]\\n';    cat /proc/stat;
        printf '\\n[NET_DEV]\\n';     cat /proc/net/dev;
        printf '\\n[DISKSTATS]\\n';   cat /proc/diskstats;
        """
    case .staticPoll:
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[IP_ADDR]\\n';     ip -o addr show;
        printf '\\n[IP_ROUTE]\\n';  ip route show default;
        printf '\\n[DF]\\n';        df -B1 -PT 2>/dev/null;
        printf '\\n[THERMAL]\\n';   cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null || true;
        printf '\\n[NET_SPEED]\\n'; grep -H "" /sys/class/net/*/speed 2>/dev/null || true;
        """
    case .slowPoll:
      return """
        printf '\\n[PUBLIC_IP]\\n';
        ip='';
        for url in https://api.ipify.org https://ipv4.icanhazip.com https://ifconfig.me/ip https://checkip.amazonaws.com; do
          [ -n "$ip" ] && break;
          if command -v curl >/dev/null 2>&1; then
            candidate=$(curl -4 -fsS --connect-timeout 2 --max-time 3 "$url" 2>/dev/null | tr -d '\\r\\n' | head -c 15);
          elif command -v wget >/dev/null 2>&1; then
            candidate=$(wget -4 -qO- --timeout=3 "$url" 2>/dev/null | tr -d '\\r\\n' | head -c 15);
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
      return """
        printf '[SERVICES]\\n';
        systemctl list-units --type=service --all --no-legend --no-pager || true;

        printf '\\n[SERVICES_FAILED]\\n';
        systemctl --failed --type=service --no-legend --no-pager || true;
        """
    case .recentJournal(let minutesBack):
      return """
        journalctl --since='-\(minutesBack) minutes' --output=json --no-pager --lines=400
        """
    case .serviceJournal(let unit, let lines):
      let sanitized = Self.sanitizeUnit(unit)
      return """
        journalctl -xeu '\(sanitized)' --no-pager --lines=\(max(1, lines))
        """
    case .capabilities:
      return """
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        set +e
        uname -r || true
        command -v lsblk >/dev/null 2>&1 && echo HAS_LSBLK || true
        lsblk -J >/dev/null 2>&1 && echo HAS_LSBLK_JSON || true
        ip -j addr >/dev/null 2>&1 && echo HAS_IP_JSON || true
        command -v iostat >/dev/null 2>&1 && echo HAS_SYSSTAT || true
        command -v sensors >/dev/null 2>&1 && echo HAS_SENSORS || true
        command -v nvme >/dev/null 2>&1 && echo HAS_NVME || true
        command -v ethtool >/dev/null 2>&1 && echo HAS_ETHTOOL || true
        docker info >/dev/null 2>&1 && echo HAS_DOCKER || true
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
            temp=$(cat "$zone/temp" 2>/dev/null || echo "0");
            echo "$name:$temp";
          fi
        done
        printf '\\n[CPU_TEMP]\\n';
        cat /sys/class/hwmon/hwmon*/temp*_input 2>/dev/null | head -1 || true;
        """
    case .keepAlive:
      return "echo ok"
    case .dockerList:
      return "docker ps -a --format '{{json .}}' 2>/dev/null"
    case .dockerStats:
      return "docker stats --no-stream --format '{{json .}}' 2>/dev/null"
    case .dockerImages:
      return "docker images --format '{{json .}}' 2>/dev/null"
    case .dockerAction(let action, let containerID):
      return "docker \(action) \(containerID) 2>&1"
    case .dockerLogs(let containerID, let lines):
      return "docker logs --tail \(lines) --timestamps \(containerID) 2>&1"
    }
  }

  /// Sanitizes a systemd unit name to prevent shell injection.
  /// Only allows alphanumerics, hyphens, underscores, dots, colons, and @ signs.
  private static func sanitizeUnit(_ name: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.@:"))
    return String(name.unicodeScalars.filter { allowed.contains($0) })
  }
}

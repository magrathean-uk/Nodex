import Foundation

public struct StorageHealthReport: Equatable, Sendable {
    public var findings: [LinuxMonitorFinding]

    public init(findings: [LinuxMonitorFinding]) {
        self.findings = findings
    }
}

public enum StorageHealthPolicy {
    public static var command: String {
        // Every source says when it could not be read (see ProbeState). The disks come from a listing, not a
        // glob, because zsh drops the whole loop when one pattern matches nothing.
        """
        set +e
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[DF]\\n'; df -B1 -PT 2>/dev/null || true
        printf '\\n[INODES]\\n'; df -PTi 2>/dev/null || true
        printf '\\n[SMART]\\n'
        command -v smartctl >/dev/null 2>&1 || command -v nvme >/dev/null 2>&1 || printf 'NODEX:no-tool\\n'
        for d in $(command ls /dev 2>/dev/null | grep -E '^(sd[a-z]+|nvme[0-9]+n[0-9]+)$'); do
          d="/dev/$d"
          printf 'DISK %s\\n' "$d"
          if command -v smartctl >/dev/null 2>&1; then LC_ALL=C smartctl -H "$d" 2>&1 | sed "s#^#$d: #"; fi
          if command -v nvme >/dev/null 2>&1 && printf '%s' "$d" | grep -q nvme; then LC_ALL=C nvme smart-log "$d" 2>&1 | sed "s#^#$d: #"; fi
        done
        printf '\\n[RAID]\\n'; if [ -e /proc/mdstat ]; then cat /proc/mdstat 2>/dev/null; else printf 'NODEX:absent\\n'; fi
        printf '\\n[ZFS]\\n'
        if command -v zpool >/dev/null 2>&1; then LC_ALL=C timeout 10 zpool status -x 2>&1
        elif grep -qw zfs /proc/filesystems 2>/dev/null; then printf 'NODEX:no-tool\\n'
        else printf 'NODEX:absent\\n'; fi
        printf '\\n[BTRFS]\\n'
        _nx_out=$(awk '$3 == "btrfs" && seen[$1]++ == 0 {print $2}' /proc/mounts 2>/dev/null)
        if [ -z "$_nx_out" ]; then printf 'NODEX:absent\\n'
        elif command -v btrfs >/dev/null 2>&1; then
          printf '%s\\n' "$_nx_out" | while IFS= read -r m; do
            printf 'FS %s\\n' "$m"; LC_ALL=C timeout 10 btrfs device stats "$m" 2>&1 </dev/null
          done
        else printf 'NODEX:no-tool\\n'; fi
        printf '\\n[FILESYSTEM]\\n'
        if dmesg >/dev/null 2>&1; then
          dmesg 2>/dev/null | grep -Ei 'ext4|xfs|btrfs|zfs|i/o error|filesystem error' | tail -n 60; printf 'NODEX:ok\\n'
        elif [ -n "$(journalctl -k -q -n 1 --no-pager 2>/dev/null)" ]; then
          journalctl -k -q --no-pager 2>/dev/null | grep -Ei 'ext4|xfs|btrfs|zfs|i/o error|filesystem error' | tail -n 60; printf 'NODEX:ok\\n'
        else printf 'NODEX:denied\\n'; fi
        """
    }

    /// The overview's list (Parsers.isPseudoFilesystem) plus read-only images, which are always 100% full.
    private static let ignoredFilesystems: Set<String> = [
        "tmpfs", "devtmpfs", "overlay", "squashfs", "proc", "sysfs",
        "cgroup", "cgroup2", "pstore", "debugfs", "tracefs", "securityfs",
        "configfs", "ramfs", "hugetlbfs", "autofs", "binfmt_misc", "mqueue",
        "devpts", "fusectl", "iso9660", "udf", "fuse.snapfuse", "efivarfs",
    ]

    public static func parse(_ raw: String) -> StorageHealthReport {
        let sections = splitSections(raw)
        var findings: [LinuxMonitorFinding] = []

        let space = usageRows(sections["DF"])
        for row in space.rows where row.percent >= 90 {
            findings.append(.init(title: "Low disk space", message: "\(row.mount) is \(row.percent)% full.", severity: row.percent >= 97 ? .critical : .warning))
        }
        if let gap = space.gap { findings.append(notChecked("Disk space", gap)) }

        // Btrfs and FAT have no fixed number of inodes that could run out; df prints a total of 0 for them.
        let inodes = usageRows(sections["INODES"], zeroTotalMeansNoLimit: true)
        for row in inodes.rows where row.percent >= 90 {
            findings.append(.init(title: "Low inode headroom", message: "\(row.mount) uses \(row.percent)% of inodes.", severity: row.percent >= 97 ? .critical : .warning))
        }
        if let gap = inodes.gap { findings.append(notChecked("Inodes", gap)) }

        findings += smartFindings(sections["SMART"] ?? "")

        let raid = sections["RAID"] ?? ""
        if raid.range(of: #"\[[U_]*_[U_]*\]"#, options: .regularExpression) != nil || raid.lowercased().contains("recovery") {
            findings.append(.init(title: "RAID degraded", message: "RAID state needs attention.", severity: .critical))
        } else if isBlank(raid) {
            findings.append(notChecked("RAID", "/proc/mdstat could not be read."))
        }

        findings += zfsFindings(sections["ZFS"] ?? "")
        findings += btrfsFindings(sections["BTRFS"] ?? "")

        let kernelLog = sections["FILESYSTEM"] ?? ""
        // A normal ext4 mount line carries the option "errors=remount-ro".
        if kernelLog.lowercased().replacingOccurrences(of: "errors=", with: "").contains("error") {
            findings.append(.init(title: "Filesystem errors", message: "Kernel log contains filesystem errors.", severity: .warning))
        } else if probeState(kernelLog) != .ok {
            findings.append(notChecked("Kernel log", "this login may not read it."))
        }

        return StorageHealthReport(findings: findings)
    }

    /// The volumes that count with their use, and what is missing from them: `gap` is nil when nothing is.
    private static func usageRows(
        _ section: String?, zeroTotalMeansNoLimit: Bool = false
    ) -> (rows: [(mount: String, percent: Int)], gap: String?) {
        var rows: [(mount: String, percent: Int)] = []
        var unreadable: [String] = []
        var wasRead = false
        for line in (section ?? "").split(separator: "\n").dropFirst() {
            // `df -i` has the same columns, with inodes instead of bytes.
            guard let fields = DFLineParser.parse(String(line)) else { continue }
            wasRead = true
            // The root of a container or of a system with a writable overlay is an overlay, and it can fill up.
            let type = fields.fsType.lowercased()
            let isIgnored = ignoredFilesystems.contains(type) && !(type == "overlay" && fields.mountPoint == "/")
            guard !isIgnored else { continue }
            if let percent = fields.usedPercent {
                rows.append((mount: fields.mountPoint, percent: percent))
            } else if !(zeroTotalMeansNoLimit && line.split(whereSeparator: \.isWhitespace)[2] == "0") {
                unreadable.append(fields.mountPoint)
            }
        }
        guard wasRead else { return (rows, "df gave no result.") }
        guard !unreadable.isEmpty else { return (rows, nil) }
        let more = unreadable.count > 3 ? " and \(unreadable.count - 3) more" : ""
        return (rows, "df gave no percentage for \(unreadable.prefix(3).joined(separator: ", "))\(more).")
    }

    /// Only a verdict line counts: smartctl also writes "failed" when it could not open the disk.
    private static func smartFindings(_ section: String) -> [LinuxMonitorFinding] {
        if probeState(section) == .noTool {
            return [notChecked("SMART", "smartctl and nvme are not installed.")]
        }
        var findings: [LinuxMonitorFinding] = []
        var disks: [String] = []
        var checked: Set<String> = []
        var denied: Set<String> = []
        for line in section.split(separator: "\n") {
            if line.hasPrefix("DISK ") {
                disks.append(String(line.dropFirst(5)))
                continue
            }
            guard let separator = line.range(of: ": ") else { continue }
            let disk = String(line[..<separator.lowerBound])
            let text = line[separator.upperBound...].lowercased()
            let failed: Bool
            if let verdict = value(in: text, after: "self-assessment test result") ?? value(in: text, after: "smart health status") {
                guard !verdict.isEmpty, !verdict.hasPrefix("unknown") else { continue }
                failed = !verdict.hasPrefix("passed") && !verdict.hasPrefix("ok")
            } else if let warning = value(in: text, after: "critical_warning") ?? value(in: text, after: "critical warning") {
                guard let bits = warning.hasPrefix("0x") ? Int(warning.dropFirst(2), radix: 16) : Int(warning) else { continue }
                failed = bits != 0
            } else {
                if text.contains("permission denied") { denied.insert(disk) }
                continue
            }
            checked.insert(disk)
            if failed {
                findings.append(.init(title: "SMART failure", message: String(line), severity: .critical))
            }
        }
        for disk in disks where !checked.contains(disk) {
            findings.append(notChecked("SMART", "\(disk): " + (denied.contains(disk) ? "this login may not open the disk." : "the disk gave no SMART verdict.")))
        }
        if disks.isEmpty, findings.isEmpty {
            findings.append(notChecked("SMART", "no SATA, SAS or NVMe disk was found."))
        }
        return findings
    }

    /// The text after "label :" on a line, trimmed; nil when the label is not there.
    private static func value(in text: String, after label: String) -> String? {
        guard let labelRange = text.range(of: label),
              let colon = text[labelRange.upperBound...].firstIndex(of: ":")
        else { return nil }
        return text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func zfsFindings(_ section: String) -> [LinuxMonitorFinding] {
        switch probeState(section) {
        case .absent: return []
        case .noTool: return [notChecked("ZFS pools", "zpool is not installed.")]
        default: break
        }
        let lower = section.lowercased()
        if lower.contains("all pools are healthy") || lower.contains("no pools available") { return [] }

        var findings: [LinuxMonitorFinding] = []
        var pool: String?
        for line in section.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("pool:") {
                pool = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
            } else if text.hasPrefix("state:"), let name = pool {
                let state = text.dropFirst(6).trimmingCharacters(in: .whitespaces)
                findings.append(.init(title: "ZFS pool needs attention", message: "\(name) is \(state).", severity: state == "ONLINE" ? .warning : .critical))
                pool = nil
            }
        }
        if findings.isEmpty {
            findings.append(notChecked("ZFS pools", lower.contains("permission denied") ? "this login may not read them." : "zpool gave no usable result."))
        }
        return findings
    }

    private static func btrfsFindings(_ section: String) -> [LinuxMonitorFinding] {
        switch probeState(section) {
        case .absent: return []
        case .noTool: return [notChecked("Btrfs devices", "the btrfs tool is not installed.")]
        default: break
        }
        var findings: [LinuxMonitorFinding] = []
        var filesystems: [String] = []
        var checked: Set<String> = []
        for line in section.split(separator: "\n") {
            if line.hasPrefix("FS ") {
                filesystems.append(String(line.dropFirst(3)))
                continue
            }
            // "[/dev/sda1].write_io_errs    0"
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let mount = filesystems.last, line.hasPrefix("["), line.contains("]."),
                  let last = parts.last, let count = Int(last)
            else { continue }
            checked.insert(mount)
            if count > 0 {
                findings.append(.init(title: "Btrfs device errors", message: "\(mount): \(parts.dropLast().joined(separator: " ")) is \(count).", severity: .warning))
            }
        }
        for mount in filesystems where !checked.contains(mount) {
            findings.append(notChecked("Btrfs devices", "\(mount): the error counters could not be read."))
        }
        if filesystems.isEmpty { findings.append(notChecked("Btrfs devices", "the server gave no result.")) }
        return findings
    }
}

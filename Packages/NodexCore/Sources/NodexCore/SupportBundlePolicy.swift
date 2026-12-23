import Foundation

public enum SupportBundleCommandBuilder {
    public static func archiveCommand(logLines: Int, includeDocker: Bool) throws -> String {
        let count = try BoundedRemoteInt.recentJournalLines(logLines).value
        let dockerBlock = includeDocker
            ? """
              if command -v docker >/dev/null 2>&1; then
                docker ps -a > "$d/docker-ps.txt" 2>&1 || true
                docker stats --no-stream > "$d/docker-stats.txt" 2>&1 || true
              elif command -v podman >/dev/null 2>&1; then
                podman ps -a > "$d/podman-ps.txt" 2>&1 || true
                podman stats --no-stream > "$d/podman-stats.txt" 2>&1 || true
              fi
              """
            : "true"

        // A subshell keeps `set -eu` and the EXIT trap out of the long-lived shell this is typed into, and
        // removes the temporary folder as soon as the bundle is done.
        return """
        (
        set -eu
        d="$(mktemp -d)"
        trap 'rm -rf "$d"' EXIT
        umask 077
        {
          printf 'generated_at='; date -u +%Y-%m-%dT%H:%M:%SZ
          printf 'kernel='; uname -a 2>/dev/null || true
          printf 'uptime='; cat /proc/uptime 2>/dev/null || true
        } > "$d/manifest.txt"
        cat /etc/os-release > "$d/os-release.txt" 2>&1 || true
        cat /proc/meminfo > "$d/meminfo.txt" 2>&1 || true
        df -hPT > "$d/df.txt" 2>&1 || true
        systemctl --failed --type=service --no-pager > "$d/systemd-failed.txt" 2>&1 || true
        journalctl --no-pager --lines=\(count) > "$d/journal.txt" 2>&1 || true
        \(dockerBlock)
        tar -czf "$d/nodex-support.tgz" -C "$d" .
        base64 < "$d/nodex-support.tgz"
        )
        """
    }
}

public struct SupportBundleAttachment: Equatable, Sendable {
    public var relativePath: String
    public var contents: String

    public init(relativePath: String, contents: String) {
        self.relativePath = relativePath
        self.contents = contents
    }
}

public enum SupportBundleAttachmentPolicy {
    public static func attachments(
        diagnosticsReport: String,
        actionTranscripts: [ActionTranscriptEntry]
    ) -> [SupportBundleAttachment] {
        [
            SupportBundleAttachment(
                relativePath: "nodex-local-diagnostics.txt",
                contents: diagnosticsReport
            ),
            SupportBundleAttachment(
                relativePath: "nodex-action-transcripts.txt",
                contents: renderActionTranscriptReport(actionTranscripts)
            )
        ]
    }

    public static func renderActionTranscriptReport(_ entries: [ActionTranscriptEntry]) -> String {
        guard !entries.isEmpty else { return "No action transcripts recorded.\n" }
        return entries.map { entry in
            """
            \(ActionTranscriptFormatter.renderLine(entry))
            command: \(entry.command)
            summary: \(entry.summary)
            evidence: \(entry.evidence)
            """
        }.joined(separator: "\n\n") + "\n"
    }
}

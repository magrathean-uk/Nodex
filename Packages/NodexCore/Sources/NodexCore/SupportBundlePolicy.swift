import Foundation

public enum SupportBundleCommandBuilder {
    /// System facts, packed on the server. The journal is not among them: an archive cannot be redacted on the
    /// device, so `journalCommand` reads it as text.
    public static func archiveCommand(includeDocker: Bool) -> String {
        let dockerBlock = includeDocker
            ? """
              export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin"
              rt=
              if command -v docker >/dev/null 2>&1; then rt=docker
              elif command -v podman >/dev/null 2>&1; then rt=podman
              elif [ -x /usr/local/bin/docker ]; then rt=/usr/local/bin/docker; fi
              if [ -n "$rt" ]; then
                "$rt" ps -a > "$d/data/${rt##*/}-ps.txt" 2>&1 || true
                "$rt" stats --no-stream > "$d/data/${rt##*/}-stats.txt" 2>&1 || true
              fi
              """
            : "true"

        // A subshell keeps `set -eu` and the EXIT trap out of the long-lived shell this is typed into, and
        // removes the temporary folder as soon as the bundle is done. The archive is written beside the packed
        // folder: tar fails when its own output changes the folder it reads.
        return """
        (
        set -eu
        d="$(mktemp -d)"
        trap 'rm -rf "$d"' EXIT
        umask 077
        mkdir "$d/data"
        {
          printf 'generated_at='; date -u +%Y-%m-%dT%H:%M:%SZ
          printf 'kernel='; uname -a 2>/dev/null || true
          printf 'uptime='; cat /proc/uptime 2>/dev/null || true
        } > "$d/data/manifest.txt"
        cat /etc/os-release > "$d/data/os-release.txt" 2>&1 || true
        cat /proc/meminfo > "$d/data/meminfo.txt" 2>&1 || true
        df -hPT > "$d/data/df.txt" 2>&1 || true
        systemctl --failed --type=service --no-pager > "$d/data/systemd-failed.txt" 2>&1 || true
        \(dockerBlock)
        tar -czf "$d/nodex-support.tgz" -C "$d/data" .
        base64 < "$d/nodex-support.tgz"
        )
        """
    }

    /// The newest journal lines, with the error text in their place when the account cannot read them.
    public static func journalCommand(logLines: Int) throws -> String {
        let count = try BoundedRemoteInt.recentJournalLines(logLines).value
        return "SYSTEMD_COLORS=0 journalctl --no-pager --lines=\(count) 2>&1 || true"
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
    /// `journal` is the raw text from the server, nil when the user left it out. It passes both redactors here,
    /// so no caller can attach it unredacted.
    public static func attachments(
        diagnosticsReport: String,
        actionTranscripts: [ActionTranscriptEntry],
        journal: String? = nil
    ) -> [SupportBundleAttachment] {
        var attachments = [
            SupportBundleAttachment(
                relativePath: "nodex-local-diagnostics.txt",
                contents: diagnosticsReport
            ),
            SupportBundleAttachment(
                relativePath: "nodex-action-transcripts.txt",
                contents: renderActionTranscriptReport(actionTranscripts)
            )
        ]
        if let journal {
            let redacted = RedactionPolicy.redact(RedactionLogic.redactedSSHLogMessage(journal))
            let isEmpty = redacted.allSatisfy(\.isWhitespace)
            attachments.append(
                SupportBundleAttachment(
                    relativePath: "nodex-server-journal.txt",
                    contents: isEmpty ? "The server returned no journal lines.\n" : redacted
                )
            )
        }
        return attachments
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

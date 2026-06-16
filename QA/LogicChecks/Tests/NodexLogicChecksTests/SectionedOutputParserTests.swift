import Foundation
import Testing

@testable import NodexLogicChecks

/// Regression guards for `SectionedOutputParser`, which splits marker-delimited
/// SSH command output into named sections.
///
/// The headline regression: `systemctl --output=json` emits the whole unit
/// list as a SINGLE line `[{"unit":...},...]`. The old splitter treated any
/// line starting with `[` and ending with `]` as a `[SECTION]` header, so that
/// JSON line was swallowed as a header and the SERVICES body came out empty —
/// the Services tab showed nothing on every modern systemd host (≥246, where
/// the JSON path is preferred). These tests lock in that JSON arrays are
/// section CONTENT, while real uppercase `[NAME]` markers remain headers.
struct SectionedOutputParserTests {

    // MARK: - The bug

    @Test func singleLineJSONArrayIsContentNotHeader() {
        let raw = """
        [SERVICES]
        [{"unit":"nginx.service","load":"loaded","active":"active","sub":"running","description":"nginx"},{"unit":"ssh.service","load":"loaded","active":"active","sub":"running","description":"OpenBSD Secure Shell server"}]

        [SERVICES_FAILED]
        [{"unit":"nodex-broken.service","load":"loaded","active":"failed","sub":"failed","description":"broken"}]
        """
        let sections = SectionedOutputParser.split(raw)

        // SERVICES must contain the JSON array, not be empty.
        let services = sections["SERVICES"] ?? ""
        #expect(services.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[{"))
        #expect(services.contains("nginx.service"))
        #expect(services.contains("ssh.service"))

        let failed = sections["SERVICES_FAILED"] ?? ""
        #expect(failed.contains("nodex-broken.service"))

        // No bogus section keys created from JSON object contents.
        #expect(!sections.keys.contains { $0.hasPrefix("{") })
    }

    @Test func emptyJSONArrayIsContentNotHeader() {
        // `systemctl --failed --output=json` on a healthy host returns `[]`.
        let raw = """
        [SERVICES_FAILED]
        []
        """
        let sections = SectionedOutputParser.split(raw)
        #expect(sections["SERVICES_FAILED"]?.trimmingCharacters(in: .whitespacesAndNewlines) == "[]")
        #expect(sections.count == 1)
    }

    // MARK: - Real headers still work

    @Test func uppercaseTokensAreHeaders() {
        let tokens = [
            "SERVICES", "SERVICES_FAILED", "DF", "INODES", "CPU1", "CPU2", "MEM",
            "DISK", "PORTS", "HTTP", "GPU", "IP_ADDR", "NET_SPEED", "IP_ROUTE",
            "THERMAL", "FAILED", "PROMETHEUS", "GLANCES", "NETDATA", "SMART", "RAID",
        ]
        for token in tokens {
            #expect(SectionedOutputParser.isSectionHeader(Substring("[\(token)]")), "[\(token)] should be a header")
        }
    }

    @Test func plainTextSectionsParse() {
        let raw = """
        [DF]
        Filesystem 1-blocks Used Available Capacity Mounted-on
        /dev/sda1 1000 370 630 37% /
        [MEM]
        MemTotal: 16384000 kB
        MemAvailable: 4096000 kB
        """
        let sections = SectionedOutputParser.split(raw)
        #expect(sections["DF"]?.contains("/dev/sda1") == true)
        #expect(sections["MEM"]?.contains("MemAvailable") == true)
    }

    @Test func textServicesSectionStillSplits() {
        // Older systemd (no --output=json) falls back to plain text; those
        // lines start with the unit name, never `[`, so they stay as content.
        let raw = """
        [SERVICES]
        nginx.service loaded active running A high performance web server
        ssh.service loaded active running OpenBSD Secure Shell server
        [SERVICES_FAILED]
        nodex-broken.service loaded failed failed broken
        """
        let sections = SectionedOutputParser.split(raw)
        #expect(sections["SERVICES"]?.contains("nginx.service") == true)
        #expect(sections["SERVICES_FAILED"]?.contains("nodex-broken.service") == true)
    }

    // MARK: - Non-headers

    @Test func nonHeaderLinesAreNotMistaken() {
        #expect(!SectionedOutputParser.isSectionHeader(Substring("[]")))
        #expect(!SectionedOutputParser.isSectionHeader(Substring("[{\"unit\":\"x\"}]")))
        #expect(!SectionedOutputParser.isSectionHeader(Substring("[lowercase]")))
        #expect(!SectionedOutputParser.isSectionHeader(Substring("[Mixed_Case]")))
        #expect(!SectionedOutputParser.isSectionHeader(Substring("[a, b, c]")))
        #expect(!SectionedOutputParser.isSectionHeader(Substring("not a header")))
        #expect(!SectionedOutputParser.isSectionHeader(Substring("[SERVICES")))
    }
}

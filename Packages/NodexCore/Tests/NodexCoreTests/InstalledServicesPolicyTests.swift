import Testing
@testable import NodexCore

/// systemd forgets a stopped unit that nothing refers to, so the list is completed from the installed unit files.
struct InstalledServicesPolicyTests {
    @Test func aStoppedServiceThatLeftMemoryIsStillFound() {
        let units = InstalledServicesPolicy.unlisted(
            unitFiles: """
            backup.service    disabled  enabled
            nginx.service     enabled   enabled
            old.service       masked
            """,
            links: "old.service /dev/null",
            listed: ["nginx.service"])
        #expect(units == [
            InstalledServiceUnit(name: "backup.service", isMasked: false),
            InstalledServiceUnit(name: "old.service", isMasked: true),
        ])
    }

    /// Older versions of systemd print an alias like a unit of its own; it must not read as a stopped service.
    @Test func aliasesAndTemplatesAreNoServicesOfTheirOwn() {
        let units = InstalledServicesPolicy.unlisted(
            unitFiles: """
            dbus-org.freedesktop.login1.service alias -
            getty@.service enabled enabled
            linked.service linked enabled
            report@daily.service enabled enabled
            sshd.service enabled enabled
            """,
            links: """
            sshd.service /lib/systemd/system/ssh.service
            linked.service /opt/example/linked.service
            report@daily.service /etc/systemd/system/report@.service
            """,
            listed: ["ssh.service"])
        #expect(units.map(\.name) == ["linked.service", "report@daily.service"])
    }

    @Test func otherTextAddsNothing() {
        let units = InstalledServicesPolicy.unlisted(
            unitFiles: "Failed to list unit files: Connection timed out\n0 unit files listed.\n$(reboot).service enabled\n",
            links: "", listed: [])
        #expect(units.isEmpty)
    }
}

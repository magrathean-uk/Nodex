import Testing
@testable import NodexCore

struct SystemdServiceDetailsPolicyTests {
    @Test
    func parsesSystemctlShowOutputIntoStructuredFacts() {
        let raw = """
        Id=nginx.service
        Description=A high performance web server
        LoadState=loaded
        ActiveState=active
        SubState=running
        UnitFileState=enabled
        Result=success
        MainPID=1234
        ExecMainStatus=0
        ExecMainCode=0
        FragmentPath=/usr/lib/systemd/system/nginx.service
        User=www-data
        ActiveEnterTimestamp=Sat 2026-05-31 12:00:00 UTC
        ExecMainStartTimestamp=Sat 2026-05-31 11:59:59 UTC
        ExecMainExitTimestamp=
        """

        let details = SystemdServiceDetailsPolicy.parse(raw)

        #expect(details?.unit == "nginx.service")
        #expect(details?.description == "A high performance web server")
        #expect(details?.unitFileState == "enabled")
        #expect(details?.result == "success")
        #expect(details?.mainPID == 1234)
        // The main process still runs, so nothing has exited yet.
        #expect(details?.exitSummary == nil)
        #expect(details?.fragmentPath == "/usr/lib/systemd/system/nginx.service")
        #expect(details?.user == "www-data")
        #expect(details?.execMainExitTimestamp == nil)
    }

    /// `systemctl show` prints the signal code as a number.
    @Test(arguments: [
        ("1", "0", "exited (0)"), ("1", "203", "exited (203)"), ("2", "15", "killed (signal 15)"),
        ("3", "11", "dumped (signal 11)"), ("odd", "0", "odd (0)"),
    ])
    func namesHowTheMainProcessEnded(code: String, status: String, shown: String) {
        let raw = """
        Id=nginx.service
        LoadState=loaded
        ActiveState=inactive
        SubState=dead
        ExecMainStatus=\(status)
        ExecMainCode=\(code)
        """
        #expect(SystemdServiceDetailsPolicy.parse(raw)?.exitSummary == shown)
    }

    @Test
    func returnsNilWhenRequiredFieldsAreMissing() {
        let raw = """
        Description=nginx
        LoadState=loaded
        ActiveState=active
        """

        #expect(SystemdServiceDetailsPolicy.parse(raw) == nil)
    }
}

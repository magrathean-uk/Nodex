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
        ExecMainCode=exited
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
        #expect(details?.execMainStatus == 0)
        #expect(details?.execMainCode == "exited")
        #expect(details?.fragmentPath == "/usr/lib/systemd/system/nginx.service")
        #expect(details?.user == "www-data")
        #expect(details?.execMainExitTimestamp == nil)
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

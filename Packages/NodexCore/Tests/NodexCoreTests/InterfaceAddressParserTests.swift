import Testing

@testable import NodexCore

struct InterfaceAddressParserTests {
    typealias Addresses = InterfaceAddressParser.Addresses

    @Test func dualStackInterfaceShowsItsGlobalAddresses() {
        let raw = """
            1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever preferred_lft forever
            1: lo    inet6 ::1/128 scope host \\       valid_lft forever preferred_lft forever
            2: eth0    inet 192.0.2.10/24 brd 192.0.2.255 scope global eth0\\       valid_lft forever preferred_lft forever
            2: eth0    inet 192.0.2.99/24 brd 192.0.2.255 scope global secondary eth0:1\\       valid_lft forever
            2: eth0    inet6 2001:db8::7/64 scope global temporary dynamic \\       valid_lft 600sec preferred_lft 300sec
            2: eth0    inet6 2001:db8::10/64 scope global dynamic mngtmpaddr \\       valid_lft 600sec preferred_lft 300sec
            2: eth0    inet6 fe80::1/64 scope link \\       valid_lft forever preferred_lft forever
            """
        let addresses = InterfaceAddressParser.primaryAddresses(raw)
        #expect(addresses["lo"] == Addresses(ipv4: "127.0.0.1", ipv6: "::1"))
        #expect(addresses["eth0"] == Addresses(ipv4: "192.0.2.10", ipv6: "2001:db8::10"))
    }

    @Test func lesserAddressesStandInWhenThereIsNothingBetter() {
        let raw = """
            3: wg0    inet 192.0.2.1 peer 192.0.2.2/32 scope global wg0\\       valid_lft forever
            4: eth1    inet6 fe80::2/64 scope link \\       valid_lft forever
            5: eth2    inet6 2001:db8::3/64 scope global deprecated \\       valid_lft 60sec preferred_lft 0sec
            5: eth2    inet6 fe80::3/64 scope link \\       valid_lft forever
            """
        let addresses = InterfaceAddressParser.primaryAddresses(raw)
        #expect(addresses["wg0"] == Addresses(ipv4: "192.0.2.1"))
        #expect(addresses["eth1"] == Addresses(ipv6: "fe80::2"))
        #expect(addresses["eth2"] == Addresses(ipv6: "2001:db8::3"))
    }

    /// A usage error is no answer, never an interface without addresses.
    @Test func unreadableOutputGivesNothing() {
        let raw = """
            Option "-color=never" is unknown, try "ip -help".
            sh: ip: not found
            2: eth0 link/ether 02:00:00:00:00:01 brd ff:ff:ff:ff:ff:ff
            """
        #expect(InterfaceAddressParser.primaryAddresses(raw).isEmpty)
    }
}

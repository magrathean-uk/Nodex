import Testing
@testable import NodexCore

@Suite("CapabilityProbeParser")
struct CapabilityProbeParserTests {
    /// Output shape of the `.capabilities` probe on a full-featured Debian host with Docker needing sudo.
    private static let fullProbe = """
        6.1.0-18-amd64
        HAS_LSBLK
        HAS_LSBLK_JSON
        HAS_IP_JSON
        HAS_SYSTEMCTL
        HAS_JOURNALCTL
        HAS_SUDO
        PASSWORDLESS_SUDO
        PACKAGE_MANAGER=apt
        HAS_SYSSTAT
        HAS_SENSORS
        HAS_NVME
        HAS_ETHTOOL
        HAS_TMUX
        TMUX_WORKS
        HAS_DOCKER
        IS_PODMAN
        DOCKER_NEEDS_SUDO

        """

    @Test
    func fullProbeSetsEveryFlag() {
        let caps = CapabilityProbeParser.parse(Self.fullProbe)
        #expect(caps.kernel == "6.1.0-18-amd64")
        #expect(caps.hasLsblk)
        #expect(caps.hasLsblkJSON)
        #expect(caps.hasIPJSON)
        #expect(caps.hasSystemctl)
        #expect(caps.hasJournalctl)
        #expect(caps.hasSudo)
        #expect(caps.passwordlessSudo)
        #expect(caps.packageManager == "apt")
        #expect(caps.hasSysstat)
        #expect(caps.hasSensors)
        #expect(caps.hasNvme)
        #expect(caps.hasEthtool)
        #expect(caps.hasTmux)
        #expect(caps.tmuxWorks)
        #expect(caps.hasDocker)
        #expect(caps.dockerNeedsSudo)
        #expect(caps.isPodman)
    }

    @Test
    func lsblkWithoutJSONDoesNotSetJSONFlag() {
        let caps = CapabilityProbeParser.parse("5.15.0\nHAS_LSBLK\n")
        #expect(caps.hasLsblk)
        #expect(!caps.hasLsblkJSON)
    }

    @Test
    func lsblkJSONAloneDoesNotImplyPlainLsblk() {
        let caps = CapabilityProbeParser.parse("5.15.0\nHAS_LSBLK_JSON\n")
        #expect(caps.hasLsblkJSON)
        #expect(!caps.hasLsblk)
    }

    @Test
    func minimalHostSetsNothingButKernel() {
        var expected = ParsedCapabilities()
        expected.kernel = "4.19.0"
        #expect(CapabilityProbeParser.parse("4.19.0\n") == expected)
    }

    @Test
    func tmuxWorksImpliesTmuxAndPasswordlessSudoImpliesSudo() {
        let caps = CapabilityProbeParser.parse("TMUX_WORKS\nPASSWORDLESS_SUDO\n")
        #expect(caps.hasTmux && caps.tmuxWorks)
        #expect(caps.hasSudo && caps.passwordlessSudo)
    }

    @Test
    func markersAreMatchedExactlyNotByPrefix() {
        let caps = CapabilityProbeParser.parse("HAS_DOCKERISH\nHAS_SUDOERS\nIS_PODMAN_X\nTMUX_WORKS_NOT\n")
        #expect(!caps.hasDocker && !caps.hasSudo && !caps.isPodman && !caps.tmuxWorks && !caps.hasTmux)
        #expect(caps.kernel == "IS_PODMAN_X")
    }

    @Test
    func packageManagerKeepsItsValueAndUnknownValuesPass() {
        #expect(CapabilityProbeParser.parse("PACKAGE_MANAGER=dnf\n").packageManager == "dnf")
        #expect(CapabilityProbeParser.parse("PACKAGE_MANAGER=apk\n").packageManager == "apk")
        #expect(CapabilityProbeParser.parse("PACKAGE_MANAGER\n").packageManager == nil)
    }

    @Test
    func surroundingWhitespaceAndCRLFAreTolerated() {
        let caps = CapabilityProbeParser.parse("  6.8.0  \r\n HAS_LSBLK_JSON \r\nHAS_LSBLK\r\n")
        #expect(caps.kernel == "6.8.0")
        #expect(caps.hasLsblk && caps.hasLsblkJSON)
    }
}

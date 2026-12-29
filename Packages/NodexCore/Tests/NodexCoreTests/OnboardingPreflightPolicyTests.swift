import XCTest

@testable import NodexCore

final class OnboardingPreflightPolicyTests: XCTestCase {
    func testTmuxRequirementBlocksWhenRemoteProbeFails() {
        let report = OnboardingPreflightPolicy.report(
            capabilities: OnboardingPreflightCapabilities(hasTmux: true, tmuxWorks: false),
            tmuxEnabled: true,
            hasSudoPassword: false,
            passwordlessSudo: false
        )

        XCTAssertEqual(report.blockingItem?.message, "tmux workspace is on, but tmux could not start on this server.")
        XCTAssertEqual(report.items.first?.severity, .warning)
        XCTAssertEqual(
            report.items.first?.message,
            "tmux workspace is on, but tmux could not start on this server."
        )
    }

    func testDockerSudoRequirementWarnsWhenNoPrivilegePathSaved() {
        let report = OnboardingPreflightPolicy.report(
            capabilities: OnboardingPreflightCapabilities(hasDocker: true, dockerNeedsSudo: true),
            tmuxEnabled: false,
            hasSudoPassword: false,
            passwordlessSudo: false
        )

        XCTAssertFalse(report.items.isEmpty)
        XCTAssertNil(report.blockingItem)
        XCTAssertTrue(
            report.items.contains {
                $0.message == "Container actions will need sudo. Save a sudo password now or use passwordless sudo."
            }
        )
    }

    func testMissingDockerAndSensorsExplainReadOnlyGaps() {
        let report = OnboardingPreflightPolicy.report(
            capabilities: OnboardingPreflightCapabilities(
                hasSensors: false,
                hasDocker: false
            ),
            tmuxEnabled: false,
            hasSudoPassword: false,
            passwordlessSudo: false
        )

        XCTAssertTrue(
            report.items.contains {
                $0.message == "Container status is unavailable until Docker or Podman is installed."
            }
        )
        XCTAssertTrue(
            report.items.contains {
                $0.message == "lm-sensors is not installed. The CPU temperature then comes from the kernel, if it reports one."
            }
        )
    }

    /// The poll also reads thermal zones and hwmon, which this check knows nothing about. So the message is about the
    /// missing tool alone and promises neither a temperature nor its absence.
    func testMissingLmSensorsPromisesNoMissingTemperature() {
        func messages(hasSensors: Bool) -> [String] {
            OnboardingPreflightPolicy.report(
                capabilities: OnboardingPreflightCapabilities(hasSensors: hasSensors),
                tmuxEnabled: false, hasSudoPassword: false, passwordlessSudo: false
            )
            .items.map { $0.message.lowercased() }.filter { $0.contains("temperature") || $0.contains("lm-sensors") }
        }
        XCTAssertEqual(messages(hasSensors: true), [])
        let missing = messages(hasSensors: false)
        XCTAssertEqual(missing.count, 1)
        for promise in ["hidden", "until", "unavailable", "will not", "no temperature"] {
            XCTAssertFalse(missing.contains { $0.contains(promise) }, promise)
        }
    }

    func testMissingSystemdAndJournalWarnAboutCoreBlindSpots() {
        let report = OnboardingPreflightPolicy.report(
            capabilities: OnboardingPreflightCapabilities(
                hasSystemctl: false,
                hasJournalctl: false
            ),
            tmuxEnabled: false,
            hasSudoPassword: false,
            passwordlessSudo: false
        )

        XCTAssertTrue(
            report.items.contains {
                $0.message == "Service status is unavailable until systemctl is present on the host."
            }
        )
        XCTAssertTrue(
            report.items.contains {
                $0.message == "Journal search is unavailable until journalctl is present on the host."
            }
        )
    }

    func testPasswordlessSudoReadyMessageCoversPrivilegedTools() {
        let report = OnboardingPreflightPolicy.report(
            capabilities: OnboardingPreflightCapabilities(
                hasSystemctl: true,
                hasJournalctl: true,
                hasSudo: true,
                passwordlessSudo: true,
                hasDocker: true,
                dockerNeedsSudo: true,
            ),
            tmuxEnabled: false,
            hasSudoPassword: false,
            passwordlessSudo: true
        )

        XCTAssertFalse(
            report.items.contains {
                $0.message.contains("Container actions will need sudo")
            }
        )
    }

    /// Monitoring does not depend on the distribution, so an unlisted one informs and never blocks.
    func testUnlistedDistributionIsInformationOnly() throws {
        let report = OnboardingPreflightPolicy.report(
            capabilities: OnboardingPreflightCapabilities(hasDocker: true),
            tmuxEnabled: false,
            hasSudoPassword: false,
            passwordlessSudo: false,
            unlistedDistro: "Alpine Linux"
        )

        let item = try XCTUnwrap(report.items.first)
        XCTAssertEqual(item.message, "Alpine Linux is not tested with Nodex. Some features may be missing.")
        XCTAssertEqual(item.severity, .info)
        XCTAssertNil(report.blockingItem)
    }

    func testHealthyServerIncludesReadySummary() {
        let report = OnboardingPreflightPolicy.report(
            capabilities: OnboardingPreflightCapabilities(
                hasSystemctl: true,
                hasJournalctl: true,
                hasSensors: true,
                hasDocker: true,
                hasTmux: true,
                tmuxWorks: true
            ),
            tmuxEnabled: true,
            hasSudoPassword: true,
            passwordlessSudo: false
        )

        XCTAssertFalse(report.items.contains { $0.severity == .warning })
        XCTAssertEqual(report.items.first?.severity, .ready)
        XCTAssertEqual(report.items.first?.message, "Server checks look good for first sync.")
    }
}

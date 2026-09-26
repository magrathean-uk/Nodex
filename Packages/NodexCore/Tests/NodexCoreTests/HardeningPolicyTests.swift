import Foundation
import Testing
@testable import NodexCore

struct HardeningPolicyTests {
    @Test
    func systemdValidationFailsClosed() {
        #expect((try? SystemdUnitName("sshd.service", requireService: true))?.rawValue == "sshd.service")
        #expect((try? SystemdUnitName("sshd.service;reboot", requireService: true)) == nil)
        #expect((try? SystemdUnitName("-sshd.service", requireService: true)) == nil)
    }

    @Test
    func dockerRuntimeAndContainerValidationRejectMutation() {
        #expect(DockerCommandPolicy.validatedRuntimeBinary("docker") == .docker)
        #expect(DockerCommandPolicy.validatedRuntimeBinary("docker;touch /tmp/pwned") == nil)
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("web_01.prod") == "web_01.prod")
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("web_01;rm") == nil)
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("-web_01") == nil)
    }

    @Test
    func boundedOutputBufferAppliesHardLimit() {
        var buffer = BoundedOutputBuffer(maxBytes: 5)
        buffer.append(Array("hello-world".utf8))
        let result = buffer.result()
        #expect(result.byteCount == 5)
        #expect(result.wasTruncated)
        #expect(result.text.contains("hello"))
        #expect(result.text.contains("truncated"))
    }

    @Test
    func boundedOutputBufferDecodesInvalidBytesWithoutDiscardingFollowingOutput() {
        var buffer = BoundedOutputBuffer(maxBytes: 16)
        buffer.append([0xFF, 0x68, 0x69])

        let result = buffer.result()

        #expect(result.byteCount == 3)
        #expect(result.text.contains("\u{FFFD}"))
        #expect(result.text.hasSuffix("hi"))
    }

    @Test
    func boundedOutputBufferMarksScalarCutByByteLimit() {
        var buffer = BoundedOutputBuffer(maxBytes: 3)
        buffer.append(Array("😀".utf8))

        let result = buffer.result()

        #expect(result.byteCount == 3)
        #expect(result.wasTruncated)
        #expect(result.text.hasPrefix("\u{FFFD}"))
        #expect(result.text.contains("truncated"))
    }

    @Test
    func incrementalUTF8DecoderReconstructsScalarSplitAcrossChunks() {
        var decoder = IncrementalUTF8Decoder()
        let bytes = Array("A😀B".utf8)

        let first = decoder.decode(Array(bytes[...2]))
        let second = decoder.decode(Array(bytes[3...]))

        #expect(first == "A")
        #expect(second == "😀B")
    }

    @Test
    func pollingCadencePolicyBacksOffForLowPowerAndBackground() {
        let active = PollingPolicyInput(serverPollIntervalSeconds: 2, lowPowerMode: true, sceneActive: true)
        #expect(PollingCadencePolicy.coreInterval(active) >= 5)

        let background = PollingPolicyInput(
            serverPollIntervalSeconds: 2,
            lowPowerMode: false,
            sceneActive: false
        )
        #expect(PollingCadencePolicy.coreInterval(background) >= 30)
        #expect(PollingCadencePolicy.featureInterval(.publicIP, input: background) == nil)
    }

    @Test
    func metricPersistenceDebouncesStableSamples() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = MetricPersistenceSnapshot(
            cpuUsage: 40,
            memoryUsage: 55,
            diskUsage: 70,
            networkRxBytes: 1_000,
            networkTxBytes: 2_000
        )
        let smallChange = MetricPersistenceSnapshot(
            cpuUsage: 40.3,
            memoryUsage: 55.4,
            diskUsage: 70.2,
            networkRxBytes: 1_100,
            networkTxBytes: 2_300
        )
        #expect(
            !MetricPersistencePolicy.shouldPersist(
                now: now.addingTimeInterval(12),
                lastPersistedAt: now,
                current: smallChange,
                previous: previous
            )
        )
        #expect(
            MetricPersistencePolicy.shouldPersist(
                now: now.addingTimeInterval(65),
                lastPersistedAt: now,
                current: smallChange,
                previous: previous
            )
        )
    }

    @Test
    func redactionAndEntitlementPolicyProtectSensitivePaths() {
        let scrubbed = RedactionPolicy.redact(
            "password=secret ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM2bxG7NOQF2W6m0u7S4qR9P1t4kN6k4O5pA7l1x SHA256:ABCDEF1234567890abcdef1234567890"
        )
        #expect(scrubbed.contains("[REDACTED]"))
        #expect(scrubbed.contains("[REDACTED SSH PUBLIC KEY]"))
        #expect(scrubbed.contains("SHA256:[REDACTED]"))

        let locked = EntitlementSnapshot(premiumUnlocked: false)
        #expect(EntitlementActionPolicy.isAllowed(.dockerRead, entitlement: locked))
        #expect(!EntitlementActionPolicy.isAllowed(.dockerMutate, entitlement: locked))
        #expect((try? ActionAuthorizationGuard(entitlement: locked).require(.dockerMutate)) == nil)
    }
}

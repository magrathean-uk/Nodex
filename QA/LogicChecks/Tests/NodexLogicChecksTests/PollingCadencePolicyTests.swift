import Foundation
import Testing
@testable import NodexLogicChecks

/// `PollingCadencePolicy` had only 3 sanity asserts in `HardeningPolicyTests`.
/// The policy drives every poll cadence in the app — thermal throttling, low
/// power mode, scene background, latency-adaptive factors, and per-feature
/// visibility gates. Each axis below is a regression guard against silent
/// changes to the cadence contract.
struct PollingCadencePolicyTests {

    // MARK: - coreInterval

    @Test func coreIntervalRespectsMinimumIntervalFloor() {
        // serverPollIntervalSeconds=1 with minimumInterval=2 → base clamps up.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 1, minimumInterval: 2)
        #expect(PollingCadencePolicy.coreInterval(input) == 2)
    }

    @Test func coreIntervalLatencyBackoffNeverDropsBelowUserBase() {
        // Base 30s on a slow link: the 12s active cap must not shorten it.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 30, lastPingLatency: 1.5)
        #expect(PollingCadencePolicy.coreInterval(input) >= 30)
        let bg = PollingPolicyInput(serverPollIntervalSeconds: 90, lastPingLatency: 1.5, sceneActive: false)
        #expect(PollingCadencePolicy.coreInterval(bg) >= 90)
    }

    @Test func coreIntervalPassesThroughWhenAboveMinimum() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 5, minimumInterval: 2)
        #expect(PollingCadencePolicy.coreInterval(input) == 5)
    }

    @Test func coreIntervalNominalThermalDoesNotRaiseFloor() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 3, thermalState: .nominal)
        #expect(PollingCadencePolicy.coreInterval(input) == 3)
    }

    @Test func coreIntervalFairThermalDoesNotRaiseFloor() {
        // `.fair` is intentionally treated as nominal — only `.serious` and
        // `.critical` should kick in throttling.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 3, thermalState: .fair)
        #expect(PollingCadencePolicy.coreInterval(input) == 3)
    }

    @Test func coreIntervalSeriousThermalRaisesTo6() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 3, thermalState: .serious)
        #expect(PollingCadencePolicy.coreInterval(input) == 6)
    }

    @Test func coreIntervalSeriousThermalDoesNotLowerFasterPolls() {
        // Already 8s poll — `.serious` floor is 6, must not drop below 8.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 8, thermalState: .serious)
        #expect(PollingCadencePolicy.coreInterval(input) == 8)
    }

    @Test func coreIntervalCriticalThermalRaisesTo10() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 3, thermalState: .critical)
        #expect(PollingCadencePolicy.coreInterval(input) == 10)
    }

    @Test func coreIntervalCriticalThermalDoesNotLowerFasterPolls() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 15, thermalState: .critical)
        #expect(PollingCadencePolicy.coreInterval(input) == 15)
    }

    @Test func coreIntervalLowPowerRaisesTo5() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, lowPowerMode: true)
        #expect(PollingCadencePolicy.coreInterval(input) == 5)
    }

    @Test func coreIntervalLowPowerDoesNotLowerFasterPolls() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 8, lowPowerMode: true)
        #expect(PollingCadencePolicy.coreInterval(input) == 8)
    }

    @Test func coreIntervalSceneInactiveRaisesTo30() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, sceneActive: false)
        #expect(PollingCadencePolicy.coreInterval(input) == 30)
    }

    @Test func coreIntervalSceneInactiveDoesNotLowerSlowerPolls() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 60, sceneActive: false)
        #expect(PollingCadencePolicy.coreInterval(input) == 60)
    }

    @Test func coreIntervalLatencyAtBoundaryDoesNotApplyFactor() {
        // Strict `> 0.4` — exactly 0.4 must NOT trigger the latency factor.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, lastPingLatency: 0.4)
        #expect(PollingCadencePolicy.coreInterval(input) == 2)
    }

    @Test func coreIntervalModerateLatencyAppliesOnePointFiveFactor() {
        // 0.5 latency → 1.5x factor: base 2 → 3.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, lastPingLatency: 0.5)
        #expect(PollingCadencePolicy.coreInterval(input) == 3)
    }

    @Test func coreIntervalHighLatencyAppliesTwoXFactor() {
        // 1.5 latency → 2.0x factor: base 4 → 8.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 4, lastPingLatency: 1.5)
        #expect(PollingCadencePolicy.coreInterval(input) == 8)
    }

    @Test func coreIntervalLatencyCapsAtTwelveWhenSceneActive() {
        // base 10 × 2.0x = 20 → capped to 12 in active scene.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 10, lastPingLatency: 2.0, sceneActive: true)
        #expect(PollingCadencePolicy.coreInterval(input) == 12)
    }

    @Test func coreIntervalLatencyCapsAtSixtyWhenSceneInactive() {
        // sceneActive=false floor=30; 30*2.0=60, cap=60 → 60.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 5, lastPingLatency: 2.0, sceneActive: false)
        #expect(PollingCadencePolicy.coreInterval(input) == 60)
    }

    @Test func coreIntervalNegativeLatencyIsTreatedAsNoBackoff() {
        // Pathological negative latency reaches the `> 0.4` predicate as false.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, lastPingLatency: -1.0)
        #expect(PollingCadencePolicy.coreInterval(input) == 2)
    }

    @Test func coreIntervalCombinesThermalAndSceneInactive() {
        // sceneActive=false → 30 floor, then `.critical` only floors at 10 (no
        // additional bump since 30 > 10). Combined floor stays at 30.
        let input = PollingPolicyInput(
            serverPollIntervalSeconds: 2,
            thermalState: .critical,
            sceneActive: false
        )
        #expect(PollingCadencePolicy.coreInterval(input) == 30)
    }

    // MARK: - featureInterval

    @Test func featureIntervalOverviewMatchesCore() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 5)
        #expect(PollingCadencePolicy.featureInterval(.overview, input: input) == 5)
    }

    @Test func featureIntervalServicesActiveFloorIsTen() {
        // core=2 → max(10, 2*4=8) = 10 in active scene.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2)
        #expect(PollingCadencePolicy.featureInterval(.services, input: input) == 10)
    }

    @Test func featureIntervalServicesInactiveFloorIsSixty() {
        // sceneActive=false → core forced to 30; max(60, 30*4=120) = 120.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, sceneActive: false)
        #expect(PollingCadencePolicy.featureInterval(.services, input: input) == 120)
    }

    @Test func featureIntervalAlertsCollapsedActiveFloorIsThirty() {
        // core=2 → max(30, 2*8=16) = 30 in active+collapsed scene.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, alertExpanded: false)
        #expect(PollingCadencePolicy.featureInterval(.alerts, input: input) == 30)
    }

    @Test func featureIntervalAlertsExpandedActiveFloorIsTen() {
        // expanded gets the faster `core * 4` formula like services.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, alertExpanded: true)
        #expect(PollingCadencePolicy.featureInterval(.alerts, input: input) == 10)
    }

    @Test func featureIntervalAlertsInactiveFloorIs120() {
        // sceneActive=false ignores expanded — both routes go through core*8.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, sceneActive: false, alertExpanded: true)
        // sceneActive=false → core=30; max(120, 30*8=240) = 240.
        #expect(PollingCadencePolicy.featureInterval(.alerts, input: input) == 240)
    }

    @Test func featureIntervalDockerListInactiveIsNil() {
        // Docker list paused entirely when scene is in background.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, sceneActive: false)
        #expect(PollingCadencePolicy.featureInterval(.dockerList, input: input) == nil)
    }

    @Test func featureIntervalDockerListActiveFloorIsFifteen() {
        // core=2 → max(15, 2*5=10) = 15.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2)
        #expect(PollingCadencePolicy.featureInterval(.dockerList, input: input) == 15)
    }

    @Test func featureIntervalDockerStatsRequiresVisibleStatsOrList() {
        // Hidden → nil.
        let hidden = PollingPolicyInput(serverPollIntervalSeconds: 2, visibleFeature: .overview)
        #expect(PollingCadencePolicy.featureInterval(.dockerStats, input: hidden) == nil)

        // Visible stats screen → max(3, 2*1.5=3) = 3.
        let stats = PollingPolicyInput(serverPollIntervalSeconds: 2, visibleFeature: .dockerStats)
        #expect(PollingCadencePolicy.featureInterval(.dockerStats, input: stats) == 3)

        // List drilldown also unlocks stats polling.
        let list = PollingPolicyInput(serverPollIntervalSeconds: 2, visibleFeature: .dockerList)
        #expect(PollingCadencePolicy.featureInterval(.dockerStats, input: list) == 3)
    }

    @Test func featureIntervalPublicIPInactiveIsNil() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, sceneActive: false)
        #expect(PollingCadencePolicy.featureInterval(.publicIP, input: input) == nil)
    }

    @Test func featureIntervalPublicIPActiveFloorIs300() {
        // core=2 → max(300, 2*60=120) = 300; this is an explicit "5 minute" floor.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2)
        #expect(PollingCadencePolicy.featureInterval(.publicIP, input: input) == 300)
    }

    @Test func featureIntervalNetworkStreamingRequiresVisibleStreaming() {
        // Visible streaming → 1s tick; otherwise nil.
        let visible = PollingPolicyInput(serverPollIntervalSeconds: 2, visibleFeature: .networkStreaming)
        #expect(PollingCadencePolicy.featureInterval(.networkStreaming, input: visible) == 1)

        let hidden = PollingPolicyInput(serverPollIntervalSeconds: 2, visibleFeature: .overview)
        #expect(PollingCadencePolicy.featureInterval(.networkStreaming, input: hidden) == nil)

        // Even on the streaming screen, background scene must shut it down.
        let inactive = PollingPolicyInput(
            serverPollIntervalSeconds: 2,
            sceneActive: false,
            visibleFeature: .networkStreaming
        )
        #expect(PollingCadencePolicy.featureInterval(.networkStreaming, input: inactive) == nil)
    }
}

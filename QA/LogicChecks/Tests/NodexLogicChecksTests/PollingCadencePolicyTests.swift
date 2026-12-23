import Foundation
import Testing
@testable import NodexLogicChecks

/// `PollingCadencePolicy` had only 3 sanity asserts in `HardeningPolicyTests`.
/// The policy drives every poll cadence in the app: thermal throttling, low
/// power mode, scene background, latency-adaptive factors, and the polls of
/// services, alerts and containers. Each axis below is a regression guard
/// against silent changes to the cadence contract.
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

    @Test func coreIntervalSeriousThermalDoublesAboveTheFloor() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 8, thermalState: .serious)
        #expect(PollingCadencePolicy.coreInterval(input) == 16)
    }

    @Test func coreIntervalCriticalThermalRaisesTo10() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 3, thermalState: .critical)
        #expect(PollingCadencePolicy.coreInterval(input) == 10)
    }

    @Test func coreIntervalCriticalThermalTriplesAboveTheFloor() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 15, thermalState: .critical)
        #expect(PollingCadencePolicy.coreInterval(input) == 45)
    }

    @Test func coreIntervalLowPowerRaisesTo5() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2, lowPowerMode: true)
        #expect(PollingCadencePolicy.coreInterval(input) == 5)
    }

    @Test func coreIntervalLowPowerDoublesAboveTheFloor() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 8, lowPowerMode: true)
        #expect(PollingCadencePolicy.coreInterval(input) == 16)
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

    // MARK: - Saving power

    @Test func theDefaultIntervalSlowsDownInLowPowerModeAndHeat() {
        func interval(_ thermal: NodexThermalState = .nominal, lowPower: Bool = false, setting: Int = 10) -> TimeInterval {
            PollingCadencePolicy.coreInterval(
                PollingPolicyInput(serverPollIntervalSeconds: setting, thermalState: thermal, lowPowerMode: lowPower))
        }
        #expect(interval() == 10)
        #expect(interval(lowPower: true) == 20)
        #expect(interval(.serious) == 20)
        #expect(interval(.critical) == 30)
        // The reasons do not add up.
        #expect(interval(.serious, lowPower: true) == 20)
        // Two minutes is the longest stretch.
        #expect(interval(.critical, setting: 60) == 120)
        #expect(interval(.critical, setting: 120) == 120)
        // A longer interval than that is the user's own and is never shortened.
        #expect(interval(lowPower: true, setting: 300) == 300)
    }

    // MARK: - Services, alerts and containers

    @Test func featuresKeepTheirOwnFloorsAtAShortInterval() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 2)
        #expect(PollingCadencePolicy.servicesInterval(input) == 30)
        #expect(PollingCadencePolicy.alertsInterval(input) == 60)
        #expect(PollingCadencePolicy.containersInterval(input) == 10)
    }

    @Test func featuresFollowALongInterval() {
        let input = PollingPolicyInput(serverPollIntervalSeconds: 90)
        #expect(PollingCadencePolicy.servicesInterval(input) == 90)
        #expect(PollingCadencePolicy.alertsInterval(input) == 180)
        #expect(PollingCadencePolicy.containersInterval(input) == 180)
    }

    @Test func featuresSlowDownToSavePower() {
        let lowPower = PollingPolicyInput(serverPollIntervalSeconds: 10, lowPowerMode: true)
        #expect(PollingCadencePolicy.servicesInterval(lowPower) == 60)
        #expect(PollingCadencePolicy.alertsInterval(lowPower) == 120)
        #expect(PollingCadencePolicy.containersInterval(lowPower) == 40)
        let critical = PollingPolicyInput(serverPollIntervalSeconds: 10, thermalState: .critical)
        #expect(PollingCadencePolicy.servicesInterval(critical) == 90)
        #expect(PollingCadencePolicy.alertsInterval(critical) == 120)
        #expect(PollingCadencePolicy.containersInterval(critical) == 60)
    }

    /// The polls take their intervals from the policy tested here, and from nowhere else.
    @Test func theAppPollsAtTheseIntervals() throws {
        for (path, name) in [
            ("Nodex/App/AppViewModel+Services.swift", "services"), ("Nodex/App/AppViewModel+Alerts.swift", "alerts"),
            ("Nodex/App/AppViewModel+Docker.swift", "containers"),
        ] {
            let text = SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
            #expect(
                text.contains("interval: { PollingCadencePolicy.\(name)Interval(self.pollingPolicyInput) }"), "\(path)")
        }
    }
}

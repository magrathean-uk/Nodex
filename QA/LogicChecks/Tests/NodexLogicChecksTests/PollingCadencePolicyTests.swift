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

    @Test(arguments: [
        // An interval of 1 s is clamped up to the minimum.
        (.init(serverPollIntervalSeconds: 1, minimumInterval: 2), 2),
        (.init(serverPollIntervalSeconds: 5, minimumInterval: 2), 5),
        // `.fair` counts as nominal: only `.serious` and `.critical` throttle.
        (.init(serverPollIntervalSeconds: 3, thermalState: .fair), 3),
        (.init(serverPollIntervalSeconds: 3, thermalState: .serious), 6),
        (.init(serverPollIntervalSeconds: 3, thermalState: .critical), 10),
        (.init(serverPollIntervalSeconds: 2, lowPowerMode: true), 5),
        (.init(serverPollIntervalSeconds: 2, sceneActive: false), 30),
        // An inactive scene does not lower a slower poll.
        (.init(serverPollIntervalSeconds: 60, sceneActive: false), 60),
        // Exactly 0.4 does not trigger the latency factor.
        (.init(serverPollIntervalSeconds: 2, lastPingLatency: 0.4), 2),
        // Moderate latency: 1.5x.
        (.init(serverPollIntervalSeconds: 2, lastPingLatency: 0.5), 3),
        // High latency: 2x.
        (.init(serverPollIntervalSeconds: 4, lastPingLatency: 1.5), 8),
        // Active scene: 10 x 2 = 20, capped to 12.
        (.init(serverPollIntervalSeconds: 10, lastPingLatency: 2.0, sceneActive: true), 12),
        // Inactive scene: floor 30, 30 x 2 = 60, which is the cap.
        (.init(serverPollIntervalSeconds: 5, lastPingLatency: 2.0, sceneActive: false), 60),
        // Negative latency means no backoff.
        (.init(serverPollIntervalSeconds: 2, lastPingLatency: -1.0), 2),
        // The inactive floor of 30 is above the `.critical` floor of 10, and they do not add up.
        (.init(serverPollIntervalSeconds: 2, thermalState: .critical, sceneActive: false), 30),
    ] as [(PollingPolicyInput, TimeInterval)])
    func coreIntervalTable(input: PollingPolicyInput, expected: TimeInterval) {
        #expect(PollingCadencePolicy.coreInterval(input) == expected)
    }

    @Test func coreIntervalLatencyBackoffNeverDropsBelowUserBase() {
        // Base 30s on a slow link: the 12s active cap must not shorten it.
        let input = PollingPolicyInput(serverPollIntervalSeconds: 30, lastPingLatency: 1.5)
        #expect(PollingCadencePolicy.coreInterval(input) >= 30)
        let bg = PollingPolicyInput(serverPollIntervalSeconds: 90, lastPingLatency: 1.5, sceneActive: false)
        #expect(PollingCadencePolicy.coreInterval(bg) >= 90)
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
}

import Foundation
import Testing

@testable import NodexCore

struct NetworkReadinessPolicyTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    // MARK: stream

    @Test func offlineControlExplainsHowToConnect() {
        let status = NetworkStreamPolicy.status(isConnected: false, requested: true, requestedAt: now, lastFrameAt: now, now: now)
        #expect(status.phase == .offline)
        #expect(!status.isToggleEnabled)
        #expect(!status.isOn)
        #expect(status.detail.contains("Connect"))
    }

    @Test func requestedStreamIsStartingUntilAValidFrame() {
        let before = NetworkStreamPolicy.status(isConnected: true, requested: true, requestedAt: now, lastFrameAt: nil, now: now)
        #expect(before.phase == .starting)
        #expect(before.detail != "Live network data")
        let after = NetworkStreamPolicy.status(isConnected: true, requested: true, requestedAt: now, lastFrameAt: now, now: now.addingTimeInterval(1))
        #expect(after.phase == .receiving)
        #expect(after.detail == "Live network data")
    }

    @Test func silentStreamIsInterruptedNotLive() {
        let late = now.addingTimeInterval(NetworkStreamPolicy.staleAfter + 1)
        #expect(NetworkStreamPolicy.phase(isConnected: true, requested: true, requestedAt: now, lastFrameAt: now, now: late) == .interrupted)
        #expect(NetworkStreamPolicy.phase(isConnected: true, requested: false, requestedAt: nil, lastFrameAt: now, now: now) == .off)
    }

    @Test func streamWithoutAFirstFrameIsReportedAsFailed() {
        let limit = NetworkStreamPolicy.startTimeout
        func phase(after seconds: TimeInterval, frame: Date? = nil) -> NetworkStreamPhase {
            NetworkStreamPolicy.phase(
                isConnected: true, requested: true, requestedAt: now, lastFrameAt: frame,
                now: now.addingTimeInterval(seconds))
        }
        #expect(phase(after: limit - 1) == .starting)
        #expect(phase(after: limit) == .failed)
        // A late first frame still counts.
        #expect(phase(after: 60, frame: now.addingTimeInterval(59)) == .receiving)
        let status = NetworkStreamPolicy.status(
            isConnected: true, requested: true, requestedAt: now, lastFrameAt: nil, now: now.addingTimeInterval(limit))
        #expect(status.isOn && status.isToggleEnabled)
        #expect(status.detail.contains("no live data"))
    }

    @Test func refusedStreamIsAskedLessAndLessOften() {
        #expect([0, 1, 2, 3, 4, 5, 1_000].map(NetworkStreamPolicy.retryDelay) == [2, 2, 4, 8, 16, 30, 30])
    }

    @Test func streamOwnsRatesOnlyWhileFramesArrive() {
        #expect(NetworkStreamPolicy.streamOwnsRates(requested: true, lastFrameAt: now, now: now.addingTimeInterval(1)))
        #expect(!NetworkStreamPolicy.streamOwnsRates(requested: true, lastFrameAt: nil, now: now))
        #expect(!NetworkStreamPolicy.streamOwnsRates(requested: false, lastFrameAt: now, now: now))
        #expect(!NetworkStreamPolicy.streamOwnsRates(requested: true, lastFrameAt: now, now: now.addingTimeInterval(60)))
    }

    // MARK: link state

    @Test func operstateParsesKernelValues() {
        let raw = """
        /sys/class/net/eth0/operstate:up
        /sys/class/net/eth1/operstate:down
        /sys/class/net/lo/operstate:unknown
        /sys/class/net/eth2/operstate:lowerlayerdown
        garbage
        """
        let map = NetworkLinkState.parseOperstates(raw)
        #expect(map["eth0"] == .up)
        #expect(map["eth1"] == .down)
        #expect(map["lo"] == .unknown)
        #expect(map["eth2"] == .down)
        #expect(map.count == 4)
    }

    @Test func unreportedLinkIsLabelledDetectedNotUp() {
        #expect(NetworkLinkState.notReported.label == "Detected")
        #expect(NetworkLinkState.unknown.label == "Unknown")
        #expect(NetworkLinkState.up.label == "Up")
    }

    // MARK: detail

    @Test func detailFollowsServerAndInterface() {
        let a = UUID(), b = UUID()
        #expect(InterfaceDetailResolution.resolve(boundServerID: a, selectedServerID: a, boundName: "eth0", availableNames: ["eth0"]) == .found)
        #expect(InterfaceDetailResolution.resolve(boundServerID: a, selectedServerID: b, boundName: "eth0", availableNames: ["eth0"]) == .otherServer)
        #expect(InterfaceDetailResolution.resolve(boundServerID: a, selectedServerID: a, boundName: "eth0", availableNames: ["eth1"]) == .gone)
    }

    // MARK: public address

    @Test func publicAddressStates() {
        let empty = PublicIPRecord()
        #expect(PublicIPPolicy.display(enabled: false, isConnected: true, lookupPaused: false, record: empty, now: now) == .disabled)
        if case .waiting = PublicIPPolicy.display(enabled: true, isConnected: false, lookupPaused: false, record: empty, now: now) {} else {
            Issue.record("offline lookup must be waiting")
        }
        #expect(PublicIPPolicy.display(enabled: true, isConnected: true, lookupPaused: false, record: empty, now: now) == .fetching)
        var failed = empty
        failed.record(result: nil, at: now)
        #expect(PublicIPPolicy.display(enabled: true, isConnected: true, lookupPaused: false, record: failed, now: now) == .unavailable)
        var ok = empty
        ok.record(result: "203.0.113.9", at: now)
        #expect(PublicIPPolicy.display(enabled: true, isConnected: true, lookupPaused: false, record: ok, now: now) == .fresh("203.0.113.9"))
        #expect(PublicIPPolicy.display(enabled: true, isConnected: false, lookupPaused: false, record: ok, now: now) == .cached("203.0.113.9", fetchedAt: now))
    }

    @Test func addressThatNoLookupConfirmsAnyMoreShowsItsAge() {
        var record = PublicIPRecord()
        record.record(result: "203.0.113.9", at: now)
        func display(paused: Bool, after seconds: TimeInterval) -> PublicIPDisplay {
            PublicIPPolicy.display(
                enabled: true, isConnected: true, lookupPaused: paused, record: record,
                now: now.addingTimeInterval(seconds))
        }
        #expect(display(paused: true, after: 1) == .cached("203.0.113.9", fetchedAt: now))
        #expect(display(paused: false, after: PublicIPPolicy.currentFor) == .fresh("203.0.113.9"))
        #expect(display(paused: false, after: PublicIPPolicy.currentFor + 1) == .cached("203.0.113.9", fetchedAt: now))
    }

    @Test func aFailedLookupIsRepeatedLater() {
        var record = PublicIPRecord()
        record.record(result: "203.0.113.9", at: now)
        #expect(PublicIPPolicy.repeatInterval(after: record) == 300)
        record.record(result: nil, at: now)
        #expect(PublicIPPolicy.repeatInterval(after: record) == 1_800)
    }

    @Test func failedLookupKeepsCachedValueAndItsAge() {
        var record = PublicIPRecord()
        record.record(result: "203.0.113.9", at: now)
        let later = now.addingTimeInterval(600)
        record.record(result: nil, at: later)
        #expect(record.address == "203.0.113.9")
        #expect(record.fetchedAt == now)
        #expect(record.lastAttemptAt == later)
        #expect(PublicIPPolicy.display(enabled: true, isConnected: true, lookupPaused: false, record: record, now: later)
            == .cached("203.0.113.9", fetchedAt: now))
    }
}

struct CapabilityGuidancePolicyTests {
    let full = CapabilityToolFacts(
        hasSystemctl: true, hasJournalctl: true, hasSudo: true, hasSysstat: true, hasSensors: true,
        hasNvme: true, hasEthtool: true, tmuxWorks: true)

    func guide(_ facts: CapabilityToolFacts?, checking: Bool = false, failure: String? = nil, access: Bool = true, tmux: Bool = true)
        -> CapabilityGuidance
    {
        CapabilityGuidancePolicy.guidance(
            facts: facts, isChecking: checking, failure: failure, privilegedAccessConfigured: access, tmuxEnabled: tmux)
    }

    @Test func pendingNeverImpliesInstalledOrOffersAList() {
        let pending = guide(nil)
        #expect(pending.status == .pending)
        #expect(pending.missingPackages.isEmpty)
        #expect(pending.checklist.allSatisfy { $0.state == .unverified })
        // A recheck over an older result is still pending.
        #expect(guide(full, checking: true).status == .pending)
    }

    @Test func failureIsNotCompleteAndCarriesTheMessage() {
        let failed = guide(nil, failure: "Timed out")
        #expect(failed.status == .failed("Timed out"))
        #expect(failed.showsGuidance)
        #expect(failed.missingPackages.isEmpty)
        #expect(failed.checklist.allSatisfy { $0.state == .unverified })
    }

    @Test func checklistAndSuggestionAgree() {
        var facts = full
        facts.hasSensors = false
        facts.hasNvme = false
        let g = guide(facts)
        #expect(g.status == .missingTools)
        #expect(g.missingPackages == ["lm-sensors", "nvme-cli"])
        let missingRows = g.checklist.filter { $0.state == .missing }.map(\.name)
        #expect(missingRows == g.missingPackages)
    }

    @Test func partialAccessNamesAffectedMeasurements() {
        let g = guide(full, access: false)
        #expect(g.status == .restricted)
        #expect(g.restrictedMeasurements.contains("Journal logs"))
        #expect(g.restrictedMeasurements.contains("Service actions"))
        #expect(g.checklist.filter { $0.state == .installed }.count == g.checklist.count)
    }

    @Test func resolvedToolsLeaveOnlyRemainingGuidance() {
        var facts = full
        facts.hasEthtool = false
        facts.hasSysstat = false
        #expect(guide(facts).missingPackages == ["sysstat", "ethtool"])
        facts.hasSysstat = true
        #expect(guide(facts).missingPackages == ["ethtool"])
        facts.hasEthtool = true
        #expect(guide(facts).status == .complete)
        #expect(!guide(facts).showsGuidance)
    }

    @Test func tmuxOnlyCountsWhenEnabled() {
        var facts = full
        facts.tmuxWorks = false
        #expect(guide(facts, tmux: false).status == .complete)
        #expect(guide(facts, tmux: true).missingPackages == ["tmux"])
    }
}

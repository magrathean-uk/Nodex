import Testing
@testable import NodexCore

@Suite("Container group health and screen state (#50)")
struct ContainerGroupHealthTests {
    private func members() -> [ContainerGroupMember] {
        [
            ContainerGroupMember(id: "a", name: "web", image: "img:1", composeProject: "site", isRunning: true),
            ContainerGroupMember(id: "b", name: "worker", image: "img:2", composeProject: "site", isRunning: false),
            ContainerGroupMember(id: "c", name: "db", image: "img:3", composeProject: "site", isRunning: true),
        ]
    }

    @Test
    func filteringToRunningKeepsWholeGroupConditionAndDenominator() {
        let groups = ContainerGroupingPolicy.summarize(members(), visibleIDs: ["a", "c"])
        let site = try! #require(groups.first)
        #expect(site.health == .partial)
        #expect(site.totalCount == 3)
        #expect(site.runningCount == 2)
        #expect(site.attentionCount == 1)
        #expect(site.visibleMemberIDs == ["c", "a"])
        #expect(site.visibleCount == 2)
        #expect(site.isFiltered)
    }

    @Test
    func groupsWithNoVisibleMembersAreHidden() {
        let groups = ContainerGroupingPolicy.summarize(members(), visibleIDs: [])
        #expect(groups.isEmpty)
    }

    @Test
    func nilVisibleIDsShowsEveryMember() {
        let site = try! #require(ContainerGroupingPolicy.summarize(members(), visibleIDs: nil).first)
        #expect(site.visibleCount == 3)
        #expect(!site.isFiltered)
    }

    private func state(
        known: Bool = true, hasRuntime: Bool = true, needsSudo: Bool = false, sudo: Bool = true,
        loaded: Bool = true, total: Int = 2, visible: Int = 2, error: String? = nil
    ) -> ContainerScreenState {
        ContainerScreenStatePolicy.state(
            capabilitiesKnown: known, hasRuntime: hasRuntime, runtimeNeedsSudo: needsSudo, sudoAvailable: sudo,
            hasLoadedContainers: loaded, totalCount: total, visibleCount: visible, refreshError: error)
    }

    @Test
    func unknownCapabilitiesAreCheckingNotAbsent() {
        #expect(state(known: false, hasRuntime: false) == .checking)
    }

    @Test
    func detectedAbsentRuntime() {
        #expect(state(hasRuntime: false) == .runtimeAbsent)
    }

    @Test
    func permissionUnavailableIsDistinct() {
        #expect(state(needsSudo: true, sudo: false) == .permissionUnavailable)
        #expect(state(needsSudo: true, sudo: true) == .content(refreshError: nil))
    }

    @Test
    func firstLoadNoContainersNoMatchesAndError() {
        #expect(state(loaded: false, total: 0, visible: 0) == .firstLoad)
        #expect(state(total: 0, visible: 0) == .noContainers)
        #expect(state(total: 3, visible: 0) == .noMatches)
        #expect(state(error: "boom") == .content(refreshError: "boom"))
        #expect(state(loaded: false, total: 0, visible: 0, error: "boom") == .firstLoadFailed("boom"))
        #expect(state(total: 0, visible: 0, error: "boom") == .noContainersAfterError("boom"))
    }

    @Test
    func runtimeNameFollowsDetection() {
        #expect(ContainerScreenStatePolicy.runtimeName(isPodman: true) == "Podman")
        #expect(ContainerScreenStatePolicy.runtimeName(isPodman: false) == "Docker")
        #expect(ContainerScreenStatePolicy.runtimeName(isPodman: nil) == "Docker or Podman")
    }

    @Test
    func pollingStartsOnlyOnceAccessIsKnown() {
        #expect(!ContainerScreenStatePolicy.canPoll(capabilitiesKnown: false, hasRuntime: true, runtimeNeedsSudo: false, sudoAvailable: true))
        #expect(ContainerScreenStatePolicy.canPoll(capabilitiesKnown: true, hasRuntime: true, runtimeNeedsSudo: false, sudoAvailable: true))
        #expect(!ContainerScreenStatePolicy.canPoll(capabilitiesKnown: true, hasRuntime: true, runtimeNeedsSudo: true, sudoAvailable: false))
    }
}

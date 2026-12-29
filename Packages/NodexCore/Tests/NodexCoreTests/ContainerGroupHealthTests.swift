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
        #expect(site.attentionCount == 0)
        #expect(site.visibleMemberIDs == ["c", "a"])
        #expect(site.visibleCount == 2)
        #expect(site.isFiltered)
    }

    /// The label that the list and the detail show agrees with the heading that the same label gives a group.
    @Test(arguments: [
        (nil, nil), ("", nil), (" \t ", nil), ("\n", nil), ("\r\n", nil), ("\u{00A0}", nil), ("web", "web"),
        ("  web\n", "web"), ("my app", "my app"), (" Bücher-サービス ", "Bücher-サービス"),
    ] as [(String?, String?)])
    func aLabelIsShownTrimmedOrNotAtAll(raw: String?, shown: String?) {
        #expect(ContainerLabelPolicy.shown(raw) == shown)
        let compose = ContainerGroupMember(id: "a", name: "a", image: "i", composeProject: raw, isRunning: true)
        let pod = ContainerGroupMember(id: "b", name: "b", image: "i", podName: raw, isRunning: true)
        for (member, kind) in [(compose, ContainerGroupKind.compose), (pod, .pod)] {
            let group = ContainerGroupingPolicy.summarize([member]).first
            #expect((group?.kind == kind) == (shown != nil))
            if let shown { #expect(group?.title.contains(shown) == true) }
        }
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

    @Test
    func onlyFailingMembersNeedAttention() throws {
        func text(_ failing: Int) throws -> String? {
            let members = (0..<3).map {
                ContainerGroupMember(
                    id: "\($0)", name: "c\($0)", image: "img", isRunning: false, isFailing: $0 < failing)
            }
            return try #require(ContainerGroupingPolicy.summarize(members).first).attentionText
        }
        #expect(try text(0) == nil)
        #expect(try text(1) == "1 needs attention")
        #expect(try text(2) == "2 need attention")
    }

    @Test
    func everyGroupKeepsRunningMembersFirstAndPreservesTies() {
        let rows = ["compose", "pod", "other"].flatMap { kind in
            ["web", "Web", "api", "worker"].enumerated().map { index, name in
                ContainerGroupMember(
                    id: "\(kind)-\(index)", name: name, image: "image",
                    composeProject: kind == "compose" ? "project" : nil,
                    podName: kind == "pod" ? "pod" : nil, isRunning: index != 2)
            }
        }
        let visible = Set(rows.filter { $0.name != "web" }.map(\.id))
        let groups = ContainerGroupingPolicy.summarize(rows, visibleIDs: visible)
        #expect(groups.map(\.kind) == [.compose, .pod, .standalone])
        for (group, kind) in zip(groups, ["compose", "pod", "other"]) {
            #expect(group.memberIDs == [0, 1, 3, 2].map { "\(kind)-\($0)" })
            #expect(group.visibleMemberIDs == [1, 3, 2].map { "\(kind)-\($0)" })
            #expect(group.health == .partial)
        }
    }

    private func state(
        connected: Bool = true, known: Bool = true, checking: Bool = false, checkError: String? = nil,
        hasRuntime: Bool = true, loaded: Bool = true, total: Int = 2, visible: Int = 2, error: String? = nil
    ) -> ContainerScreenState {
        ContainerScreenStatePolicy.state(
            isConnected: connected, capabilitiesKnown: known, isCheckingCapabilities: checking,
            checkError: checkError, hasRuntime: hasRuntime, hasLoadedContainers: loaded, totalCount: total,
            visibleCount: visible, refreshError: error)
    }

    @Test
    func unknownCapabilitiesAreCheckingNotAbsent() {
        #expect(state(known: false, hasRuntime: false) == .checking)
    }

    @Test
    func aFailedCheckIsNotShownAsRunning() {
        #expect(state(known: false, checkError: "timed out", hasRuntime: false) == .checkFailed("timed out"))
        #expect(state(known: false, checking: true, checkError: "timed out", hasRuntime: false) == .checking)
    }

    @Test
    func withoutAConnectionNothingIsLoading() {
        #expect(state(connected: false, known: false, hasRuntime: false) == .notConnected)
        #expect(state(connected: false, loaded: false, total: 0, visible: 0) == .notConnected)
        // An empty list from before the connection dropped does not prove that there are none now.
        #expect(state(connected: false, total: 0, visible: 0) == .notConnected)
        #expect(state(connected: false) == .content(refreshError: nil))
    }

    @Test
    func detectedAbsentRuntime() {
        #expect(state(hasRuntime: false) == .runtimeAbsent)
    }

    @Test
    func permissionUnavailableIsDistinct() {
        let refused = "SSH command failed: Exit 1: sudo: a password is required"
        #expect(state(loaded: false, total: 0, visible: 0, error: refused) == .permissionUnavailable)
        #expect(state(loaded: false, total: 0, visible: 0, error: "Wrong sudo password.") == .permissionUnavailable)
        #expect(state(error: refused) == .content(refreshError: refused))
    }

    @Test
    func aStoppedDaemonIsNotAMissingPermission() {
        let stopped = "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?"
        #expect(state(loaded: false, total: 0, visible: 0, error: stopped) == .runtimeUnreachable(stopped))
        #expect(state(total: 0, visible: 0, error: stopped) == .runtimeUnreachable(stopped))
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
    func aListWithoutRootsContainersSaysSo() {
        func empty(_ listing: ContainerRootListing) -> String {
            ContainerScreenStatePolicy.emptyListText(runtimeName: "Podman", rootListing: listing, username: "deploy")
        }
        #expect(empty(.sharedDaemon).contains("on this server"))
        for listing in [ContainerRootListing.notRead, .failed("timed out")] {
            #expect(!empty(listing).contains("on this server"))
            #expect(ContainerScreenStatePolicy.rootListingNote(listing, username: "deploy")?.contains("root") == true)
        }
        #expect(ContainerScreenStatePolicy.rootListingNote(.included, username: "deploy") == nil)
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

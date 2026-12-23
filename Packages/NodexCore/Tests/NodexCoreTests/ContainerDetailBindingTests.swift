import Foundation
import Testing

@testable import NodexCore

struct ContainerDetailBindingTests {
    private let a = UUID()
    private let b = UUID()

    @Test
    func aServerChangeInvalidatesTheDetailEvenIfTheContainerIsListed() {
        let state = ContainerDetailBinding.resolve(boundServerID: a, selectedServerID: b, containerListed: true)
        #expect(state == .serverChanged)
        #expect(!state.allowsAction)
        #expect(ContainerDetailBinding.resolve(boundServerID: a, selectedServerID: nil, containerListed: true) == .serverChanged)
    }

    @Test
    func aRemovedContainerInvalidatesTheDetail() {
        let state = ContainerDetailBinding.resolve(boundServerID: a, selectedServerID: a, containerListed: false)
        #expect(state == .gone)
        #expect(!state.allowsAction)
        #expect(state.invalidationMessage != nil)
    }

    @Test
    func aListedContainerOnTheBoundServerIsLive() {
        let state = ContainerDetailBinding.resolve(boundServerID: a, selectedServerID: a, containerListed: true)
        #expect(state == .live && state.allowsAction && state.invalidationMessage == nil)
    }

    private let ended = Date(timeIntervalSince1970: 1_800_000_000)

    private func outcome(_ action: DockerCommandAction, listedRunning: Bool, readAfter seconds: TimeInterval?)
        -> ContainerActionVerification
    {
        ContainerActionVerification.outcome(
            after: action, endedAt: ended, listReadAt: seconds.map { ended.addingTimeInterval($0) },
            listedRunning: listedRunning)
    }

    @Test
    func aListFromBeforeTheActionIsWaitedFor() {
        #expect(outcome(.stop, listedRunning: true, readAfter: -1) == .waiting)
        #expect(outcome(.start, listedRunning: false, readAfter: -1) == .waiting)
        #expect(outcome(.start, listedRunning: false, readAfter: nil) == .waiting)
    }

    @Test
    func aListFromAfterTheActionIsNeverWaitedFor() {
        #expect(outcome(.start, listedRunning: false, readAfter: 1) == .differs)
        #expect(outcome(.restart, listedRunning: false, readAfter: 1) == .differs)
        #expect(outcome(.stop, listedRunning: true, readAfter: 1) == .differs)
        #expect(
            ContainerActionVerification.differenceText(after: .start, state: "Exited")
                == "The container was started and is now exited")
    }

    @Test
    func theExpectedStateConfirmsTheAction() {
        #expect(outcome(.stop, listedRunning: false, readAfter: 1) == .confirmed)
        #expect(outcome(.restart, listedRunning: true, readAfter: 1) == .confirmed)
        #expect(outcome(.unpause, listedRunning: true, readAfter: 1) == .confirmed)
        #expect(outcome(.remove, listedRunning: true, readAfter: 1) == .confirmed)
    }
}

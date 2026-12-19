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

    @Test
    func pendingVerificationWhileTheListStillShowsTheOldState() {
        #expect(ContainerActionVerification.isPendingVerification(after: .stop, listedRunning: true))
        #expect(!ContainerActionVerification.isPendingVerification(after: .stop, listedRunning: false))
        #expect(ContainerActionVerification.isPendingVerification(after: .start, listedRunning: false))
        #expect(!ContainerActionVerification.isPendingVerification(after: .restart, listedRunning: true))
        #expect(!ContainerActionVerification.isPendingVerification(after: .removeForce, listedRunning: true))
    }
}

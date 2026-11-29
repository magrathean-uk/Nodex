import Foundation
import Testing

@testable import NodexCore

struct PowerExecutionGuardTests {
    @Test
    func allowsOnlyTheCapturedServer() {
        let a = UUID()
        let b = UUID()
        #expect(PowerExecutionGuard.allows(expected: a, active: a))
        #expect(!PowerExecutionGuard.allows(expected: a, active: b))
    }

    @Test
    func refusalSaysNothingWasSentAndDoesNotInviteAPasswordRetry() {
        let text = PowerExecutionGuard.refusal.lowercased()
        #expect(text.contains("nothing was sent"))
        for word in ["sudo", "permission", "password", "authentication"] { #expect(!text.contains(word)) }
    }
}

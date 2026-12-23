import Foundation
import Testing

@testable import NodexCore

struct IntentRouteTargetTests {
    private func resolve(
        connected: Bool = true, listed: Bool = false, listing: Bool = false, failed: Bool = false
    ) -> IntentRouteTarget {
        .resolve(isConnected: connected, isListed: listed, hasListing: listing, listingFailed: failed)
    }

    @Test func onlyAListedTargetOnAConnectedServerIsReady() {
        #expect(resolve(listed: true, listing: true) == .ready)
        // Rows from before the connection was lost say nothing about now.
        #expect(resolve(connected: false, listed: true, listing: true) == .notConnected)
        // A refresh that failed keeps the older rows, and the target is one of them.
        #expect(resolve(listed: true, failed: true) == .ready)
    }

    @Test func aTargetIsMissingOnlyWhenTheListWasRead() {
        #expect(resolve(listing: true) == .notListed)
        #expect(resolve() == .waiting)
        #expect(resolve(failed: true) == .unreadable)
        #expect(resolve(listing: true, failed: true) == .unreadable)
    }

    @Test func everyTargetThatIsNotOpenedIsExplainedByName() {
        #expect(IntentRouteTarget.ready.userMessage(item: "nginx.service", server: "lab-1") == nil)
        for target in [IntentRouteTarget.waiting, .notConnected, .unreadable, .notListed] {
            let message = target.userMessage(item: "nginx.service", server: "lab-1")
            #expect(message?.contains("nginx.service") == true && message?.contains("lab-1") == true)
        }
        // An unread list must not be reported as a target that is gone.
        #expect(IntentRouteTarget.unreadable.userMessage(item: "a", server: "b")?.contains("removed") == false)
    }
}

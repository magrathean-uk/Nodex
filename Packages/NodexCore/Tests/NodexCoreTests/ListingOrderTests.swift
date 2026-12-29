import Testing

@testable import NodexCore

struct ListingOrderTests {
    /// Asks three requests in a row and returns which of the answers, in the order given, may be shown.
    private func shown(_ answers: [(request: Int, isListing: Bool)]) -> [Bool] {
        var order = ListingOrder()
        let requests = (0..<3).map { _ in order.begin() }
        return answers.map { order.accepts(requests[$0.request - 1], isListing: $0.isListing) }
    }

    @Test
    func anEarlierRequestReplacesNoLaterListing() {
        #expect(shown([(2, true), (1, true)]) == [true, false])
        #expect(shown([(2, true), (1, false)]) == [true, false])
        #expect(shown([(2, true), (1, true), (3, true)]) == [true, false, true])
    }

    @Test
    func aRequestOfAnEndedConnectionShowsNothing() {
        var order = ListingOrder()
        let old = order.begin(), late = order.begin()
        order.forgetRequests()
        let new = order.begin()
        let shown = [
            order.accepts(old, isListing: true), order.accepts(late, isListing: false), order.accepts(new, isListing: false),
        ]
        #expect(shown == [false, false, true])
    }

    @Test
    func answersInTheirOrderAllCount() {
        #expect(shown([(1, true), (2, false), (3, true)]) == [true, true, true])
        #expect(shown([(1, false), (2, true), (3, false)]) == [true, true, true])
    }

    @Test
    func rowsStillFollowALaterFailureButAnEarlierFailureDoesNot() {
        #expect(shown([(3, false), (1, false), (2, true), (1, true)]) == [true, false, true, false])
        // The rows of an earlier request do not make an even earlier failure news again.
        #expect(shown([(3, false), (2, true), (1, false)]) == [true, true, false])
    }
}

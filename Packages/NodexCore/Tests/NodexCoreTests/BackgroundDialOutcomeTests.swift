import Foundation
import Testing

@testable import NodexCore

/// What a failed background dial says about the server. A fault on the phone's side must never read as an outage,
/// and an outage must never pass as "not checked".
struct BackgroundDialOutcomeTests {
    @Test(arguments: [
        (ECONNREFUSED, BackgroundDialOutcome.refused),
        (ENETDOWN, .noRoute),
        (ENETUNREACH, .noRoute),
        (EADDRNOTAVAIL, .noRoute),
        (ECANCELED, .cancelled),
        (ETIMEDOUT, .timedOut),
        (EHOSTDOWN, .timedOut),
        (EHOSTUNREACH, .timedOut),
        (ECONNRESET, .timedOut),
        (EPERM, .timedOut),
    ])
    func posixErrorsAreClassified(code: Int32, outcome: BackgroundDialOutcome) {
        #expect(BackgroundDialOutcome(posixError: code) == outcome)
    }

    @Test(arguments: [BackgroundDialOutcome.nameNotResolved, .noRoute, .cancelled])
    func faultsOnThePhonesSideDoNotJudgeTheServer(outcome: BackgroundDialOutcome) {
        #expect(!outcome.judgesServer)
        #expect(outcome.failureMessage(serverName: "web") == nil)
    }

    @Test func anOutageSaysHowTheDialFailed() {
        #expect(BackgroundDialOutcome.connected.judgesServer)
        #expect(BackgroundDialOutcome.connected.failureMessage(serverName: "web") == nil)
        for outcome in [BackgroundDialOutcome.refused, .timedOut] {
            #expect(outcome.judgesServer)
        }
        #expect(BackgroundDialOutcome.refused.failureMessage(serverName: "web") == "web: the SSH port refused the connection.")
        #expect(
            BackgroundDialOutcome.timedOut.failureMessage(serverName: "web")
                == "web: no answer from this device on the SSH endpoint.")
    }
}

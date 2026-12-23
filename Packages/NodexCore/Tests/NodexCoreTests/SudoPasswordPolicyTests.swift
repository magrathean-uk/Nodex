import Foundation
import Testing

@testable import NodexCore

struct SudoPasswordPolicyTests {
    @Test func onlyAnAccountThatSudoAsksNeedsAPassword() {
        #expect(SudoPasswordPolicy.needsPassword(username: "ops", passwordlessSudo: false))
        #expect(!SudoPasswordPolicy.needsPassword(username: "ops", passwordlessSudo: true))
        // sudo may not even be installed for a root login, so there is nothing to ask for.
        #expect(!SudoPasswordPolicy.needsPassword(username: "root", passwordlessSudo: false))
        #expect(!SudoPasswordPolicy.needsPassword(username: "Root", passwordlessSudo: false))
    }

    @Test func rootRunsPrivilegedWithoutAPassword() {
        func privileged(_ username: String, _ passwordless: Bool, _ password: String?) -> Bool {
            SudoPasswordPolicy.canRunPrivileged(
                username: username, passwordlessSudo: passwordless, password: password)
        }
        #expect(privileged("root", false, ""))
        #expect(privileged("ops", true, nil))
        #expect(privileged("ops", false, "secret"))
        #expect(!privileged("ops", false, ""))
        #expect(!privileged("ops", false, nil))
    }

    /// After a restore to a new phone the row still names a saved password, but the Keychain item stayed behind.
    @Test func aSavedPasswordThatIsGoneIsNoAccess() {
        func access(_ saved: SecureItemPresence?, journal: Bool = false, passwordless: Bool = false) -> Bool {
            SudoPasswordPolicy.hasAccess(
                passwordlessSudo: passwordless, savedPassword: saved, journalUsesSudo: journal)
        }
        #expect(access(.present))
        #expect(access(.unknown), "a locked device cannot say that the item is gone")
        #expect(!access(.absent))
        #expect(!access(.absent, journal: true))
        #expect(!access(nil))
        #expect(access(nil, journal: true))
        #expect(access(nil, passwordless: true))
    }

    @Test func onlyAWrongPasswordAsksAgain() {
        #expect(SudoPasswordPolicy.passwordCanHelp(.wrongPassword))
        for failure in [SudoPrimeFailure.notInSudoers, .unavailable, .other] {
            #expect(!SudoPasswordPolicy.passwordCanHelp(failure))
        }
    }

    @Test func slowStopsGetMoreTimeThanSystemdGivesThem() {
        #expect(ActionTimeoutPolicy.service(action: "stop") > 90)
        #expect(ActionTimeoutPolicy.service(action: "start") > 90)
        // A restart is a stop and a start.
        #expect(ActionTimeoutPolicy.service(action: "restart") > 180)
        #expect(ActionTimeoutPolicy.container(action: .stop) > 90)
        #expect(ActionTimeoutPolicy.container(action: .restart) > 90)
    }
}

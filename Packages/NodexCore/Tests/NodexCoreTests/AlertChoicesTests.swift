import Foundation
import Testing

@testable import NodexCore

/// Which request to turn alerts on still counts when iOS answers the permission question late.
struct AlertChoicesTests {
    private let server = UUID()
    private let ssh = HealthRuleSwitch.service("ssh.service")
    private let web = HealthRuleSwitch.container("web")

    @Test func onlyALaterOffEndsARequest() {
        var choices = AlertChoices()
        let first = choices.begin(serverID: server)
        let second = choices.begin(serverID: server)
        #expect(choices.stands(first) && choices.stands(second), "both ask for the same")

        choices.withdraw(serverID: server)
        let third = choices.begin(serverID: server)
        #expect(!choices.stands(first) && !choices.stands(second))
        #expect(choices.stands(third))
    }

    @Test func serversDoNotTouchEachOther() {
        var choices = AlertChoices()
        let other = UUID()
        let mine = choices.begin(serverID: server, subject: ssh)
        let theirs = choices.begin(serverID: other, subject: ssh)
        choices.withdraw(ssh, serverID: server)
        choices.withdraw(serverID: server)
        #expect(!choices.stands(mine))
        #expect(choices.stands(theirs))
    }

    @Test func aSubjectEndsOnlyItsOwnRequestsAndTheServerEndsAll() {
        var choices = AlertChoices()
        let whole = choices.begin(serverID: server)
        let service = choices.begin(serverID: server, subject: ssh)
        let container = choices.begin(serverID: server, subject: web)
        choices.withdraw(ssh, serverID: server)
        #expect(!choices.stands(service))
        #expect(choices.stands(whole) && choices.stands(container))
        choices.withdraw(serverID: server)
        #expect(!choices.stands(whole) && !choices.stands(container))
    }

    @Test func aRuleThatWasTurnedOffElsewhereEndsItsRequest() {
        var choices = AlertChoices()
        let rules = web.setting(true, in: ssh.setting(true, in: []))
        let whole = choices.begin(serverID: server)
        let service = choices.begin(serverID: server, subject: ssh)
        let container = choices.begin(serverID: server, subject: web)
        choices.rulesChanged(serverID: UUID(), from: rules, to: [])
        choices.rulesChanged(serverID: server, from: [], to: rules)
        #expect(choices.stands(service) && choices.stands(container))
        choices.rulesChanged(serverID: server, from: rules, to: ssh.setting(false, in: rules))
        #expect(!choices.stands(service))
        #expect(choices.stands(whole) && choices.stands(container))
    }

    @Test func anEndedRequestAndAResetLeaveNothingWaiting() {
        var choices = AlertChoices()
        let done = choices.begin(serverID: server)
        let open = choices.begin(serverID: UUID(), subject: web)
        choices.end(done)
        #expect(!choices.stands(done) && choices.stands(open))
        choices.withdrawAll()
        #expect(!choices.stands(open))
    }
}

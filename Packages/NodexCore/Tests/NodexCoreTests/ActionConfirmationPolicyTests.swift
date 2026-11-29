import Foundation
import Testing
@testable import NodexCore

struct ActionConfirmationPolicyTests {
    @Test(arguments: ["reboot", "shutdown", "poweroff"])
    func everyPowerActionConfirmsAndNamesTheServer(action: String) {
        let confirmation = ActionConfirmationPolicy.power(action: action, server: "web-1")
        #expect(confirmation.title.contains("web-1"))
        #expect(confirmation.message.contains("web-1"))
        #expect(!confirmation.confirmLabel.isEmpty)
    }

    @Test func powerTitlesNameTheAction() {
        #expect(ActionConfirmationPolicy.power(action: "reboot", server: "web-1").title == "Reboot web-1?")
        #expect(ActionConfirmationPolicy.power(action: "shutdown", server: "web-1").title == "Shut down web-1?")
        #expect(ActionConfirmationPolicy.power(action: "poweroff", server: "web-1").title == "Power off web-1?")
    }

    @Test func unknownPowerActionStillConfirms() {
        let confirmation = ActionConfirmationPolicy.power(action: "halt-and-catch-fire", server: "web-1")
        #expect(confirmation.title.contains("web-1"))
    }

    @Test(arguments: ["stop", "disable"])
    func destructiveServiceActionsConfirmAndNameServiceAndServer(action: String) throws {
        let confirmation = try #require(
            ActionConfirmationPolicy.service(action: action, service: "nginx.service", server: "web-1"))
        #expect(confirmation.title.contains("nginx.service"))
        #expect(confirmation.title.contains("web-1"))
        #expect(confirmation.message.contains("nginx.service"))
        #expect(confirmation.message.contains("web-1"))
    }

    @Test func serviceTitleReadsAsAQuestion() {
        #expect(
            ActionConfirmationPolicy.service(action: "stop", service: "nginx", server: "web-1")?.title
                == "Stop nginx on web-1?")
        #expect(
            ActionConfirmationPolicy.service(action: "disable", service: "nginx", server: "web-1")?.title
                == "Disable nginx on web-1?")
    }

    @Test(arguments: ["start", "enable", "restart", "status"])
    func nonDestructiveServiceActionsStayOneTap(action: String) {
        #expect(ActionConfirmationPolicy.service(action: action, service: "nginx", server: "web-1") == nil)
    }

    @Test func unknownServiceActionConfirms() {
        #expect(ActionConfirmationPolicy.service(action: "mask", service: "nginx", server: "web-1") != nil)
    }

    @Test(arguments: [DockerCommandAction.stop, .restart, .removeForce])
    func containerStopRestartAndRemoveConfirm(action: DockerCommandAction) throws {
        let confirmation = try #require(
            ActionConfirmationPolicy.container(action: action, container: "api", server: "web-1"))
        #expect(confirmation.title.contains("api"))
        #expect(confirmation.title.contains("web-1"))
        #expect(confirmation.message.contains("api"))
        #expect(confirmation.message.contains("web-1"))
    }

    @Test func containerStartStaysOneTap() {
        #expect(ActionConfirmationPolicy.container(action: .start, container: "api", server: "web-1") == nil)
    }

    @Test func everyDockerActionIsDecidedExplicitly() {
        let confirming = DockerCommandAction.allCases.filter {
            ActionConfirmationPolicy.container(action: $0, container: "api", server: "web-1") != nil
        }
        #expect(Set(confirming) == [.stop, .restart, .removeForce])
    }

    @Test func clearHistoryNamesTheServer() {
        let confirmation = ActionConfirmationPolicy.clearHistory(server: "web-1")
        #expect(confirmation.title.contains("web-1"))
        #expect(confirmation.message.contains("web-1"))
        #expect(confirmation.confirmLabel == "Clear History")
    }

    @Test func blankServerNameFallsBack() {
        let confirmation = ActionConfirmationPolicy.power(action: "reboot", server: "  \n")
        #expect(confirmation.title == "Reboot this server?")
    }

    // MARK: Routes (round 2)

    @Test func freeUserGetsThePaywallForEveryRouteAndNoConfirmation() {
        #expect(ActionConfirmationPolicy.powerRoute(entitled: false, action: "reboot", savedServer: "web-1") == .paywall)
        #expect(
            ActionConfirmationPolicy.serviceRoute(entitled: false, action: "stop", service: "nginx", server: "web-1")
                == .paywall)
        #expect(
            ActionConfirmationPolicy.serviceRoute(entitled: false, action: "start", service: "nginx", server: "web-1")
                == .paywall)
        for action in DockerCommandAction.allCases {
            #expect(
                ActionConfirmationPolicy.containerRoute(entitled: false, action: action, container: "db", server: "web-1")
                    == .paywall)
        }
    }

    @Test func entitledPowerRouteConfirmsAndNamesTheSavedServer() {
        // The caller passes the saved profile; an unsaved form edit never reaches the policy.
        let route = ActionConfirmationPolicy.powerRoute(entitled: true, action: "poweroff", savedServer: "prod.example")
        #expect(route == .confirm(ActionConfirmationPolicy.power(action: "poweroff", server: "prod.example")))
        guard case .confirm(let confirmation) = route else {
            Issue.record("not a confirmation")
            return
        }
        #expect(confirmation.title.contains("prod.example"))
    }

    @Test func entitledServiceAndContainerRoutesConfirmOnlyWhatThePolicyConfirms() {
        #expect(
            ActionConfirmationPolicy.serviceRoute(entitled: true, action: "start", service: "nginx", server: "web-1")
                == .run)
        if case .confirm = ActionConfirmationPolicy.serviceRoute(
            entitled: true, action: "stop", service: "nginx", server: "web-1")
        {} else { Issue.record("service stop must confirm") }
        #expect(
            ActionConfirmationPolicy.containerRoute(entitled: true, action: .start, container: "db", server: "web-1")
                == .run)
        for action in [DockerCommandAction.stop, .restart, .removeForce] {
            if case .confirm = ActionConfirmationPolicy.containerRoute(
                entitled: true, action: action, container: "db", server: "web-1")
            {} else { Issue.record("container \(action) must confirm") }
        }
    }

    @Test func pendingClearHistoryKeepsTheServerItNamedAndDropsWhenAnotherIsShown() {
        let a = UUID()
        let b = UUID()
        let pending = PendingClearHistory(serverID: a, serverName: "server-a")
        #expect(pending.serverID == a)
        #expect(pending.confirmation.title.contains("server-a"))
        #expect(pending.isCurrent(shownServerID: a))
        #expect(!pending.isCurrent(shownServerID: b))
    }

    @Test func pendingPowerActionNeverConfirmsOnAnotherServerAndReroutesAnExpiredEntitlement() {
        let a = UUID()
        let b = UUID()
        guard case .confirm(let confirmation) = ActionConfirmationPolicy.powerRoute(
            entitled: true, action: "reboot", savedServer: "server-a")
        else { Issue.record("entitled power tap must confirm"); return }
        let pending = PendingPowerAction(serverID: a, action: "reboot", confirmation: confirmation)
        #expect(pending.confirmation.title.contains("server-a"))
        #expect(pending.isCurrent(shownServerID: a))
        #expect(!pending.isCurrent(shownServerID: b))
        #expect(pending.confirmOutcome(activeServerID: a, entitled: true) == .proceed)
        // Another server is active (Open Server Shortcut): dismiss, even when entitled.
        #expect(pending.confirmOutcome(activeServerID: b, entitled: true) == .dismiss)
        #expect(pending.confirmOutcome(activeServerID: b, entitled: false) == .dismiss)
        // The trial expired while the dialog was open: paywall, not the password path.
        #expect(pending.confirmOutcome(activeServerID: a, entitled: false) == .paywall)
    }
}

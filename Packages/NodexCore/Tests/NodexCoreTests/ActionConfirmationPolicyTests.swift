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
}

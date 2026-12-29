import Testing
@testable import NodexCore

/// Issue #273: only a lost answer is a timeout, not a command whose output speaks of one.
struct CommandTimeoutPolicyTests {
    @Test(arguments: [
        (SSHRuntimeErrorLogic.timeout, true),
        (.connectionFailed("Connection Timed Out: no answer"), true),
        (.connectionFailed("Shell session closed"), false),
        (.commandFailed("Exit 1: Job for demo.service failed: timed out"), false),
        (.authenticationFailed, false),
        (.parseError, false),
    ])
    func onlyALostAnswerIsATimeout(error: SSHRuntimeErrorLogic, isTimeout: Bool) {
        #expect(SSHRuntimePolicyLogic.isTimeout(error) == isTimeout)
    }
}

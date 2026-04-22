import Testing
@testable import NodexLogicChecks

struct SSHRuntimePolicyLogicTests {
    @Test
    func sudoWrapperEscapesSingleQuotesWithoutEmbeddingPasswords() {
        let command = "systemctl restart 'weird service'"
        let wrapped = SSHRuntimePolicyLogic.sudoWrapped(command)

        #expect(wrapped == "sudo -n sh -c 'systemctl restart '\"'\"'weird service'\"'\"''")
        #expect(!wrapped.contains("-S"))
    }

    @Test
    func fallbackCoversShellFailuresAndTimeoutsButNotAuth() {
        #expect(SSHRuntimePolicyLogic.shouldFallback(for: .connectionFailed("shell session closed")))
        #expect(SSHRuntimePolicyLogic.shouldFallback(for: .commandFailed("Exit -1: marker __NODEX")))
        #expect(SSHRuntimePolicyLogic.shouldFallback(for: .commandFailed("printf marker failed")))
        #expect(SSHRuntimePolicyLogic.shouldFallback(for: .timeout))
        #expect(!SSHRuntimePolicyLogic.shouldFallback(for: .authenticationFailed))
        #expect(!SSHRuntimePolicyLogic.shouldFallback(for: .parseError))
    }

    @Test
    func runnerResetCoversConnectionAndCorruptedShellOnly() {
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .timeout))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .connectionFailed("network gone")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("shell session closed")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("Exit 1: normal failure")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .authenticationFailed))
    }
}

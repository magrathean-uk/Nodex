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

    /// Sacred rule 1 (docs/SSH_COMMAND_PIPELINE.md, line 16):
    /// "Reset shell runners only for timeout, broken shell, and channel
    /// corruption signals. Authentication and parse failures do not retry
    /// silently."
    ///
    /// This test names the rule explicitly so it cannot be loosened by
    /// accident — any change that flips either of these two assertions is a
    /// sacred-rule violation and must be paused per loop discipline.
    @Test
    func runnerResetSacredRuleAuthAndParseNeverReset() {
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .authenticationFailed))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .parseError))
    }

    /// All known shell-corruption markers must trip a reset so the runner
    /// rebuilds against a clean PTY. Lock in case-insensitivity so log-emitted
    /// upper-case variants don't slip past the policy.
    @Test
    func runnerResetCoversAllShellCorruptionMarkers() {
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("exit -1: rc captured")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("__nodex marker missing")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("shell session closed unexpectedly")))
        // Case-insensitive matching — same markers in caps must still reset.
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("EXIT -1")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("__NODEX_STATUS")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("Shell Session Closed")))
    }

    /// Fallback-eligible signals that are NOT shell-corruption (e.g. `printf`
    /// route failures) must keep the runner alive — fallback retries on a
    /// fresh channel via the existing shell. Resetting would unnecessarily
    /// tear down a healthy PTY.
    @Test
    func runnerResetIgnoresFallbackOnlyAndOrdinaryCommandFailures() {
        // `printf` is in shouldFallback's match set but NOT in shouldResetRunner's.
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("printf marker failed")))
        // Ordinary script failures do not reset.
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("permission denied")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("command not found")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("Exit 2: rsync error")))
    }
}

import Testing
@testable import NodexLogicChecks

struct DockerCommandPolicyTests {
    @Test
    func allowsKnownLifecycleActions() {
        #expect(DockerCommandAction(rawValue: "start") == .start)
        #expect(DockerCommandAction(rawValue: "stop") == .stop)
        #expect(DockerCommandAction(rawValue: "restart") == .restart)
        #expect(DockerCommandAction(rawValue: "unpause") == .unpause)
        #expect(DockerCommandAction(rawValue: "rm") == .remove)
    }

    @Test
    func rejectsUnknownActions() {
        #expect(DockerCommandAction(rawValue: "exec") == nil)
        #expect(DockerCommandAction(rawValue: "restart; whoami") == nil)
    }

    @Test
    func rejectsMutatedContainerIdentifiers() {
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("web_01.prod") == "web_01.prod")
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("web;$(whoami)/prod_01") == nil)
    }

    @Test
    func sanitizingOnlyGarbageReturnsNil() {
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier(";$() \n\t") == nil)
    }

    /// `DockerCommandPolicy.validatedAction` is the wrapper actually
    /// called by Docker action sites — covers the same allowlist as the
    /// raw `DockerCommandAction(rawValue:)` but routes through the
    /// policy entry point so future logic (e.g. additional sanitization)
    /// composes correctly. Existing tests only exercised the underlying
    /// rawValue init.
    @Test
    func validatedActionAllowsKnownLifecycleActions() {
        #expect(DockerCommandPolicy.validatedAction("start") == .start)
        #expect(DockerCommandPolicy.validatedAction("stop") == .stop)
        #expect(DockerCommandPolicy.validatedAction("restart") == .restart)
        #expect(DockerCommandPolicy.validatedAction("rm") == .remove)
        // A forced removal would kill a container that started since the last list was read.
        #expect(DockerCommandPolicy.validatedAction("rm -f") == nil)
    }

    @Test
    func validatedActionRejectsUnknownAndMutatedActions() {
        #expect(DockerCommandPolicy.validatedAction("exec") == nil)
        #expect(DockerCommandPolicy.validatedAction("kill") == nil)
        #expect(DockerCommandPolicy.validatedAction("restart; whoami") == nil)
        #expect(DockerCommandPolicy.validatedAction("") == nil)
        #expect(DockerCommandPolicy.validatedAction("RM -F") == nil)  // case-sensitive
    }

    /// `sanitizedLogTail` clamps the requested log-line count into a
    /// bounded range. Critical because the count flows directly into a
    /// `journalctl --lines=<N>` command — without clamping, a caller
    /// could accidentally request millions of lines.
    @Test
    func sanitizedLogTailClampsBelowMinimumToOne() {
        #expect(DockerCommandPolicy.sanitizedLogTail(0) == 1)
        #expect(DockerCommandPolicy.sanitizedLogTail(-100) == 1)
        #expect(DockerCommandPolicy.sanitizedLogTail(.min) == 1)
    }

    @Test
    func sanitizedLogTailPassesValueInRangeUnchanged() {
        #expect(DockerCommandPolicy.sanitizedLogTail(1) == 1)
        #expect(DockerCommandPolicy.sanitizedLogTail(50) == 50)
        #expect(DockerCommandPolicy.sanitizedLogTail(500) == 500)
        #expect(DockerCommandPolicy.sanitizedLogTail(2000) == 2000)
    }

    @Test
    func sanitizedLogTailClampsAboveMaximum() {
        #expect(DockerCommandPolicy.sanitizedLogTail(2001) == 2000)
        #expect(DockerCommandPolicy.sanitizedLogTail(50_000) == 2000)
        #expect(DockerCommandPolicy.sanitizedLogTail(.max) == 2000)
    }
}

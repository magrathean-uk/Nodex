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
}

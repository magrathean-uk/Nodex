import Testing
@testable import NodexLogicChecks

struct DockerCommandPolicyTests {
    @Test
    func allowsKnownLifecycleActions() {
        #expect(DockerCommandAction(rawValue: "start") == .start)
        #expect(DockerCommandAction(rawValue: "stop") == .stop)
        #expect(DockerCommandAction(rawValue: "restart") == .restart)
        #expect(DockerCommandAction(rawValue: "rm -f") == .removeForce)
    }

    @Test
    func rejectsUnknownActions() {
        #expect(DockerCommandAction(rawValue: "exec") == nil)
        #expect(DockerCommandAction(rawValue: "restart; whoami") == nil)
    }

    @Test
    func stripsShellMetacharactersFromContainerIdentifiers() {
        #expect(
            DockerCommandPolicy.sanitizeContainerIdentifier("web;$(whoami)/prod_01")
                == "webwhoamiprod_01"
        )
    }

    @Test
    func sanitizingOnlyGarbageReturnsNil() {
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier(";$() \n\t") == nil)
    }
}

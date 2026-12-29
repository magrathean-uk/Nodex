import Testing

@testable import NodexCore

/// Every action goes through the real parser, once as Docker's Action and once as Podman's Status.
struct ContainerEventIconTests {
    private func symbols(_ action: String) -> [String] {
        let raw = """
            {"Action":"\(action)","id":"abc","Actor":{"ID":"abc","Attributes":{"name":"web"}},"time":1700000000}
            {"Status":"\(action)","ID":"abc","Name":"web","time":1700000000}
            """
        return DockerOutputParser.events(raw: raw).map { ContainerEventIcon.symbolName(for: $0.action) }
    }

    @Test(arguments: ["restart", "Restart", "RESTART"])
    func aRestartHasItsOwnIcon(action: String) {
        #expect(symbols(action) == ["arrow.clockwise.circle", "arrow.clockwise.circle"])
    }

    @Test(arguments: [
        ("start", "play.circle"), ("Start", "play.circle"),
        ("unpause", "play.circle"), ("Unpause", "play.circle"),
        ("exec_start: sh -c app-restart", "play.circle"),
        ("health_status: starting", "play.circle"),
        ("stop", "pause.circle"), ("Stop", "pause.circle"),
        ("pause", "pause.circle"), ("Pause", "pause.circle"),
        ("health_status: healthy", "heart.text.square"),
        ("health_status: unhealthy", "heart.text.square"), ("Unhealthy", "heart.text.square"),
        ("die", "xmark.octagon"), ("died", "xmark.octagon"), ("Died", "xmark.octagon"),
        ("kill", "xmark.octagon"), ("oom", "xmark.octagon"),
        ("create", "clock.arrow.circlepath"), ("rename", "clock.arrow.circlepath"),
        ("event", "clock.arrow.circlepath"),
    ])
    func everyOtherActionKeepsItsIcon(action: String, symbol: String) {
        #expect(symbols(action) == [symbol, symbol])
    }
}

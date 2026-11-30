import Foundation
import Testing

/// Real-code checks for the background-alerting state and probe fixes (issue #26
/// items 17 to 20). The store and probe sources are compiled and run by
/// `SourceHarness`; only the AppViewModel call order is a comment-stripped
/// source check, because that extension cannot compile outside the app.
struct BackgroundAlertingRuntimeTests {
    private static let storeFiles = [
        "Nodex/App/BackgroundAlertStore.swift",
        "Nodex/App/NodexSystemSurfaceStore.swift",
    ]

    /// Runs `body` against the real store with the harness binary's own (clean)
    /// standard defaults and prints one line per check.
    private func runStore(_ body: String) throws -> String {
        let program = """
            import Foundation
            import NodexCore
            func reset() {
                UserDefaults.standard.removeObject(forKey: BackgroundAlertStore.stateKey)
                UserDefaults.standard.removeObject(forKey: BackgroundAlertStore.configKey)
            }
            reset()
            defer { reset() }
            \(body)
            """
        return try SourceHarness.run(sourceFiles: Self.storeFiles, program: program, linkNodexCore: true)
    }

    /// 18: the check loaded a state with an expired snooze on rule A, decided, and
    /// before it saved the user snoozed A again and acknowledged B. The check's save
    /// applies firing and last evaluation, and must not undo either tap.
    @Test func snoozeWrittenBetweenLoadAndSaveSurvivesTheChecksSave() throws {
        let output = try runStore("""
            let server = UUID(), ruleA = UUID(), ruleB = UUID(), ruleC = UUID()
            let long = Date(timeIntervalSinceNow: 3600)
            let expired = AlertLocalOverrideState(snoozedUntil: Date(timeIntervalSinceNow: -60))
            BackgroundAlertStore.update { $0.overrides[server] = [ruleA: expired, ruleC: expired] }

            let seen = BackgroundAlertStore.loadState().overrides[server] ?? [:]
            let decision = AlertDeliveryPolicy.decide(
                findings: [], previouslyFiring: [:], overrides: seen, now: Date())
            // The tap lands while the check is still working.
            BackgroundAlertStore.snoozeRule(serverID: server, ruleID: ruleA, duration: 3600)
            BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: ruleB)
            BackgroundAlertStore.applyEvaluation(
                serverID: server, decision: decision, seenOverrides: seen, checkedAt: Date())

            let state = BackgroundAlertStore.loadState()
            let o = state.overrides[server] ?? [:]
            print("snoozeA", (o[ruleA]?.snoozedUntil ?? .distantPast) > Date())
            print("ackB", o[ruleB]?.acknowledgedAt != nil)
            print("prunedC", o[ruleC] == nil)
            print("checked", state.lastCheckedAt[server] != nil)
            """)
        #expect(output.contains("snoozeA true"), "\(output)")
        #expect(output.contains("ackB true"), "\(output)")
        #expect(output.contains("prunedC true"), "\(output)")
        #expect(output.contains("checked true"), "\(output)")
    }

    @Test func concurrentUpdatesAreSerialised() throws {
        let output = try runStore("""
            let server = UUID()
            let rules = (0..<60).map { _ in UUID() }
            DispatchQueue.concurrentPerform(iterations: rules.count) { i in
                BackgroundAlertStore.snoozeRule(serverID: server, ruleID: rules[i], duration: 3600)
            }
            print("count", BackgroundAlertStore.loadState().overrides[server]?.count ?? 0)
            """)
        #expect(output.contains("count 60"), "\(output)")
    }

    /// 17, state half: applying the evaluation persists the firing set on its own,
    /// with no later whole-state save needed.
    @Test func applyEvaluationPersistsFiringWithoutALaterSave() throws {
        let output = try runStore("""
            let server = UUID(), rule = UUID()
            let alert = FiringAlert(ruleID: rule, title: "CPU", severity: .critical)
            let decision = BackgroundAlertDecision(
                notify: [], recovered: [:], newFiring: ["f": alert], newOverrides: [:])
            BackgroundAlertStore.applyEvaluation(
                serverID: server, decision: decision, seenOverrides: [:], checkedAt: Date())
            print("firing", BackgroundAlertStore.loadState().firing[server]?["f"] == alert)
            """)
        #expect(output.contains("firing true"), "\(output)")
    }

    /// 17, order half: the check persists before it posts, and nothing saves a
    /// whole state loaded earlier. Comment-stripped so a commented-out call fails.
    @Test func healthCheckPersistsFiringBeforePostingAndNeverSavesAWholeState() throws {
        let raw = try String(
            contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+BackgroundAlerts.swift"), encoding: .utf8)
        let source = SourceScan.stripCommentsAndStrings(raw)
        let apply = try #require(source.range(of: "BackgroundAlertStore.applyEvaluation("))
        let post = try #require(source.range(of: "NotificationService.shared.postAlert("))
        #expect(apply.lowerBound < post.lowerBound, "firing state must be persisted before the first post")
        #expect(!source.contains("saveState("), "callers must go through BackgroundAlertStore.update")

        let store = SourceScan.stripCommentsAndStrings(
            try String(contentsOf: SourceHarness.repoFile("Nodex/App/BackgroundAlertStore.swift"), encoding: .utf8))
        #expect(store.contains("private static func saveState("))
    }

    // MARK: - 19 redirects

    private func runProbe(_ body: String) throws -> String {
        let program = """
            import Foundation
            final class Stub: URLProtocol {
                static let lock = NSLock()
                nonisolated(unsafe) static var requested: [String] = []
                override class func canInit(with request: URLRequest) -> Bool { true }
                override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
                override func stopLoading() {}
                override func startLoading() {
                    let url = request.url!
                    Stub.lock.lock(); Stub.requested.append(url.absoluteString); Stub.lock.unlock()
                    let targets = ["/cross": "https://b.test/", "/lan": "http://192.168.1.10/",
                        "/same": "https://a.test/ok", "/downgrade": "http://a.test/ok",
                        "/port": "https://a.test:8443/ok"]
                    if let location = targets[url.path] {
                        let redirect = HTTPURLResponse(
                            url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": location])!
                        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: location)!), redirectResponse: redirect)
                        return
                    }
                    let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
                    client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                }
            }
            func probe(_ url: String) async -> [String] {
                Stub.requested = []
                _ = await ExternalProbe.httpHealthy(urlString: url, timeout: 5, protocolClasses: [Stub.self])
                return Stub.requested
            }
            \(body)
            """
        return try SourceHarness.run(
            sourceFiles: ["Nodex/Services/Monitoring/ExternalProbe.swift"], program: program)
    }

    @Test func probeRefusesRedirectsToAnotherHostPortOrDowngradedScheme() throws {
        let output = try runProbe("""
            for path in ["cross", "lan", "downgrade", "port"] {
                print(path, await probe("https://a.test/\\(path)"))
            }
            """)
        #expect(output.contains("cross [\"https://a.test/cross\"]"), "\(output)")
        #expect(output.contains("lan [\"https://a.test/lan\"]"), "\(output)")
        #expect(output.contains("downgrade [\"https://a.test/downgrade\"]"), "\(output)")
        #expect(output.contains("port [\"https://a.test/port\"]"), "\(output)")
    }

    @Test func probeStillFollowsSameHostHTTPSRedirects() throws {
        let output = try runProbe("""
            print("same", await probe("https://a.test/same"))
            """)
        #expect(output.contains("same [\"https://a.test/same\", \"https://a.test/ok\"]"), "\(output)")
    }
}

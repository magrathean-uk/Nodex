import Foundation
import Testing

/// Issue #139: the grace periods of quick changes between background and foreground stay apart. The app's own
/// BackgroundSessionKeeper runs with the lifecycle code of ConnectionLifecycleRuntimeTests; only the system call
/// that keeps the process awake is a stand-in, which starts workers and delivers expirations when a scenario says so.
struct BackgroundSessionKeeperRuntimeTests {
    static let output: Result<[String], any Error> = Result {
        func replace(_ old: String, with new: String, in text: String) throws -> String {
            guard text.contains(old) else { throw SourceHarnessError.compileFailed("missing \(old)") }
            return text.replacingOccurrences(of: old, with: new)
        }
        let keeper = try replace(
            "Foundation.ProcessInfo.processInfo.performExpiringActivity", with: "ActivityProvider.shared.perform",
            in: ConnectionLifecycleRuntimeTests.declaration(
                "@MainActor\nfinal class BackgroundSessionKeeper", in: "Nodex/App/BackgroundSessionKeeper.swift"))
        var prelude = try replace(
            """
            final class BackgroundSessionKeeper {
                static let shared = BackgroundSessionKeeper()
                func begin(_ onExpiry: @escaping () -> Void) {}
                func end() {}
            }
            """, with: provider + "\n" + keeper, in: ConnectionLifecycleRuntimeTests.prelude)
        prelude = try replace(
            "static let backgroundGraceSeconds: TimeInterval = 45", with: "static var backgroundGraceSeconds: TimeInterval = 45",
            in: prelude)
        // The small helpers that come before the first scenario.
        let shared = ConnectionLifecycleRuntimeTests.scenarios
        guard let first = shared.range(of: "@MainActor func onboardingFirstPoll()") else {
            throw SourceHarnessError.compileFailed("the first scenario moved")
        }
        return try ConnectionLifecycleRuntimeTests.run(
            prelude: prelude, scenarios: shared[..<first.lowerBound] + "\n" + scenarios)
    }

    static let provider = #"""
    /// Runs each worker on the thread that asked, as the system does, and keeps its block to expire it later.
    final class ActivityProvider: @unchecked Sendable {
        static let shared = ActivityProvider()
        private let lock = NSLock()
        private var blocks: [@Sendable (Bool) -> Void] = []
        private var ended: Set<Int> = []
        private var isHoldingStarts = false
        func perform(withReason reason: String, using block: @escaping @Sendable (Bool) -> Void) {
            let index = lock.withLock { blocks.append(block); return blocks.count - 1 }
            while lock.withLock({ isHoldingStarts }) { Thread.sleep(forTimeInterval: 0.01) }
            block(false)
            lock.withLock { _ = ended.insert(index) }
        }
        func holdStarts(_ hold: Bool) { lock.withLock { isHoldingStarts = hold } }
        var count: Int { lock.withLock { blocks.count } }
        func hasEnded(_ index: Int) -> Bool { lock.withLock { ended.contains(index) } }
        func expire(_ index: Int) { lock.withLock { blocks[index] }(true) }
    }
    """#

    static let scenarios = #"""
    let provider = ActivityProvider.shared

    /// Leaves the app and returns the index of the worker of this grace period.
    @MainActor func leave(_ model: AppViewModel) async -> Int {
        let index = provider.count
        model.sceneDidEnterBackground()
        await waitFor(5) { provider.count > index }
        return index
    }
    @MainActor func connected(_ tag: String) async -> AppViewModel {
        let model = makeModel(tag)
        await model.connect()
        await waitFor(5) { model.connectionState == .connected }
        await pause()
        return model
    }
    @MainActor func closes(_ model: AppViewModel) async -> Int { await model.sshClient.base.closed.count }
    /// Longer than the pause between two checks of a worker.
    @MainActor func ends(_ index: Int) async -> Bool {
        await waitFor(3) { provider.hasEnded(index) }
        return provider.hasEnded(index)
    }

    @MainActor func lateWorker() async {
        let model = await connected("late")
        let before = await closes(model)
        provider.holdStarts(true)
        let a = await leave(model)
        model.sceneDidBecomeActive()
        let b = await leave(model)
        provider.holdStarts(false)
        print("late-a-ends=\(await ends(a)) b-ends=\(provider.hasEnded(b))")
        provider.expire(a)
        await pause()
        print("late-a-expired=\(state(model)) closes=\(await closes(model) - before) grace=\(model.backgroundDisconnectTask != nil)")
        provider.expire(b)
        provider.expire(b)
        await pause()
        print("late-b-expired=\(state(model)) closes=\(await closes(model) - before) b-ends=\(await ends(b))")
    }

    /// The worker of A sleeps between two checks while A ends and B begins.
    @MainActor func sleepingWorker() async {
        let model = await connected("sleeping")
        let a = await leave(model)
        await pause()
        for _ in 0..<3 {
            model.sceneDidBecomeActive()
            model.sceneDidEnterBackground()
        }
        await waitFor(5) { provider.count == a + 4 }
        let b = a + 3
        print("sleeping-a-ends=\(await ends(a)) state=\(state(model))")
        // Of the periods that began in one turn only one goes on.
        await pause(700)
        print("sleeping-running=\((a...b).filter { !provider.hasEnded($0) }.count)")
        model.sceneDidBecomeActive()
        var allEnd = true
        for index in a...b where !(await ends(index)) { allEnd = false }
        print("sleeping-all-end=\(allEnd)")
    }

    /// The expiration was delivered, but its main-actor task runs only after the next period began.
    @MainActor func queuedExpiration() async {
        let model = await connected("queued")
        let before = await closes(model)
        let a = await leave(model)
        provider.expire(a)
        model.sceneDidBecomeActive()
        model.sceneDidEnterBackground()
        await pause()
        print("queued-state=\(state(model)) closes=\(await closes(model) - before)")
        model.sceneDidBecomeActive()
    }

    @MainActor func immediateReturn() async {
        let model = await connected("return")
        let index = provider.count
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await waitFor(5) { provider.count > index }
        let ended = await ends(index)
        provider.expire(index)
        await pause()
        print("return-ends=\(ended) state=\(state(model)) grace=\(model.backgroundDisconnectTask != nil)")
    }

    @MainActor func timeout() async {
        let model = await connected("timeout")
        let before = await closes(model)
        AppViewModel.backgroundGraceSeconds = 0.3
        let index = await leave(model)
        await waitFor(5) { model.connectionState == .disconnected }
        // Not earlier: the timer reads the interval in a task of its own.
        AppViewModel.backgroundGraceSeconds = 45
        let ended = await ends(index)
        provider.expire(index)
        await pause()
        print("timeout-ends=\(ended) state=\(state(model)) closes=\(await closes(model) - before)")
    }

    @MainActor func manualDisconnect() async {
        let model = await connected("manual")
        let before = await closes(model)
        let index = await leave(model)
        model.disconnect()
        let ended = await ends(index)
        provider.expire(index)
        await pause()
        print("manual-ends=\(ended) manual=\(model.isManuallyDisconnected) closes=\(await closes(model) - before)")
    }

    @MainActor func attemptInTheBackground() async {
        let model = makeModel("attempt")
        await model.sshClient.base.holdNext("echo ok", beforeContact: true)
        let attempt = Task { await model.connect() }
        await waitFor(5) { await model.sshClient.base.isHoldingCommand }
        let a = await leave(model)
        model.sceneDidBecomeActive()
        let b = await leave(model)
        provider.expire(a)
        await pause()
        print("attempt-a-expired=\(state(model))")
        provider.expire(b)
        await pause()
        await model.sshClient.base.releaseCommand()
        await attempt.value
        await pause()
        print("attempt-b-expired=\(state(model)) ends=\(await ends(b))")
    }

    Task { @MainActor in
        await lateWorker()
        await sleepingWorker()
        await queuedExpiration()
        await immediateReturn()
        await timeout()
        await manualDisconnect()
        await attemptInTheBackground()
        exit(0)
    }
    dispatchMain()
    """#

    private func expectLines(_ expected: [String]) throws {
        let lines = try Self.output.get()
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func aWorkerNeverOutlivesItsPeriod() throws {
        try expectLines([
            "late-a-ends=true b-ends=false", "sleeping-a-ends=true state=connected", "sleeping-running=1",
            "sleeping-all-end=true", "return-ends=true state=connected grace=false",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func aLateExpirationEndsOnlyItsOwnPeriod() throws {
        try expectLines([
            "late-a-expired=connected closes=0 grace=true", "late-b-expired=disconnected closes=1 b-ends=true",
            "queued-state=connected closes=0", "attempt-a-expired=connecting",
            "attempt-b-expired=disconnected ends=true",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func aPeriodEndsOnceOnTimeoutOrDisconnect() throws {
        try expectLines([
            "timeout-ends=true state=disconnected closes=1", "manual-ends=true manual=true closes=1",
        ])
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        #expect(helpers.contains("private static let backgroundGraceSeconds: TimeInterval = 45"))
    }
}

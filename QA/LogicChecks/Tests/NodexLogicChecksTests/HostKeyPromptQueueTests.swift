import Foundation
import Testing
@testable import NodexLogicChecks

struct HostKeyPromptQueueTests {
    @Test func firstPromptBecomesActiveAndNextPromptQueues() {
        var state = HostKeyPromptQueueState()
        let first = PromptEnvelope(host: "alpha")
        let second = PromptEnvelope(host: "beta")

        state.enqueue(first)
        state.enqueue(second)

        #expect(state.activePrompt == first)
        #expect(state.queuedPrompts == [second])
    }

    @Test func respondingToActivePromptAdvancesQueueFIFO() {
        var state = HostKeyPromptQueueState()
        let first = PromptEnvelope(host: "alpha")
        let second = PromptEnvelope(host: "beta")
        let third = PromptEnvelope(host: "gamma")

        state.enqueue(first)
        state.enqueue(second)
        state.enqueue(third)
        state.respond(to: first.id)

        #expect(state.activePrompt == second)
        #expect(state.queuedPrompts == [third])
    }

    @Test func respondingToQueuedPromptRemovesOnlyThatEntry() {
        var state = HostKeyPromptQueueState()
        let first = PromptEnvelope(host: "alpha")
        let second = PromptEnvelope(host: "beta")
        let third = PromptEnvelope(host: "gamma")
        let fourth = PromptEnvelope(host: "delta")

        for prompt in [first, second, third, fourth] { state.enqueue(prompt) }
        state.respond(to: third.id)

        #expect(state.activePrompt == first)
        #expect(state.queuedPrompts == [second, fourth])

        // An ID that was answered before, or never asked about, changes nothing.
        let afterRemoval = state
        state.respond(to: third.id)
        #expect(state == afterRemoval)
        state.respond(to: UUID())
        #expect(state == afterRemoval)

        state.respond(to: first.id)
        #expect(state.activePrompt == second)
        #expect(state.queuedPrompts == [fourth])
    }

    /// Stand-ins the app's trust adapter (HostKeyTrusting.swift) needs, and saved host keys by host name.
    static let trustSupport = #"""
    final class SSHDiagnosticLog: @unchecked Sendable {
        static let shared = SSHDiagnosticLog()
        func log(_ message: String) {}
    }
    func normalizeSSHFingerprint(_ fingerprint: String) -> String {
        HostKeyTrustLogic.normalizeFingerprint(fingerprint)
    }
    @MainActor final class KnownHostsStore {
        static let shared = KnownHostsStore()
        func candidateSnapshots(host: String, port: Int, username: String) throws -> [KnownHostRecordSnapshot] { [] }
        func markSeen(host: String, port: Int, username: String) throws {}
        func upsert(host: String, port: Int, username: String, info: HostKeyInfo) throws {}
        func recordRejected(host: String, port: Int, username: String, info: HostKeyInfo) throws {}
        func recordRefused(
            host: String, port: Int, username: String, info: HostKeyInfo, reason: HostKeyAutomaticRefusal
        ) throws {}
        func recordMismatch(
            host: String, port: Int, username: String, keyType: String, oldFingerprint: String, newFingerprint: String
        ) throws {}
    }
    @MainActor final class FakeKnownHosts: HostKeyTrustRecordPersisting {
        static let shared = FakeKnownHosts()
        var fingerprints: [String: String] = [:]
        var rejected: Set<String> = []
        var rejections: [String: Int] = [:]
        var refusals: [String: HostKeyAutomaticRefusal] = [:]
        /// Hosts whose rows cannot be saved, as on a full disk.
        var unwritable: Set<String> = []
        struct DiskFull: Error {}
        func snapshots(host: String, port: Int, username: String) throws -> [KnownHostRecordSnapshot] {
            guard let fingerprint = fingerprints[host] else { return [] }
            return [KnownHostRecordSnapshot(
                key: HostKeyTrustLogic.makeKey(host: host, port: port), host: host, port: port, username: username,
                keyType: "ssh-ed25519", fingerprint: fingerprint, lastSeenAt: Date()
            )]
        }
        func markSeen(host: String, port: Int, username: String) throws {
            if unwritable.contains(host) { throw DiskFull() }
        }
        func upsert(host: String, port: Int, username: String, info: HostKeyInfo) throws {
            if unwritable.contains(host) { throw DiskFull() }
            fingerprints[host] = info.fingerprint
        }
        func recordRejected(host: String, port: Int, username: String, info: HostKeyInfo) throws {
            rejected.insert(host)
            rejections[host, default: 0] += 1
        }
        func recordRefused(
            host: String, port: Int, username: String, info: HostKeyInfo, reason: HostKeyAutomaticRefusal
        ) throws {
            refusals[host] = reason
        }
        func recordMismatch(
            host: String, port: Int, username: String, keyType: String, oldFingerprint: String, newFingerprint: String
        ) throws {}
    }
    """#

    /// The app's prompt and alert values and HostKeyPromptCenter (the presenter), cut from their source.
    static func trustTypes() throws -> String {
        let store = "Nodex/Models/Stores/HostKeyTrustStore.swift"
        let values = try [
            "struct HostKeyInfo: Equatable {",
            "struct HostKeyTrustPrompt: Identifiable, Equatable {",
            "struct HostKeyMismatchAlert: Identifiable, Equatable {",
            "enum HostKeyTrustAnswer: Equatable, Sendable {",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: store) }
        let center = try ConnectionLifecycleRuntimeTests.declaration("final class HostKeyPromptCenter {", in: store)
        return values.joined(separator: "\n\n") + "\n\n@MainActor\n@Observable\n" + center
    }

    /// D36 (a), the presenter on its own: the app's trust adapter (HostKeyTrusting.swift) and
    /// HostKeyPromptCenter, compiled from source, show one alert or prompt per host at a time. A first
    /// mismatch shows; a second for the same host while it is on screen does not replace it (the handshake
    /// still fails). Two handshakes to an unknown host at once raise one prompt and both take the user's one
    /// answer; a different key for that host while the prompt is pending fails closed without a prompt.
    /// What the user was never asked is not recorded as the user's rejection, and a second answer for a prompt
    /// (its sheet closing after the first) leaves the next one in the queue alone.
    @Test(.timeLimit(.minutes(5)))
    func presenterShowsOneAlertOrPromptPerHost() throws {
        let program = """
        import Foundation
        import NodexCore
        import Observation

        enum SSHError: Error, LocalizedError, Sendable {
            case hostKeyMismatch(host: String, oldFingerprint: String, newFingerprint: String)
            case hostKeyNotTrusted(host: String)
            case hostKeyStoreFailed(String)
            var errorDescription: String? { "\\(self)" }
        }
        enum HostKeyHoldCheck { @TaskLocal static var userRejected: (@MainActor @Sendable (SSHError) -> Void)? }
        \(Self.trustSupport)
        \(try Self.trustTypes())
        \(Self.presenterScenarios)
        """
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/Services/SSH/Client/HostKeyTrusting.swift"],
            program: program,
            linkNodexCore: true
        )
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        for line in [
            "mismatch-first=shown",
            "mismatch-duplicate=suppressed outcome=changed",
            "prompt-after-answer=none",
            "prompt-outcomes=trusted,trusted",
            "other-key-prompt=none outcome=rejected",
            "other-key-audit rejected=false refused=otherKeyPending",
            "held-host prompt=none outcome=rejected rejected=false refused=endpointHeld",
            "closing-sheet next-prompt=two.example first=trusted second=trusted",
            "unsaved-last-seen outcome=trusted",
            "unsaved-key outcome=store-failed rejected=false",
            "withdrawn-prompt=gone outcome=cancelled rejected=false",
            "withdrawn-owner follower-prompt=shown outcome=trusted rejected=false",
            "reject-then-cancel outcome=rejected rejected=true",
            "cancelled-check-other-key outcome=cancelled rejected=false held=false prompt=owner",
            "cancelled-follower outcome=cancelled before-answer=true rejections=1 owner=rejected",
            "unattended-unknown outcome=rejected prompt=none held=false recorded=false",
            "unattended-changed outcome=changed alert=none",
            "unattended-known outcome=trusted",
        ] {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    static let presenterScenarios = #"""
    @MainActor func pause(_ milliseconds: UInt64 = 100) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }
    @MainActor func waitFor(_ seconds: Double, _ condition: @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !condition() { await pause(20) }
    }
    func key(_ fingerprint: String) -> HostKeyInfo {
        HostKeyInfo(keyType: "ssh-ed25519", fingerprint: fingerprint, publicKey: "pub")
    }
    @MainActor var heldHosts: [String] = []
    /// One handshake's host-key step, as HostKeyVerifier runs it (its own main-actor task).
    /// `mayPrompt` false is a background check's.
    func handshake(_ host: String, _ fingerprint: String, mayPrompt: Bool = true) -> Task<String, Never> {
        Task { @MainActor in
            do {
                try await HostKeyHoldCheck.$userRejected.withValue({ _ in heldHosts.append(host) }) {
                    try await KnownHostsTrustAdapter(records: FakeKnownHosts.shared, mayPrompt: mayPrompt)
                        .validate(host: host, port: 22, username: "root", info: key(fingerprint))
                }
                return "trusted"
            } catch SSHError.hostKeyMismatch {
                return "changed"
            } catch SSHError.hostKeyStoreFailed {
                return "store-failed"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "rejected"
            }
        }
    }

    /// A background check runs without the user: an unknown key ends the attempt at once and records no
    /// decision, a changed one shows no alert, and the next server is checked as usual.
    @MainActor func unattended() async {
        let center = HostKeyPromptCenter.shared
        let unknown = await handshake("n.example", "SHA256:k", mayPrompt: false).value
        let prompt = center.activePrompt == nil ? "none" : "shown"
        let recorded = FakeKnownHosts.shared.rejected.contains("n.example")
        print("unattended-unknown outcome=\(unknown) prompt=\(prompt) held=\(heldHosts.contains("n.example")) recorded=\(recorded)")
        FakeKnownHosts.shared.fingerprints["c.example"] = "SHA256:old"
        let changed = await handshake("c.example", "SHA256:new", mayPrompt: false).value
        print("unattended-changed outcome=\(changed) alert=\(center.activeMismatch == nil ? "none" : "shown")")
        print("unattended-known outcome=\(await handshake("c.example", "SHA256:old", mayPrompt: false).value)")
    }

    @MainActor func scenarios() async {
        await unattended()
        let center = HostKeyPromptCenter.shared
        FakeKnownHosts.shared.fingerprints["m.example"] = "SHA256:old"

        _ = await handshake("m.example", "SHA256:new").value
        let first = center.activeMismatch?.id
        print("mismatch-first=\(first == nil ? "none" : "shown")")
        let duplicate = await handshake("m.example", "SHA256:new").value
        print("mismatch-duplicate=\(center.activeMismatch?.id == first ? "suppressed" : "shown") outcome=\(duplicate)")
        center.clearMismatch()

        let a = handshake("u.example", "SHA256:k")
        await waitFor(2) { center.activePrompt != nil }
        let b = handshake("u.example", "SHA256:k")
        await pause()
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        await pause()
        print("prompt-after-answer=\(center.activePrompt == nil ? "none" : "another")")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        print("prompt-outcomes=\(await a.value),\(await b.value)")

        let c = handshake("v.example", "SHA256:k1")
        await waitFor(2) { center.activePrompt != nil }
        let d = handshake("v.example", "SHA256:k2")  // another key for the same host meanwhile
        await pause()
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        await pause()
        let another = center.activePrompt
        if let prompt = another { center.respondToPrompt(id: prompt.id, trust: true) }
        _ = await c.value
        print("other-key-prompt=\(another == nil ? "none" : "shown") outcome=\(await d.value)")
        let vRejected = FakeKnownHosts.shared.rejected.contains("v.example")
        let vRefusal = FakeKnownHosts.shared.refusals["v.example"].map { "\($0)" } ?? "none"
        print("other-key-audit rejected=\(vRejected) refused=\(vRefusal)")

        // A host the app holds: nothing is shown, and the refusal is not the user's.
        center.holdPresentation(for: UUID(), host: "h.example", port: 22)
        let heldTask = handshake("h.example", "SHA256:k")
        await pause()
        let heldPrompt = center.activePrompt
        if let prompt = heldPrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        let heldOutcome = await heldTask.value
        let hRejected = FakeKnownHosts.shared.rejected.contains("h.example")
        let hRefusal = FakeKnownHosts.shared.refusals["h.example"].map { "\($0)" } ?? "none"
        print("held-host prompt=\(heldPrompt == nil ? "none" : "shown") outcome=\(heldOutcome) rejected=\(hRejected) refused=\(hRefusal)")

        // Two unknown hosts at once: the first sheet closes after its answer, when the second is already active.
        let one = handshake("one.example", "SHA256:k")
        await waitFor(2) { center.activePrompt != nil }
        let two = handshake("two.example", "SHA256:k")
        await pause()
        if let shown = center.activePrompt {
            center.respondToPrompt(id: shown.id, trust: true)
            center.respondToPrompt(id: shown.id, trust: false)
        }
        await pause()
        let nextPrompt = center.activePrompt
        if let prompt = nextPrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        let oneOutcome = await one.value
        let twoOutcome = await two.value
        print("closing-sheet next-prompt=\(nextPrompt?.host ?? "none") first=\(oneOutcome) second=\(twoOutcome)")

        // A full disk: a key that matches is still trusted; one the user has just accepted is not used unsaved.
        FakeKnownHosts.shared.fingerprints["full.example"] = "SHA256:k"
        FakeKnownHosts.shared.unwritable = ["full.example", "new.example"]
        print("unsaved-last-seen outcome=\(await handshake("full.example", "SHA256:k").value)")
        let unsaved = handshake("new.example", "SHA256:k")
        await waitFor(2) { center.activePrompt != nil }
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        let unsavedOutcome = await unsaved.value
        print("unsaved-key outcome=\(unsavedOutcome) rejected=\(FakeKnownHosts.shared.rejected.contains("new.example"))")

        // D74: the connect that asked ends (auth timeout, cancel, close) while its prompt is up.
        let e = handshake("w.example", "SHA256:k")
        await waitFor(2) { center.activePrompt != nil }
        e.cancel()
        let withdrawn = await e.value
        await pause()
        let saved = FakeKnownHosts.shared.rejected.contains("w.example")
        print("withdrawn-prompt=\(center.activePrompt == nil ? "gone" : "waiting") outcome=\(withdrawn) rejected=\(saved)")

        // D75: the prompt's own connect ends while a second connect to that host and key follows it. The
        // follower, still live, asks again (no rejection recorded) and takes the user's answer.
        let f = handshake("x.example", "SHA256:k")
        await waitFor(2) { center.activePrompt != nil }
        let g = handshake("x.example", "SHA256:k")
        await pause()
        f.cancel()
        _ = await f.value
        await waitFor(2) { center.activePrompt != nil }
        let reshown = center.activePrompt != nil
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        let followed = await g.value
        let xRejected = FakeKnownHosts.shared.rejected.contains("x.example")
        print("withdrawn-owner follower-prompt=\(reshown ? "shown" : "none") outcome=\(followed) rejected=\(xRejected)")

        // D75: the user rejects, and the connect ends before the adapter resumes: the rejection stands.
        let h = handshake("y.example", "SHA256:k")
        await waitFor(2) { center.activePrompt != nil }
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }
        h.cancel()
        let rejectedOutcome = await h.value
        let yRejected = FakeKnownHosts.shared.rejected.contains("y.example")
        print("reject-then-cancel outcome=\(rejectedOutcome) rejected=\(yRejected)")

        // D90: a check cancelled before it runs, for another key while a prompt is pending, records no
        // rejection and holds nothing; the pending prompt stays for its owner.
        let o = handshake("p.example", "SHA256:k1")
        await waitFor(2) { center.activePrompt != nil }
        let q = handshake("p.example", "SHA256:k2")
        q.cancel()
        let qOutcome = await q.value
        let qRejected = FakeKnownHosts.shared.rejected.contains("p.example")
        let qHeld = heldHosts.contains("p.example")
        let ownerPrompt = center.activePrompt?.fingerprint == "SHA256:k1" ? "owner" : "lost"
        print("cancelled-check-other-key outcome=\(qOutcome) rejected=\(qRejected) held=\(qHeld) prompt=\(ownerPrompt)")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: true) }
        _ = await o.value

        // D90: a follower whose connect ends leaves the prompt at once; the Reject typed afterwards is the
        // owner's alone.
        let r = handshake("z.example", "SHA256:k")
        await waitFor(2) { center.activePrompt != nil }
        let s = handshake("z.example", "SHA256:k")
        await pause()
        s.cancel()
        var sDone = false
        Task { @MainActor in _ = await s.value; sDone = true }
        await waitFor(2) { sDone }
        let beforeAnswer = sDone
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }
        let sOutcome = await s.value
        let rOutcome = await r.value
        let rejections = FakeKnownHosts.shared.rejections["z.example", default: 0]
        print("cancelled-follower outcome=\(sOutcome) before-answer=\(beforeAnswer) rejections=\(rejections) owner=\(rOutcome)")
    }

    DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
        print("harness-timeout")
        exit(3)
    }
    Task { @MainActor in
        await scenarios()
        exit(0)
    }
    dispatchMain()
    """#
}

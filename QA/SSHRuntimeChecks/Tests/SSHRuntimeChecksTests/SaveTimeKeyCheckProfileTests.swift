import Foundation
import Testing
@testable import SSHRuntimeChecks

/// #298: how long Save in the server settings holds the main actor when it has to open the key itself. That happens
/// when Save comes before the check that follows typing has an answer. It also happens however late Save comes for a
/// library key whose passphrase is the text already in the field, because only a change of that text starts the check,
/// and for a key file from an old version, which the check does not cover. A library key costs the same as an immediate
/// Save. The times belong to the machine, so it only runs when asked, and in release:
///
///     NODEX_KEY_CHECK_PROFILE=1 swift test -c release -Xswiftc -enable-testing \
///         --package-path QA/SSHRuntimeChecks --filter SaveTimeKeyCheckProfileTests
struct SaveTimeKeyCheckProfileTests {
    private static let passphrase = "correct horse"

    // The two closures that ServerDetailView.persist() passes to the save decision, without its early return for an
    // answer that is there already. ServerDetailPersistenceTests pins both lines in the view.
    private static func keyOpens(_ data: Data, _ passphrase: String?) -> Bool {
        (try? validatePrivateKeyData(data, passphrase: passphrase)) != nil
    }

    private static func readKeyFile(_ path: String) -> Data? {
        try? Data(contentsOf: URL(fileURLWithPath: path))
    }

    /// Prints the median and the slowest of `runs`, and returns what every run answered.
    @MainActor
    private static func measure(_ name: String, runs: Int = 5, _ work: () -> Bool) -> Set<Bool> {
        var answers: Set<Bool> = []
        let times = (0..<runs).map { _ in
            ContinuousClock().measure { answers.insert(work()) } / .milliseconds(1)
        }.sorted()
        print(String(format: "%@: median %.3f ms, slowest %.3f ms, runs %d", name, times[runs / 2], times[runs - 1], runs))
        return answers
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NODEX_KEY_CHECK_PROFILE"] == "1"), .timeLimit(.minutes(5)))
    @MainActor
    func measureTheKeyCheckOfAnEarlySave() async throws {
        #if DEBUG
        print("Debug build: the key derivation is not optimised, so these times are too long.")
        #endif
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-save-profile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // 16 rounds was the default of ssh-keygen for years and 24 is the newer one; 1024 is the most that Nodex takes.
        let keys: [(name: String, arguments: [String], runs: Int)] = [
            ("Ed25519, no passphrase", ["-t", "ed25519", "-N", ""], 5),
            ("Ed25519, 16 rounds", ["-t", "ed25519", "-a", "16", "-N", Self.passphrase], 5),
            ("Ed25519, 24 rounds", ["-t", "ed25519", "-a", "24", "-N", Self.passphrase], 5),
            ("RSA 4096, 24 rounds", ["-t", "rsa", "-b", "4096", "-a", "24", "-N", Self.passphrase], 5),
            ("Ed25519, 100 rounds", ["-t", "ed25519", "-a", "100", "-N", Self.passphrase], 5),
            ("Ed25519, 1024 rounds", ["-t", "ed25519", "-a", "1024", "-N", Self.passphrase], 1),
        ]
        for (index, key) in keys.enumerated() {
            let path = directory.appendingPathComponent("id\(index)").path
            try GeneratedKey.run("ssh-keygen", ["-q", "-Z", "aes256-ctr", "-C", "", "-f", path] + key.arguments)
            let data = try #require(Self.readKeyFile(path))

            #expect(Self.measure("immediate Save, \(key.name)", runs: key.runs) {
                Self.keyOpens(data, Self.passphrase)
            } == [true])
            #expect(Self.measure("key file Save, \(key.name)", runs: key.runs) {
                Self.readKeyFile(path).map { Self.keyOpens($0, Self.passphrase) } ?? false
            } == [true])
            #expect(Self.measure("key file read alone, \(key.name)") { Self.readKeyFile(path) == data } == [true])

            // The answer that typing leaves behind, which Save uses when it is there.
            let check = await SSHKeyCheck.run(data, passphrase: Self.passphrase)
            #expect(Self.measure("Save with the answer ready, \(key.name)") {
                check.isFor(data, passphrase: Self.passphrase) && check.problem == nil
            } == [true])
        }

        // A wrong passphrase costs the same and must not be saved; a file that is gone costs no derivation.
        let encrypted = try #require(Self.readKeyFile(directory.appendingPathComponent("id2").path))
        #expect(Self.measure("immediate Save, wrong passphrase, 24 rounds") {
            Self.keyOpens(encrypted, "incorrect horse")
        } == [false])
        #expect(Self.measure("key file Save, file missing") {
            Self.readKeyFile(directory.appendingPathComponent("gone").path) != nil
        } == [false])
    }
}

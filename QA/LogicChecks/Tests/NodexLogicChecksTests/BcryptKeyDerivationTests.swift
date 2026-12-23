import Foundation
import Testing

/// Runs the app's own bcrypt_pbkdf (BcryptKDF.swift and its C sources) against known answers. OpenSSH encrypts
/// private keys with it, so one wrong byte turns a right passphrase into a refused key.
struct BcryptKeyDerivationTests {
    private struct Answer {
        let password: String
        let salt: [UInt8]
        let rounds: Int
        let derived: String
    }

    /// The first is a published bcrypt_pbkdf test vector; the others come from the Python bcrypt package. All are
    /// invented inputs. 48 bytes and 16 rounds are what ssh-keygen used for an AES-256 key for years, 24 rounds
    /// what it uses now.
    private static let answers = [
        Answer(
            password: "password", salt: Array("salt".utf8), rounds: 4,
            derived: "5bbf0cc293587f1c3635555c27796598d47e579071bf427e9d8fbe842aba34d9"),
        Answer(
            password: "correct horse", salt: Array(0..<16), rounds: 16,
            derived: "6bd628cd9202c5d0cb3e47dc1332be0162d3d4262dac8dac9f00998434479f36930c217fd05e33a7e77e207f680659d2"),
        Answer(
            password: "correct horse", salt: Array(0..<16), rounds: 24,
            derived: "e7620818cc5cdd025f56901c55b4356405dac6fc6905da97bfaf9f6672a4cad1"
                + "b56d547fdc446168b118c706775e8d3bdec312e858376ac0e7bcba44dfea2d10"),
    ]

    @Test(.timeLimit(.minutes(5)))
    func derivedKeysMatchKnownAnswers() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-bcrypt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let encryption = "Nodex/Services/SSH/Encryption/"
        let objects = try SourceHarness.compileC(
            [encryption + "CBcrypt/bcrypt-kdf.c", encryption + "CBcrypt/blf.c"], into: directory)
        // The app gets SHA512 from the swift-crypto package, whose API is CryptoKit's.
        let wrapper = directory.appendingPathComponent("BcryptKDF.swift")
        let source = try String(contentsOf: SourceHarness.repoFile(encryption + "BcryptKDF.swift"), encoding: .utf8)
        try #require(source.contains("import Crypto\n"))
        try source.replacingOccurrences(of: "import Crypto\n", with: "import CryptoKit\n")
            .write(to: wrapper, atomically: true, encoding: .utf8)

        let calls = Self.answers.map {
            """
            show(try BcryptKDF.deriveKey(
                password: Data("\($0.password)".utf8), salt: Data(\($0.salt)), rounds: \($0.rounds), length: \($0.derived.count / 2)))
            """
        }.joined(separator: "\n")
        let output = try SourceHarness.run(
            sourceFiles: objects + [wrapper.path],
            program: """
                import Foundation

                func show(_ key: Data) { print(key.map { String(format: "%02x", $0) }.joined()) }
                \(calls)
                """,
            bridgingHeader: encryption + "CBcrypt/include/bcrypt-kdf.h")
        #expect(output.split(separator: "\n").map(String.init) == Self.answers.map(\.derived))
    }
}

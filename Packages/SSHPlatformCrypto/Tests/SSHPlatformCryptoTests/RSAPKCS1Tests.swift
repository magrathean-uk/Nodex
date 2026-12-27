import Crypto
import CryptoExtras
import Foundation
import Testing

@testable import SSHPlatformCrypto

/// The numbers of a throwaway key that ssh-keygen makes for the test.
private struct TestKey {
    /// Version, n, e, d, p, q, d mod p-1, d mod q-1, coefficient.
    let numbers: [Data]

    init(bits: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-crypto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("id").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        process.arguments = ["-q", "-t", "rsa", "-b", "\(bits)", "-m", "PEM", "-N", "", "-C", "", "-f", path]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let body = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("-") }
        var der = try #require(Data(base64Encoded: body.joined()))[...]
        func length() -> Int {
            let first = Int(der.removeFirst())
            guard first >= 0x80 else { return first }
            return (0..<first - 0x80).reduce(0) { length, _ in length << 8 | Int(der.removeFirst()) }
        }
        der.removeFirst()
        _ = length()
        var numbers: [Data] = []
        while !der.isEmpty {
            der.removeFirst()
            let count = length()
            numbers.append(Data(der.prefix(count)))
            der = der.dropFirst(count)
        }
        try #require(numbers.count == 9)
        self.numbers = numbers
    }

    var publicNumbers: RSAPublicNumbers { RSAPublicNumbers(modulus: numbers[1], exponent: numbers[2]) }

    func privateNumbers(replacing index: Int? = nil, with value: Data = Data()) -> RSAPrivateNumbers {
        var numbers = numbers
        if let index { numbers[index] = value }
        return RSAPrivateNumbers(
            publicNumbers: RSAPublicNumbers(modulus: numbers[1], exponent: numbers[2]),
            privateExponent: numbers[3], prime1: numbers[4], prime2: numbers[5], coefficient: numbers[8])
    }

    var library: _RSA.Signing.PrivateKey {
        get throws { try .init(n: numbers[1], e: numbers[2], d: numbers[3], p: numbers[4], q: numbers[5]) }
    }
}

struct RSAPKCS1Tests {
    private static func librarySignature(
        _ message: Data, _ hash: RSAPKCS1.Hash, _ key: _RSA.Signing.PrivateKey
    ) throws -> Data {
        switch hash {
        case .sha1: try key.signature(for: Insecure.SHA1.hash(data: message), padding: .insecurePKCS1v1_5).rawRepresentation
        case .sha256: try key.signature(for: SHA256.hash(data: message), padding: .insecurePKCS1v1_5).rawRepresentation
        case .sha512: try key.signature(for: SHA512.hash(data: message), padding: .insecurePKCS1v1_5).rawRepresentation
        }
    }

    /// PKCS#1 v1.5 has no random part, so the signature must be the same bytes as that of the library that did this
    /// before. Lengths that are not a multiple of eight or of a word are in the list on purpose.
    @Test(arguments: [2048, 2050, 2056, 3070, 3072, 4096, 8192])
    func signsLikeCryptoExtras(bits: Int) throws {
        let key = try TestKey(bits: bits), library = try key.library
        for hash in RSAPKCS1.Hash.allCases {
            for message in [Data(), Data("sign-in".utf8), Data((0..<1000).map { UInt8(truncatingIfNeeded: $0) })] {
                let signature = try RSAPKCS1.signature(for: message, hash: hash, key: key.privateNumbers())
                #expect(signature.count == (bits + 7) / 8)
                #expect(try signature == Self.librarySignature(message, hash, library))
                #expect(RSAPKCS1.isValid(signature, for: message, hash: hash, key: key.publicNumbers))
            }
        }
    }

    #if canImport(Security)
    /// CryptoExtras takes no key of these sizes, so the public half of the key is the judge here, and sshd in the
    /// tests of the app.
    @Test(arguments: [2041, 2047])
    func signsWithAKeyThatLacksAFewBits(bits: Int) throws {
        let key = try TestKey(bits: bits), message = Data("sign-in".utf8)
        for hash in RSAPKCS1.Hash.allCases {
            let signature = try RSAPKCS1.signature(for: message, hash: hash, key: key.privateNumbers())
            #expect(signature.count == 256)
            #expect(RSAPKCS1.isValid(signature, for: message, hash: hash, key: key.publicNumbers))
            #expect(!RSAPKCS1.isValid(signature, for: Data("other".utf8), hash: hash, key: key.publicNumbers))
        }
    }
    #endif

    /// Against numbers from elsewhere, with the smaller prime first.
    @Test
    func givesTheKnownSignatures() throws {
        let numbers = RSAPublicNumbers(modulus: KnownRSA.modulus, exponent: KnownRSA.exponent)
        let key = RSAPrivateNumbers(
            publicNumbers: numbers, privateExponent: KnownRSA.privateExponent,
            prime1: KnownRSA.prime1, prime2: KnownRSA.prime2, coefficient: KnownRSA.coefficient)
        for (hash, known) in [
            (RSAPKCS1.Hash.sha1, KnownRSA.signatureSHA1), (.sha256, KnownRSA.signatureSHA256),
            (.sha512, KnownRSA.signatureSHA512),
        ] {
            #expect(try RSAPKCS1.signature(for: KnownRSA.message, hash: hash, key: key) == known)
            #expect(RSAPKCS1.isValid(known, for: KnownRSA.message, hash: hash, key: numbers))
        }
    }

    @Test
    func refusesEverySignatureButTheRightOne() throws {
        let key = try TestKey(bits: 2048), other = try TestKey(bits: 2048)
        let message = Data("sign-in".utf8)
        let signature = try RSAPKCS1.signature(for: message, hash: .sha256, key: key.privateNumbers())
        func valid(_ signature: Data, _ message: Data, _ hash: RSAPKCS1.Hash, _ key: TestKey) -> Bool {
            RSAPKCS1.isValid(signature, for: message, hash: hash, key: key.publicNumbers)
        }
        #expect(valid(signature, message, .sha256, key))
        #expect(!valid(signature, message, .sha512, key))
        #expect(!valid(signature, message, .sha1, key))
        #expect(!valid(signature, Data("other".utf8), .sha256, key))
        #expect(!valid(signature, message, .sha256, other))
        #expect(!valid(Data([0]) + signature, message, .sha256, key))
        #expect(!valid(signature.dropLast(), message, .sha256, key))
        #expect(!valid(Data(), message, .sha256, key))
        #expect(!valid(Data(repeating: 0, count: 256), message, .sha256, key))
        for index in [0, 100, 255] {
            var damaged = signature
            damaged[index] ^= 1
            #expect(!valid(damaged, message, .sha256, key))
        }
    }

    /// Zero bytes in front, as a key file may have them, change nothing.
    @Test
    func leadingZerosDoNotMatter() throws {
        let key = try TestKey(bits: 2048), message = Data("sign-in".utf8)
        let expected = try RSAPKCS1.signature(for: message, hash: .sha512, key: key.privateNumbers())
        for index in [1, 2, 3, 4, 5, 8] {
            let padded = key.privateNumbers(replacing: index, with: Data(count: 40) + key.numbers[index])
            #expect(try RSAPKCS1.signature(for: message, hash: .sha512, key: padded) == expected)
            #expect(RSAPKCS1.isValid(expected, for: message, hash: .sha512, key: padded.publicNumbers))
        }
    }

    /// Numbers from different keys, damaged ones, zero and nothing give an error and never a signature.
    @Test
    func numbersThatDoNotBelongTogetherNeverSign() throws {
        let key = try TestKey(bits: 2048), other = try TestKey(bits: 2048), message = Data("sign-in".utf8)
        for index in [1, 2, 3, 4, 5] {
            var damaged = key.numbers[index]
            damaged[damaged.startIndex + damaged.count / 2] ^= 0x10
            var values = [damaged, Data(), Data(count: 8), Data([1]), Data([2]), Data(repeating: 0xff, count: 4_000)]
            if index != 2 { values.append(other.numbers[index]) }  // every key has the exponent 65537
            if index >= 4 { values += [Data(key.numbers[1]), Data(repeating: 0xff, count: 256)] }  // as long as the modulus
            for value in values {
                #expect(throws: (any Error).self, "number \(index), \(value.count) bytes") {
                    try RSAPKCS1.signature(for: message, hash: .sha256, key: key.privateNumbers(replacing: index, with: value))
                }
            }
        }
    }

    /// The coefficient belongs to the primes in the other order, as OpenPGP counts them.
    @Test
    func primesInTheOtherOrderSignTheSame() throws {
        let key = try TestKey(bits: 2048), message = Data("sign-in".utf8)
        let swapped = RSAPrivateNumbers(
            publicNumbers: key.publicNumbers, privateExponent: key.numbers[3],
            prime1: key.numbers[5], prime2: key.numbers[4], coefficient: key.numbers[8])
        for hash in RSAPKCS1.Hash.allCases {
            #expect(
                try RSAPKCS1.signature(for: message, hash: hash, key: swapped)
                    == RSAPKCS1.signature(for: message, hash: hash, key: key.privateNumbers()))
        }
    }

    @Test(arguments: [1024, 2040])
    func refusesAShortKey(bits: Int) throws {
        let key = try TestKey(bits: bits), message = Data("sign-in".utf8)
        #expect(throws: RSAPKCS1.Failure.unsupportedKeySize) {
            try RSAPKCS1.signature(for: message, hash: .sha256, key: key.privateNumbers())
        }
        #expect(!RSAPKCS1.isValid(Data(repeating: 1, count: bits / 8), for: message, hash: .sha256, key: key.publicNumbers))
    }

    #if canImport(Security)
    /// Security signs with the coefficient of the file; CryptoExtras calculates its own.
    @Test
    func aDamagedCoefficientNeverSigns() throws {
        let key = try TestKey(bits: 2048)
        var damaged = key.numbers[8]
        damaged[damaged.startIndex + 60] ^= 0x10
        for value in [damaged, Data(), Data([1])] {
            #expect(throws: (any Error).self) {
                try RSAPKCS1.signature(
                    for: Data("sign-in".utf8), hash: .sha256, key: key.privateNumbers(replacing: 8, with: value))
            }
        }
    }
    #endif

    /// What a hostile server can send as its key. The old library refused the same ones, except for the upper size.
    @Test
    func refusesPublicNumbersOutsideTheRules() throws {
        let key = try TestKey(bits: 2048), message = Data("sign-in".utf8)
        let signature = try RSAPKCS1.signature(for: message, hash: .sha256, key: key.privateNumbers())
        func valid(modulus: Data? = nil, exponent: Data? = nil, signature: Data) -> Bool {
            let numbers = RSAPublicNumbers(modulus: modulus ?? key.numbers[1], exponent: exponent ?? key.numbers[2])
            return RSAPKCS1.isValid(signature, for: message, hash: .sha256, key: numbers)
        }
        #expect(valid(signature: signature))
        let exponents: [[UInt8]] = [[], [0], [1], [2], [1, 0, 0], [2, 0, 0, 0, 1], [UInt8](repeating: 0xff, count: 256)]
        for exponent in exponents { #expect(!valid(exponent: Data(exponent), signature: signature)) }
        let even = key.numbers[1].dropLast() + [key.numbers[1].last! & 0xfe]
        for modulus in [Data(), Data(count: 256), Data([3]), even, Data(repeating: 0xff, count: 1025), Data(repeating: 0xff, count: 60_000)] {
            #expect(!valid(modulus: modulus, signature: signature))
            #expect(!valid(modulus: modulus, signature: Data(repeating: 1, count: modulus.count)))
        }
        #expect(throws: RSAPKCS1.Failure.unsupportedKeySize) {
            try RSAPKCS1.signature(
                for: message, hash: .sha256, key: key.privateNumbers(replacing: 1, with: Data(repeating: 0xff, count: 1025)))
        }
    }

    /// Against the numbers that ssh-keygen wrote into the file.
    @Test(arguments: [1024, 2050, 4096])
    func remainderGivesTheExponentsOfTheKeyFile(bits: Int) throws {
        let numbers = try TestKey(bits: bits).numbers.map(BigNumber.significant)
        #expect(BigNumber.remainder(numbers[3], dividingBy: BigNumber.decrementingOdd(numbers[4])) == numbers[6])
        #expect(BigNumber.remainder(numbers[3], dividingBy: BigNumber.decrementingOdd(numbers[5])) == numbers[7])
    }

    @Test
    func arithmeticOfSmallNumbers() {
        func bytes(_ value: UInt64) -> [UInt8] { BigNumber.significant(withUnsafeBytes(of: value.bigEndian) { Data($0) }) }
        let values: [UInt64] = [0, 1, 2, 3, 255, 256, 257, 65_537, 1 << 32, (1 << 63) - 1, 1 << 63, .max - 1, .max]
        for dividend in values {
            for divisor in values where divisor != 0 {
                #expect(BigNumber.remainder(bytes(dividend), dividingBy: bytes(divisor)) == bytes(dividend % divisor))
            }
            for other in values {
                let (high, low) = dividend.multipliedFullWidth(by: other)
                let both = [high, low].reduce(into: Data()) { data, word in withUnsafeBytes(of: word.bigEndian) { data += $0 } }
                #expect(BigNumber.product(bytes(dividend), bytes(other)) == BigNumber.significant(both))
            }
            #expect(BigNumber.remainder(bytes(dividend), dividingBy: []) == [])
            #expect(BigNumber.remainder(bytes(dividend), dividingBy: [0, 0]) == [])
        }
    }
}

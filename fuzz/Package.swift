// swift-tools-version: 6.0
//
// Fuzz-only package for Nodex parser code. It never ships; nothing in the app depends on it.
//
// Product sources are compiled unchanged through symlinks under Sources/ (SwiftPM refuses paths outside the
// package root; make-links.sh recreates them), so the OpenSSH key parser, the agent server, Parsers.swift and
// the vendored NIOSSH are built here with the same files as in the app but with:
//   - -enable-testing, so the harnesses can `@testable import` modules whose types are internal,
//   - fuzz-only shim modules named `CommonCrypto` (AES-CTR over swift-crypto's CryptoExtras) and `os` (a no-op
//     Logger), so Apple-only imports resolve on Linux.
// Build with hostman-build.sh (adds -sanitize=fuzzer,address to every Swift module and C target).
import PackageDescription

let harnessSettings: [SwiftSetting] = [.unsafeFlags(["-parse-as-library"])]
let testableSettings: [SwiftSetting] = [.unsafeFlags(["-enable-testing"])]

let nio: [Target.Dependency] = [
    .product(name: "NIOCore", package: "swift-nio"),
    .product(name: "NIOEmbedded", package: "swift-nio"),
    .product(name: "NIOFoundationCompat", package: "swift-nio"),
]

func harness(_ name: String, _ deps: [Target.Dependency] = []) -> Target {
    .executableTarget(name: name, dependencies: deps, swiftSettings: harnessSettings)
}

let package = Package(
    name: "NodexFuzz",
    products: [
        .executable(name: "openssh-key", targets: ["openssh-key"]),
        .executable(name: "ssh-agent", targets: ["ssh-agent"]),
        .executable(name: "nodex-parsers", targets: ["nodex-parsers"]),
        .executable(name: "nodex-core-output", targets: ["nodex-core-output"]),
        .executable(name: "nodex-core-input", targets: ["nodex-core-input"]),
        .executable(name: "seedgen", targets: ["seedgen"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.103.0"),
        // The range of the app, which imports CryptoExtras for RSA and AES-CTR.
        .package(url: "https://github.com/apple/swift-crypto", from: "5.0.0"),
        .package(url: "https://github.com/apple/swift-atomics.git", from: "1.3.1"),
    ],
    targets: [
        // Fuzz-only shims: let Apple-only imports resolve on Linux.
        .target(
            name: "CommonCrypto",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(name: "os", swiftSettings: [.swiftLanguageMode(.v5)]),

        // Unchanged product sources (symlinks into Packages/ and Nodex/).
        // NodexCore is compiled from its own sources (symlink) rather than as a package dependency because
        // SensorsOutputParser.swift calls CFGetTypeID/CFBooleanGetTypeID with only `import Foundation`, which does not
        // expose CoreFoundation on Linux; `-import-module CoreFoundation` supplies the import without editing the file.
        .target(
            name: "NodexCore",
            swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-Xfrontend", "-import-module", "-Xfrontend", "CoreFoundation"])]
        ),
        // NIOSSH is built without the hybrid ML-KEM-768 + X25519 exchange: that code is behind
        // `#if canImport(CryptoKit) && compiler(>=6.2)`, takes MLKEM768 from Apple's CryptoKit and is
        // exercised by the Termex campaign (ssh-hybrid-kex, ssh-kex). No module called CryptoKit exists here, so the
        // guard stays false on Linux.
        .target(
            name: "NIOSSH",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "Atomics", package: "swift-atomics"),
            ],
            exclude: ["Docs.docc"],
            swiftSettings: [.swiftLanguageMode(.v5)] + testableSettings
        ),
        .target(
            name: "CBcrypt",
            path: "Sources/CBcrypt",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-fsanitize=fuzzer-no-link,address", "-O1", "-g"])]
        ),
        // OpenSSHKeyParser, RSAKeySupport, BcryptKDF, AgentProtocol and AgentServerHandler are one module because
        // the agent uses RSAKeyMaterial/RSAKeySupport (internal). The app reaches CBcrypt through its bridging
        // header (Nodex-Bridging-Header.h); here `-import-module CBcrypt` makes the C functions visible to every file.
        .target(
            name: "NodexSSH",
            dependencies: [
                "NIOSSH", "CBcrypt", "CommonCrypto",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-Xfrontend", "-import-module", "-Xfrontend", "CBcrypt"])]
                + testableSettings
        ),
        // Parsers.swift + the model types it returns (extracted from Models.swift by make-links.sh).
        .target(
            name: "NodexParsersLib",
            dependencies: [
                "os", "NodexCore",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)] + testableSettings
        ),

        // Harnesses.
        harness("openssh-key", ["NodexSSH", "NIOSSH", "CommonCrypto"] + nio),
        harness("ssh-agent", ["NodexSSH", .product(name: "Crypto", package: "swift-crypto")] + nio),
        harness("nodex-parsers", ["NodexParsersLib", "NodexCore"]),
        harness("nodex-core-output", ["NodexCore"]),
        harness("nodex-core-input", ["NodexCore"]),

        // Not a fuzz target: writes the ssh-agent seeds that need real signatures (session-bind).
        .executableTarget(
            name: "seedgen",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

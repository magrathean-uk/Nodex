// swift-tools-version: 6.4
//
// Fuzz-only package for Nodex parser code. It never ships; nothing in the app depends on it.
//
// Product sources are compiled unchanged through symlinks under Sources/ (SwiftPM refuses paths outside the
// package root; make-links.sh recreates them), so the OpenSSH key parser, Parsers.swift and the
// vendored NIOSSH are built here with the same files as in the app but with:
//   - -enable-testing, so the harnesses can `@testable import` modules whose types are internal,
//   - a fuzz-only shim module named `os` (a no-op Logger), so that Apple-only import resolves on Linux. AES-CTR and RSA
//     come from CryptoExtras here, through the condition in Packages/SSHPlatformCrypto.
// Build with hostman-build.sh (adds -sanitize=fuzzer,address to every Swift module and C target).
import PackageDescription

let harnessSettings: [SwiftSetting] = [.unsafeFlags(["-parse-as-library"])]
let testableSettings: [SwiftSetting] = [.unsafeFlags(["-enable-testing"])]

let nio: [Target.Dependency] = [
    .product(name: "NIOCore", package: "swift-nio"),
    .product(name: "NIOFoundationCompat", package: "swift-nio"),
]

func harness(_ name: String, _ deps: [Target.Dependency] = []) -> Target {
    .executableTarget(name: name, dependencies: deps, swiftSettings: harnessSettings)
}

let package = Package(
    name: "NodexFuzz",
    products: [
        .executable(name: "openssh-key", targets: ["openssh-key"]),
        .executable(name: "nodex-parsers", targets: ["nodex-parsers"]),
        .executable(name: "nodex-core-output", targets: ["nodex-core-output"]),
        .executable(name: "nodex-core-input", targets: ["nodex-core-input"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.103.0"),
        // The range of the app.
        .package(url: "https://github.com/apple/swift-crypto", from: "5.0.0"),
    ],
    targets: [
        // Fuzz-only shim: lets an Apple-only import resolve on Linux.
        .target(name: "os", swiftSettings: [.swiftLanguageMode(.v5)]),

        // Unchanged product sources (symlinks into Packages/ and Nodex/).
        .target(
            name: "SSHPlatformCrypto",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ]
        ),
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
                "SSHPlatformCrypto",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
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
        // OpenSSHKeyParser, RSAKeySupport and BcryptKDF are one module, as in the app. The app reaches CBcrypt
        // through its bridging header (Nodex-Bridging-Header.h); here `-import-module CBcrypt` makes the C
        // functions visible to every file.
        .target(
            name: "NodexSSH",
            dependencies: [
                "NIOSSH", "CBcrypt", "SSHPlatformCrypto",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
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
        harness("openssh-key", ["NodexSSH", "NIOSSH", "SSHPlatformCrypto"] + nio),
        harness("nodex-parsers", ["NodexParsersLib", "NodexCore"]),
        harness("nodex-core-output", ["NodexCore"]),
        harness("nodex-core-input", ["NodexCore"]),
    ]
)

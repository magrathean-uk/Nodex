// swift-tools-version: 6.4
import PackageDescription

// Compiles the app's real SSH key parser, bcrypt key derivation, auth coordinator and error mapper (symlinked into
// Sources/SSHRuntimeChecks) against the vendored swift-nio-ssh, so behaviour tests exercise
// shipped code instead of copies. Stubs.swift supplies only the app types those files reference.
let package = Package(
    name: "NodexSSHRuntimeChecks",
    platforms: [
        .macOS(.v15)
    ],
    dependencies: [
        .package(path: "../../Packages/NodexCore"),
        .package(path: "../../Packages/SSHPlatformCrypto"),
        .package(path: "../../Packages/swift-nio-ssh"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.103.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.0.0"),
    ],
    targets: [
        // A symlink to the app's C sources; the app compiles these two files.
        .target(name: "CBcrypt", sources: ["bcrypt-kdf.c", "blf.c"]),
        .target(
            name: "SSHRuntimeChecks",
            dependencies: [
                "CBcrypt",
                "NodexCore",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SSHPlatformCrypto", package: "SSHPlatformCrypto"),
            ]
        ),
        .testTarget(
            name: "SSHRuntimeChecksTests",
            dependencies: [
                "SSHRuntimeChecks",
                "NodexCore",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
    ]
)

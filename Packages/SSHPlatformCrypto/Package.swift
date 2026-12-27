// swift-tools-version: 6.4
import PackageDescription

// AES-CTR and RSA PKCS#1 v1.5, which Apple's CryptoKit does not have: over CommonCrypto and Security on Apple platforms,
// so that no app compiles BoringSSL, and over CryptoExtras elsewhere (the Linux fuzz build and tests).
let package = Package(
    name: "SSHPlatformCrypto",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "SSHPlatformCrypto", targets: ["SSHPlatformCrypto"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.0.0")
    ],
    targets: [
        .target(
            name: "SSHPlatformCrypto",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
                .product(name: "CryptoExtras", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ]),
        // The tests compare with CryptoExtras on every platform.
        .testTarget(
            name: "SSHPlatformCryptoTests",
            dependencies: [
                "SSHPlatformCrypto",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ]),
    ]
)

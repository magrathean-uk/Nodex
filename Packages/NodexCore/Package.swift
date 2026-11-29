// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NodexCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v13)
    ],
    products: [
        .library(name: "NodexCore", targets: ["NodexCore"])
    ],
    targets: [
        .target(name: "NodexCore"),
        .testTarget(name: "NodexCoreTests", dependencies: ["NodexCore"], exclude: ["Fixtures"])
    ]
)

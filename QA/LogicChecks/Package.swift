// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NodexLogicChecks",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "NodexLogicChecks", targets: ["NodexLogicChecks"])
    ],
    dependencies: [
        .package(path: "../../Packages/NodexCore")
    ],
    targets: [
        .target(
            name: "NodexLogicChecks",
            dependencies: ["NodexCore"]
        ),
        .testTarget(
            name: "NodexLogicChecksTests",
            dependencies: ["NodexLogicChecks"]
        )
    ]
)

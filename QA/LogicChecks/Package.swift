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
    targets: [
        .target(
            name: "NodexLogicChecks"
        ),
        .testTarget(
            name: "NodexLogicChecksTests",
            dependencies: ["NodexLogicChecks"]
        )
    ]
)

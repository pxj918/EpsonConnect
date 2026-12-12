// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EpsonConnectKit",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [
        .library(name: "EpsonConnectKit", targets: ["EpsonConnectKit"])
    ],
    targets: [
        .target(
            name: "EpsonConnectKit",
            path: "Sources/EpsonConnectKit"
        ),
        .testTarget(
            name: "EpsonConnectKitTests",
            dependencies: ["EpsonConnectKit"],
            path: "Tests/EpsonConnectKitTests"
        )
    ]
)

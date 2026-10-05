// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FestyCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "FestyCore", targets: ["FestyCore"]),
    ],
    targets: [
        .target(name: "FestyCore"),
        .testTarget(name: "FestyCoreTests", dependencies: ["FestyCore"]),
    ]
)

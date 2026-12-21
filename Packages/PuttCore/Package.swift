// swift-tools-version:5.9
// Pure-Swift counting logic for the putting app. No UIKit/AVFoundation, so it builds and tests
// with `swift test` on the CI Mac and is shared unchanged by the iOS target.
import PackageDescription

let package = Package(
    name: "PuttCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "PuttCore", targets: ["PuttCore"])
    ],
    targets: [
        .target(name: "PuttCore"),
        .testTarget(name: "PuttCoreTests", dependencies: ["PuttCore"])
    ]
)

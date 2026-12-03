// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "SpikeRing", platforms: [.macOS(.v15)],
    products: [.library(name: "SpikeRing", targets: ["SpikeRing"])],
    targets: [.target(name: "SpikeRing"), .testTarget(name: "SpikeRingTests", dependencies: ["SpikeRing"])]
)

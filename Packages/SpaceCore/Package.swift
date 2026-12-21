// swift-tools-version:5.9
import PackageDescription

// SpaceCore is the platform-independent heart of the app: units, geometry,
// clearance/fit calculations, the product catalogue model and persistence
// models. It has no dependency on ARKit, RealityKit, RoomPlan or UIKit, so it
// builds and is unit-tested on macOS *and* Linux (see .github/workflows).
let package = Package(
    name: "SpaceCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SpaceCore", targets: ["SpaceCore"]),
    ],
    targets: [
        .target(name: "SpaceCore"),
        .testTarget(name: "SpaceCoreTests", dependencies: ["SpaceCore"]),
    ]
)

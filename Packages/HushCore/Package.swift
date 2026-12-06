// swift-tools-version: 6.0
import PackageDescription

// Pure logic only, never the engine, so `swift test` stays fast and runs without it.
let package = Package(
    name: "HushCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HushCore", targets: ["HushCore"]),
        .library(name: "HushSample", targets: ["HushSample"]),
    ],
    targets: [
        .target(name: "HushCore", resources: [.copy("Resources/public_suffix_list.dat")]),
        .target(name: "HushSample"),
        .testTarget(name: "HushCoreTests", dependencies: ["HushCore"]),
        .testTarget(name: "HushSampleTests", dependencies: ["HushSample"]),
    ]
)

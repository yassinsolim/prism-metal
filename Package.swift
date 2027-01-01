// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PrismMetal",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "PrismMetalCore", targets: ["PrismMetalCore"]),
        .executable(name: "prism-metal-cli", targets: ["prism-metal-cli"]),
    ],
    targets: [
        // Copied rather than processed: the MSL is compiled at run time, or ahead of time by
        // Scripts/build-metallib.sh.
        .target(name: "PrismMetalShaders", resources: [.copy("Shaders")]),
        .target(name: "PrismMetalCore", dependencies: ["PrismMetalShaders"]),
        .executableTarget(name: "prism-metal-cli", dependencies: ["PrismMetalCore"]),
        .testTarget(name: "PrismMetalTests", dependencies: ["PrismMetalCore"]),
    ]
)

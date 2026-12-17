// swift-tools-version: 5.9
import PackageDescription

// Standalone package on purpose: the 48h companion spike must build and run
// without touching the root XIsland package. Zero third-party dependencies,
// so `swift build` works offline on a clean Mac.
let package = Package(
    name: "XIslandMacHost",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "XIslandMacHost", targets: ["XIslandMacHost"])
    ],
    targets: [
        .executableTarget(name: "XIslandMacHost"),
        .testTarget(name: "XIslandMacHostTests", dependencies: ["XIslandMacHost"]),
    ]
)

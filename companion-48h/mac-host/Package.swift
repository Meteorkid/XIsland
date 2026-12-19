// swift-tools-version: 5.9
import Foundation
import PackageDescription

// Standalone package on purpose: the 48h companion spike must build and run
// without touching the root XIsland package. Zero third-party dependencies
// by default, so `swift build` works offline on a clean Mac.
//
// WebRTC media track (optional, default OFF): building with
//   XISLAND_WEBRTC=1 swift build
// adds the stasel/WebRTC binary package (prebuilt libwebrtc XCFramework,
// pinned to an exact milestone) and links it into the host target; the
// code paths are behind `#if canImport(WebRTC)`. Without the variable the
// manifest declares no dependencies at all and nothing is fetched — the
// offline zero-dependency build is unchanged. The runtime gate is the
// same variable at launch (see WebRTCSupport.swift): a WebRTC-linked
// binary still serves frame-chunk only until XISLAND_WEBRTC=1 is set.
//
// Manifest caveat: SwiftPM/Xcode cache manifest evaluation, and Xcode
// does not inherit shell environment. Flip the variable from the
// command line (not Xcode schemes); if a previous build seems stuck in
// the other mode, `swift package clean` (or delete .build) once.
// Package.resolved is gitignored for the same reason: its contents
// legitimately differ between the two modes.
let webrtcBuildEnabled =
    ProcessInfo.processInfo.environment["XISLAND_WEBRTC"] == "1"

let package = Package(
    name: "XIslandMacHost",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "XIslandMacHost", targets: ["XIslandMacHost"])
    ],
    dependencies: webrtcBuildEnabled
        ? [.package(url: "https://github.com/stasel/WebRTC.git",
                    exact: "159.0.0")]
        : [],
    targets: [
        .executableTarget(
            name: "XIslandMacHost",
            dependencies: webrtcBuildEnabled
                ? [.product(name: "WebRTC", package: "WebRTC")]
                : [],
            // stasel/WebRTC is a dynamic XCFramework; without an rpath the
            // linked binary dies at launch with "Library not loaded:
            // @rpath/WebRTC.framework/WebRTC". @executable_path covers the
            // SwiftPM build dir (WebRTC.framework sits next to the binary);
            // @executable_path/../Frameworks covers the packaged .app.
            linkerSettings: webrtcBuildEnabled
                ? [.unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ])]
                : []),
        .testTarget(name: "XIslandMacHostTests", dependencies: ["XIslandMacHost"]),
    ]
)

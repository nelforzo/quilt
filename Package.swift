// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Command Line Tools ships Swift Testing's macro plugin outside the plugin
// search path used by the Swift Build engine, which breaks incremental builds.
// Add it explicitly when the CLT-only plugin directory exists.
let commandLineTestingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: commandLineTestingPlugins)
    ? [.unsafeFlags(["-plugin-path", commandLineTestingPlugins])]
    : []

let package = Package(
    name: "Quilt",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "QuiltCore", targets: ["QuiltCore"]),
        .library(name: "QuiltMedia", targets: ["QuiltMedia"]),
        .executable(name: "Quilt", targets: ["Quilt"]),
    ],
    targets: [
        .target(name: "QuiltCore"),
        .target(name: "QuiltMedia", dependencies: ["QuiltCore"]),
        .executableTarget(name: "Quilt", dependencies: ["QuiltCore", "QuiltMedia"]),
        .testTarget(
            name: "QuiltCoreTests",
            dependencies: ["QuiltCore"],
            swiftSettings: testSwiftSettings
        ),
        .testTarget(
            name: "QuiltMediaTests",
            dependencies: ["QuiltCore", "QuiltMedia"],
            swiftSettings: testSwiftSettings
        ),
    ]
)

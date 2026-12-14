// swift-tools-version:5.10
// DroidLinkCore — Shared Swift Package for DroidLink macOS & iOS Companion Apps.
// Zero third-party Swift dependencies; uses only public Apple system frameworks.
// Built with DroidLink by Vaibhav Tripathi.

import Foundation
import PackageDescription

let cltTestingPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugin)
    ? [.unsafeFlags(["-plugin-path", cltTestingPlugin])]
    : []

let package = Package(
    name: "DroidLinkCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "DroidLinkCore",
            targets: ["DroidLinkCore"]
        )
    ],
    targets: [
        .target(
            name: "DroidLinkCore",
            path: "Sources/DroidLinkCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "DroidLinkCoreTests",
            dependencies: ["DroidLinkCore"],
            path: "Tests/DroidLinkCoreTests",
            swiftSettings: testSwiftSettings
        )
    ]
)

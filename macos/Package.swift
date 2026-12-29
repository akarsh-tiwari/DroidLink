// swift-tools-version:5.10
// DroidLink macOS — zero third-party Swift dependencies; uses only public Apple system frameworks.

import Foundation
import PackageDescription

let cltTestingPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugin)
    ? [.unsafeFlags(["-plugin-path", cltTestingPlugin])]
    : []

let package = Package(
    name: "DroidLink",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "DroidLink", targets: ["DroidLink"]),
        .executable(name: "droidlink-cli", targets: ["droidlink-cli"])
    ],
    dependencies: [
        .package(path: "../DroidLinkCore")
    ],
    targets: [
        .executableTarget(
            name: "DroidLink",
            dependencies: [
                .product(name: "DroidLinkCore", package: "DroidLinkCore")
            ],
            path: "Sources/DroidLink",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "droidlink-cli",
            path: "Sources/DroidLinkCLI"
        ),
        .testTarget(
            name: "DroidLinkTests",
            dependencies: ["DroidLink", .product(name: "DroidLinkCore", package: "DroidLinkCore")],
            path: "Tests/DroidLinkTests",
            swiftSettings: testSwiftSettings
        )
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskBridge",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "DeskBridge", targets: ["DeskBridge"])
    ],
    targets: [
        .executableTarget(
            name: "DeskBridge",
            path: "Sources/DeskBridge",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("Network"),
                .linkedFramework("ApplicationServices")
            ]
        )
    ]
)

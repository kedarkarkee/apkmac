// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ApkMac",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ApkMac",
            path: "Sources/ApkMac",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI")]
        )
    ]
)

// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Stockage",
    defaultLocalization: "fr",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Stockage",
            path: "Sources/Stockage",
            // SwiftPM records the minimum version as the SDK version. macOS reads that value to
            // choose the app's appearance, so keep 26.0 or Liquid Glass is lost on macOS 26 and later.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "26.0"])
            ]
        ),
        .testTarget(
            name: "StockageTests",
            dependencies: ["Stockage"],
            path: "Tests/StockageTests"
        ),
    ]
)

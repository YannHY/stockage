// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Stockage",
    defaultLocalization: "fr",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Stockage", targets: ["Stockage"]),
        // Not "stockage": on a case-insensitive disk it would overwrite the app's executable.
        .executable(name: "stockage-cli", targets: ["StockageCLI"]),
    ],
    targets: [
        // Scanning and cleanup discovery, shared by the app and the command-line tool. Nothing here deletes.
        .target(name: "StockageCore", path: "Sources/StockageCore"),
        .executableTarget(name: "StockageCLI", dependencies: ["StockageCore"], path: "Sources/StockageCLI"),
        .executableTarget(
            name: "Stockage",
            dependencies: ["StockageCore"],
            path: "Sources/Stockage",
            // SwiftPM records the minimum version as the SDK version. macOS reads that value to
            // choose the app's appearance, so keep 26.0 or Liquid Glass is lost on macOS 26 and later.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "26.0"])
            ]
        ),
        .testTarget(
            name: "StockageTests",
            dependencies: ["Stockage", "StockageCore", "StockageCLI"],
            path: "Tests/StockageTests"
        ),
    ]
)

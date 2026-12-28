// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Stockage",
    defaultLocalization: "fr",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Stockage",
            path: "Sources/Stockage"
        ),
        .testTarget(
            name: "StockageTests",
            dependencies: ["Stockage"],
            path: "Tests/StockageTests"
        ),
    ]
)

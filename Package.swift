// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeletedAppCleaner",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CleanerCore"),
        .executableTarget(name: "DeletedAppCleaner", dependencies: ["CleanerCore"]),
        .testTarget(name: "CleanerCoreTests", dependencies: ["CleanerCore"]),
    ]
)

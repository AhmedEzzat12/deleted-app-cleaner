// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeletedAppCleaner",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Auto-updates via appcast + EdDSA-signed zips on GitHub Releases.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .target(name: "CleanerCore"),
        .executableTarget(
            name: "DeletedAppCleaner",
            dependencies: [
                "CleanerCore",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            // Sparkle.framework is embedded in Contents/Frameworks by scripts/build-app.sh.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "CleanerCoreTests", dependencies: ["CleanerCore"]),
    ]
)

// swift-tools-version: 6.0
import PackageDescription

// DiskyKit: everything of the app that is not an AppKit scene — the disky client, snapshot
// storage, disk/volume discovery, settings and the @MainActor features. `swift test` covers it
// headless; the `DiskyBar` app target (project.yml, added with the app shell) links it.
let package = Package(
    name: "DiskyKit",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "DiskyKit", targets: ["DiskyKit"])
    ],
    targets: [
        .target(
            name: "DiskyKit",
            path: "Sources/DiskyKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "DiskyKitTests",
            dependencies: ["DiskyKit"],
            path: "Tests/DiskyKitTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)

// swift-tools-version: 6.0
import PackageDescription

// Everything in ToddTV that isn't UI: channel sources, configuration, favorites,
// the program guide, and the A/V sync segment rewriter. The app target in
// ../project.yml depends on this package; `swift test` runs its tests without
// launching the app.
let package = Package(
    name: "ToddTVCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ToddTVCore", targets: ["ToddTVCore"])
    ],
    targets: [
        .target(name: "ToddTVCore"),
        .testTarget(
            name: "ToddTVCoreTests",
            dependencies: ["ToddTVCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)

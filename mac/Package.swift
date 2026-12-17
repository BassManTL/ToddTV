// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ToddTV",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "ToddTVCore")],
    targets: [
        .executableTarget(
            name: "ToddTV",
            dependencies: [.product(name: "ToddTVCore", package: "ToddTVCore")],
            path: "ToddTV",
            exclude: ["Assets.xcassets"]
        )
    ]
)

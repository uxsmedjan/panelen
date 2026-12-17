// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Panelen",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Panelen", path: "Sources/Panelen"),
        .testTarget(name: "PanelenTests", dependencies: ["Panelen"], path: "Tests/PanelenTests")
    ]
)

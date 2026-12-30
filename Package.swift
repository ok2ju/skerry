// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Skerry",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SkerryCore"),
        .executableTarget(name: "skerry-hook", dependencies: ["SkerryCore"]),
        .executableTarget(name: "Skerry", dependencies: ["SkerryCore"]),
        .testTarget(name: "SkerryCoreTests", dependencies: ["SkerryCore"]),
    ]
)

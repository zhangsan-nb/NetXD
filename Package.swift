// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NetXD",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "NetXD",
            path: "Sources/NetXD"
        )
    ]
)

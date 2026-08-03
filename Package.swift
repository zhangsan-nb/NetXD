// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NetXD",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "NetXD",
            dependencies: ["USBResetSupport"],
            path: "Sources/NetXD"
        ),
        .target(
            name: "USBResetSupport",
            path: "Sources/USBResetSupport",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        )
    ]
)

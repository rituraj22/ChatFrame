// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatFrame",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ChatterCore", targets: ["ChatterCore"]),
        .executable(name: "ChatFrame", targets: ["ChatterApp"])
    ],
    targets: [
        .target(
            name: "ChatterCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "ChatterApp",
            dependencies: ["ChatterCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "ChatterCoreTests",
            dependencies: ["ChatterCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SnapNote",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SnapNote", targets: ["SnapNote"])
    ],
    targets: [
        .target(
            name: "SnapNoteCore",
            path: "Sources/SnapNoteCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "SnapNote",
            dependencies: ["SnapNoteCore"],
            path: "Sources/SnapNote",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("QuickLookUI")
            ]
        ),
        .testTarget(
            name: "SnapNoteCoreTests",
            dependencies: ["SnapNoteCore"],
            path: "Tests/SnapNoteCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)

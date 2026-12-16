// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "mark",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "mark", targets: ["mark"]),
        .executable(name: "markd", targets: ["markd"]),
    ],
    targets: [
        .target(
            name: "MarkCore",
            path: "Sources/MarkCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MarkUI",
            dependencies: ["MarkCore"],
            path: "Sources/MarkUI",
            resources: [.copy("../../Resources/MenuIcon.icns")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MarkUITests",
            dependencies: ["MarkUI", "MarkCore"],
            path: "Tests/MarkUITests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "mark",
            dependencies: ["MarkCore"],
            path: "Sources/mark",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "markd",
            dependencies: ["MarkCore", "MarkUI"],
            path: "Sources/markd",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

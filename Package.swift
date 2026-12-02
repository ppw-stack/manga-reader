// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MangaReaderCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MangaReaderCore",
            targets: ["MangaReaderCore"]
        )
    ],
    targets: [
        .target(
            name: "MangaReaderCore",
            path: "MangaReader",
            exclude: [
                "App",
                "DesignSystem",
                "Features",
                "Resources"
            ],
            sources: [
                "Models",
                "Services"
            ],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "MangaReaderCoreTests",
            dependencies: ["MangaReaderCore"],
            path: "Tests/MangaReaderCoreTests"
        )
    ]
)

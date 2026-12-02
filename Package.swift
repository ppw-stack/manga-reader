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
    dependencies: [
        .package(url: "https://github.com/amosavian/AMSMB2.git", from: "4.0.3")
    ],
    targets: [
        .target(
            name: "MangaReaderCore",
            dependencies: [
                .product(name: "AMSMB2", package: "AMSMB2")
            ],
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

import XCTest
@testable import MangaReaderCore

final class AIModelLicenseTests: XCTestCase {
    func testCatalogLicenseNamesAndDisplayText() {
        let expectedLicenses: [String: (name: String, display: String)] = [
            "MangaJaNai-V1-2x-1600p": ("CC BY-NC 4.0", "CC BY-NC 4.0（非商业）"),
            "MangaJaNai-V1-2x-1400p": ("CC BY-NC 4.0", "CC BY-NC 4.0（非商业）"),
            "Waifu2x-SwinUNet-ArtScan-4x": ("MIT", "MIT"),
            "Waifu2x-CUNet-Art-2x": ("MIT", "MIT"),
            "IllustrationJaNai-V3-2x-FDAT-M": ("CC BY-NC-SA 4.0", "CC BY-NC-SA 4.0（非商业）"),
            "Waifu2x-SwinUNet-Art-2x": ("MIT", "MIT")
        ]

        let catalog = AIModelPreset.catalog
        XCTAssertEqual(catalog.count, 6)
        XCTAssertEqual(Set(catalog.map(\.id)), Set(expectedLicenses.keys))

        for preset in catalog {
            guard let expected = expectedLicenses[preset.id] else {
                XCTFail("Unexpected model ID: \(preset.id)")
                continue
            }
            XCTAssertFalse(preset.licenseName.isEmpty, preset.id)
            XCTAssertFalse(preset.license.isEmpty, preset.id)
            XCTAssertEqual(preset.licenseName, expected.name, preset.id)
            XCTAssertEqual(preset.license, expected.display, preset.id)
        }
    }

    func testCommercialUseFlagsByModelFamily() {
        let catalog = AIModelPreset.catalog
        let mangaJaNai = catalog.filter { $0.id.hasPrefix("MangaJaNai-") }
        let illustrationJaNai = catalog.filter { $0.id.hasPrefix("IllustrationJaNai-") }
        let waifu2x = catalog.filter { $0.id.hasPrefix("Waifu2x-") }

        XCTAssertEqual(mangaJaNai.count, 2)
        XCTAssertTrue(mangaJaNai.allSatisfy { !$0.allowsCommercialUse })

        XCTAssertEqual(illustrationJaNai.count, 1)
        XCTAssertTrue(illustrationJaNai.allSatisfy { !$0.allowsCommercialUse })

        XCTAssertEqual(waifu2x.count, 3)
        XCTAssertTrue(waifu2x.allSatisfy { $0.allowsCommercialUse })
    }
}

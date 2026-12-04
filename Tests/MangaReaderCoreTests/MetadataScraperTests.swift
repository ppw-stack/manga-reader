import XCTest
@testable import MangaReaderCore

final class MetadataScraperTests: XCTestCase {
    func testMangaTitleCleanerRemovesNoiseAndPreservesCoreTitle() {
        XCTAssertEqual(
            MangaTitleCleaner.clean("【东立】[荒川弘] 钢之炼金术师 Vol.01-27 完结.cbz"),
            "钢之炼金术师"
        )
        XCTAssertEqual(
            MangaTitleCleaner.clean("[汉化组] 葬送的芙莉莲 第01-13卷 (高画质)"),
            "葬送的芙莉莲"
        )
        XCTAssertEqual(
            MangaTitleCleaner.clean("Berserk_v01-v41_(Digital).zip"),
            "Berserk"
        )
        XCTAssertTrue(
            MangaTitleCleaner.isHighConfidenceMatch(
                query: "【台版】葬送的芙莉莲 Vol.1-13",
                candidateTitles: ["葬送的芙莉莲", "葬送のフリーレン"]
            )
        )
        XCTAssertFalse(
            MangaTitleCleaner.isHighConfidenceMatch(
                query: "钢之炼金术师",
                candidateTitles: ["进击的巨人", "進撃の巨人"]
            )
        )
    }

    func testBangumiSearchAndDetailParsing() throws {
        let detailJSON = """
        {
          "id": 317333,
          "name": "葬送のフリーレン",
          "name_cn": "葬送的芙莉莲",
          "summary": "打倒魔王之后的勇者一行人的后续物语。",
          "date": "2020-04-28",
          "rating": { "score": 8.6 },
          "images": { "large": "https://lain.bgm.tv/pic/cover/l/test.jpg" },
          "tags": [
            { "name": "漫画", "count": 5000 },
            { "name": "奇幻", "count": 3200 },
            { "name": "治愈", "count": 2100 }
          ],
          "infobox": [
            { "key": "原作", "value": "山田鐘人" },
            { "key": "作画", "value": "アベツカサ" },
            { "key": "连载状态", "value": "连载中" }
          ]
        }
        """
        let item = try BangumiMetadataParser.parseSubjectDetail(Data(detailJSON.utf8))
        XCTAssertEqual(item.title, "葬送的芙莉莲")
        XCTAssertEqual(item.originalTitle, "葬送のフリーレン")
        XCTAssertEqual(item.author, "アベツカサ / 山田鐘人")
        XCTAssertEqual(item.releaseYear, 2020)
        XCTAssertEqual(item.score, 8.6)
        XCTAssertEqual(item.isOngoing, true)
        XCTAssertEqual(item.tags, ["奇幻", "治愈", "2020年"])
        XCTAssertEqual(item.coverURL, "https://lain.bgm.tv/pic/cover/l/test.jpg")
    }

    func testAniListGraphQLParsing() throws {
        let json = """
        {
          "data": {
            "Page": {
              "media": [
                {
                  "id": 30002,
                  "title": { "native": "ベルセルク", "romaji": "Berserk", "english": "Berserk" },
                  "description": "Guts, a former mercenary...<br><br>Dark fantasy.",
                  "coverImage": { "extraLarge": "https://s4.anilist.co/berserk.jpg" },
                  "genres": ["Action", "Dark Fantasy"],
                  "status": "RELEASING",
                  "averageScore": 93,
                  "startDate": { "year": 1989 },
                  "staff": {
                    "edges": [
                      { "role": "Story & Art", "node": { "name": { "full": "Kentaro Miura", "native": "三浦建太郎" } } }
                    ]
                  }
                }
              ]
            }
          }
        }
        """
        let list = try AniListMetadataParser.parseGraphQLResponse(Data(json.utf8))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].title, "ベルセルク")
        XCTAssertEqual(list[0].originalTitle, "Berserk")
        XCTAssertEqual(list[0].author, "三浦建太郎")
        XCTAssertEqual(list[0].summary, "Guts, a former mercenary...\n\nDark fantasy.")
        XCTAssertEqual(list[0].isOngoing, true)
        XCTAssertEqual(list[0].score, 9.3)
        XCTAssertEqual(list[0].tags, ["Action", "Dark Fantasy", "1989年"])
    }

    func testBangumiAliasesAndParentheticalSubtitleExtraction() throws {
        // 括号内有意义副标题应保留作备选词，噪声标签仍被剔除
        XCTAssertEqual(
            MangaTitleCleaner.extractSearchKeywords(from: "废渊战鬼 (GACHI AKUTA)"),
            ["废渊战鬼", "GACHI AKUTA"]
        )
        XCTAssertEqual(
            MangaTitleCleaner.extractSearchKeywords(from: "葬送的芙莉莲 (完结)"),
            ["葬送的芙莉莲"]
        )

        let searchJSON = """
        {
          "data": [
            {
              "id": 368804,
              "platform": "漫画",
              "name": "ガチアクタ",
              "name_cn": "GACHIAKUTA咔嗒咔嗒",
              "summary": "スラム街...",
              "infobox": [
                {
                  "key": "别名",
                  "value": [
                    { "v": "废渊战鬼" },
                    { "v": "GACHIAKUTA" }
                  ]
                },
                { "key": "作者", "value": "裏那圭" }
              ]
            }
          ]
        }
        """
        let candidates = try BangumiMetadataParser.parseSearchResponse(Data(searchJSON.utf8))
        XCTAssertEqual(candidates.count, 1)
        XCTAssertTrue(candidates[0].aliases.contains("废渊战鬼"))
        let allTitles = [candidates[0].title, candidates[0].originalTitle].compactMap { $0 } + candidates[0].aliases
        XCTAssertTrue(
            MangaTitleCleaner.isHighConfidenceMatch(
                query: "废渊战鬼",
                candidateTitles: allTitles
            )
        )
    }

    func testMangaDexSearchParsingPreferringChineseTitleAndCover() throws {
        let json = """
        {
          "data": [
            {
              "id": "e660da42-375c-4fca-80f1-1afbe5342b8f",
              "attributes": {
                "title": { "ja-ro": "Fool Night" },
                "altTitles": [
                  { "zh": "愚者之夜" },
                  { "ja": "フールナイト" }
                ],
                "description": {
                  "en": "In a dark future...",
                  "zh": "百年前被厚云笼罩的世界。"
                },
                "status": "ongoing",
                "year": 2020,
                "tags": [
                  { "attributes": { "name": { "en": "Sci-Fi", "zh": "科幻" } } },
                  { "attributes": { "name": { "en": "Mystery" } } }
                ]
              },
              "relationships": [
                { "type": "author", "attributes": { "name": "安田佳澄" } },
                { "type": "cover_art", "attributes": { "fileName": "cover1.jpg" } }
              ]
            }
          ]
        }
        """
        let list = try MangaDexMetadataParser.parseSearchResponse(Data(json.utf8))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].provider, .mangadex)
        XCTAssertEqual(list[0].title, "愚者之夜")
        XCTAssertEqual(list[0].originalTitle, "フールナイト")
        XCTAssertEqual(list[0].author, "安田佳澄")
        XCTAssertEqual(list[0].summary, "百年前被厚云笼罩的世界。")
        XCTAssertEqual(list[0].isOngoing, true)
        XCTAssertEqual(list[0].tags, ["科幻", "Mystery", "2020年"])
        XCTAssertEqual(list[0].coverURL, "https://uploads.mangadex.org/covers/e660da42-375c-4fca-80f1-1afbe5342b8f/cover1.jpg.512.jpg")
    }
}

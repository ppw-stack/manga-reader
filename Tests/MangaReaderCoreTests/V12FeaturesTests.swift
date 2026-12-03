import XCTest
import CoreGraphics
@testable import MangaReaderCore

final class V12FeaturesTests: XCTestCase {
    // MARK: - §2.1 竖屏宽图跨页自动拆页

    func testWideSpreadSplitPlannerRTLAndLTRAndCropping() throws {
        XCTAssertTrue(WideSpreadSplitPlanner.isWideSpread(width: 1200, height: 1000))
        XCTAssertFalse(WideSpreadSplitPlanner.isWideSpread(width: 1000, height: 1400))

        // RTL: 第 2 页是宽图 -> 拆为 (2, right), (2, left)
        let rtlPages = WideSpreadSplitPlanner.buildDisplayPages(
            totalPages: 3,
            widePages: [2],
            direction: .rtl,
            autoSplitEnabled: true
        )
        XCTAssertEqual(rtlPages, [
            DisplayPage(physicalPage: 1, half: .full),
            DisplayPage(physicalPage: 2, half: .right),
            DisplayPage(physicalPage: 2, half: .left),
            DisplayPage(physicalPage: 3, half: .full)
        ])
        XCTAssertEqual(WideSpreadSplitPlanner.firstDisplayIndex(forPhysicalPage: 2, in: rtlPages), 1)
        XCTAssertEqual(WideSpreadSplitPlanner.firstDisplayIndex(forPhysicalPage: 3, in: rtlPages), 3)

        // LTR: 第 2 页是宽图 -> 拆为 (2, left), (2, right)
        let ltrPages = WideSpreadSplitPlanner.buildDisplayPages(
            totalPages: 2,
            widePages: [2],
            direction: .ltr,
            autoSplitEnabled: true
        )
        XCTAssertEqual(ltrPages, [
            DisplayPage(physicalPage: 1, half: .full),
            DisplayPage(physicalPage: 2, half: .left),
            DisplayPage(physicalPage: 2, half: .right)
        ])

        // CGImage 半页零重复解码裁切尺寸校验
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8,
            bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let wideImg = try XCTUnwrap(ctx.makeImage())

        let leftHalf = WideSpreadSplitPlanner.cropHalf(from: wideImg, half: .left)
        let rightHalf = WideSpreadSplitPlanner.cropHalf(from: wideImg, half: .right)
        XCTAssertEqual(leftHalf.width, 100)
        XCTAssertEqual(leftHalf.height, 100)
        XCTAssertEqual(rightHalf.width, 100)
        XCTAssertEqual(rightHalf.height, 100)
    }

    // MARK: - §4.1 智能合集规则求值

    func testSmartCollectionEvaluatorBuiltInAndCustomRules() {
        let now = Date()
        let s1 = ComicSeries(
            title: "葬送的芙莉莲",
            author: "山田鐘人",
            tags: ["奇幻", "治愈"],
            sourceType: .kavita,
            defaultDirection: .rtl,
            lastReadAt: now.addingTimeInterval(-86_400 * 3)
        )
        let v1 = ComicVolume(title: "Vol.1", volumeNumber: 1, totalPages: 100, currentPage: 45, series: s1)
        s1.volumes.append(v1)

        let s2 = ComicSeries(
            title: "美漫测试",
            author: "Author",
            tags: ["科幻"],
            sourceType: .local,
            defaultDirection: .ltr,
            lastReadAt: now.addingTimeInterval(-86_400 * 60)
        )
        let v2 = ComicVolume(title: "Vol.1", volumeNumber: 1, totalPages: 100, currentPage: 100, isRead: true, series: s2)
        s2.volumes.append(v2)

        // 近期未读完（30天内 + 0 < progress < 1）
        let recentRule = BuiltInSmartCollection.all[0].rule
        XCTAssertEqual(SmartCollectionEvaluator.filter(seriesList: [s1, s2], rule: recentRule, now: now).map(\.title), ["葬送的芙莉莲"])

        // 日漫单行本（RTL）
        let rtlRule = BuiltInSmartCollection.all[2].rule
        XCTAssertEqual(SmartCollectionEvaluator.filter(seriesList: [s1, s2], rule: rtlRule, now: now).map(\.title), ["葬送的芙莉莲"])

        // 自定义规则 JSON 编解码 + 标签过滤
        let customRule = SmartCollectionRule(readingStatus: .completed, direction: .ltr, tagKeyword: "科幻")
        let decodedRule = SmartCollectionRule.decoded(from: customRule.encoded())
        XCTAssertEqual(decodedRule, customRule)
        XCTAssertEqual(SmartCollectionEvaluator.filter(seriesList: [s1, s2], rule: decodedRule, now: now).map(\.title), ["美漫测试"])
    }

    // MARK: - §4.2 纯本地阅读统计与隐私隔离

    func testReadingStatsAggregatorExcludesPrivateVaultAndBuilds90DayHeatmap() {
        let now = Date()
        let publicID = UUID()
        let privateID = UUID()

        let logs = [
            ReadingStatsAggregator.LogSnapshot(seriesID: publicID, startedAt: now, durationSeconds: 600, pagesRead: 25),
            ReadingStatsAggregator.LogSnapshot(seriesID: publicID, startedAt: now.addingTimeInterval(-86_400), durationSeconds: 300, pagesRead: 15),
            // 隐私书架流水必须被彻底过滤，绝不计入统计
            ReadingStatsAggregator.LogSnapshot(seriesID: privateID, startedAt: now, durationSeconds: 9999, pagesRead: 500)
        ]
        let series = [
            ReadingStatsAggregator.SeriesTagSnapshot(seriesID: publicID, tags: ["奇幻", "治愈"], completedVolumes: 2, isPrivateVault: false),
            ReadingStatsAggregator.SeriesTagSnapshot(seriesID: privateID, tags: ["私密标签"], completedVolumes: 9, isPrivateVault: true)
        ]

        let summary = ReadingStatsAggregator.aggregate(logs: logs, series: series, now: now)
        XCTAssertEqual(summary.totalDurationSeconds, 900)
        XCTAssertEqual(summary.totalPagesRead, 40)
        XCTAssertEqual(summary.completedVolumesCount, 2)
        XCTAssertEqual(summary.activeDaysCount, 2)
        XCTAssertEqual(summary.heatmap90Days.count, 90)
        XCTAssertEqual(summary.heatmap90Days.last?.intensityLevel, 4)
        XCTAssertEqual(summary.topTags.map(\.tag), ["奇幻", "治愈"])
    }
}

import CoreGraphics
import XCTest
@testable import MangaReaderCore

final class V13UXTests: XCTestCase {

    // MARK: - §2.1 手势优先级仲裁矩阵

    func testZoomSnapRangeSnapsToOneWithHapticFlag() {
        let lowSnap = ReaderGestureArbitrator.snappedZoomScale(for: 0.96)
        XCTAssertEqual(lowSnap.scale, 1.0, accuracy: 0.0001)
        XCTAssertTrue(lowSnap.didSnap)

        let highSnap = ReaderGestureArbitrator.snappedZoomScale(for: 1.04)
        XCTAssertEqual(highSnap.scale, 1.0, accuracy: 0.0001)
        XCTAssertTrue(highSnap.didSnap)

        let alreadyOne = ReaderGestureArbitrator.snappedZoomScale(for: 1.0)
        XCTAssertEqual(alreadyOne.scale, 1.0, accuracy: 0.0001)
        XCTAssertFalse(alreadyOne.didSnap)

        let zoomed = ReaderGestureArbitrator.snappedZoomScale(for: 1.8)
        XCTAssertEqual(zoomed.scale, 1.8, accuracy: 0.0001)
        XCTAssertFalse(zoomed.didSnap)
    }

    func testZoomedTapArbitrationPansOnEdgesAndKeepsCenterHUD() {
        XCTAssertEqual(
            ReaderGestureArbitrator.resolveTapBehavior(zoomScale: 1.0, normalizedX: 0.1, viewportWidth: 400),
            .normalTapZone
        )

        if case .panToward(let dx) = ReaderGestureArbitrator.resolveTapBehavior(
            zoomScale: 2.0,
            normalizedX: 0.15,
            viewportWidth: 400
        ) {
            XCTAssertLessThan(dx, 0)
        } else {
            XCTFail("缩放态左侧点击应平移画布")
        }

        if case .panToward(let dx) = ReaderGestureArbitrator.resolveTapBehavior(
            zoomScale: 2.0,
            normalizedX: 0.85,
            viewportWidth: 400
        ) {
            XCTAssertGreaterThan(dx, 0)
        } else {
            XCTFail("缩放态右侧点击应平移画布")
        }

        XCTAssertEqual(
            ReaderGestureArbitrator.resolveTapBehavior(zoomScale: 2.0, normalizedX: 0.5, viewportWidth: 400),
            .normalTapZone
        )
    }

    func testZoomedEdgeOverdragRequires48ptBeyondEdge() {
        XCTAssertFalse(ReaderGestureArbitrator.shouldTurnPageOnZoomedOverdrag(overdragDistance: 60, isAtEdge: false))
        XCTAssertFalse(ReaderGestureArbitrator.shouldTurnPageOnZoomedOverdrag(overdragDistance: 48, isAtEdge: true))
        XCTAssertTrue(ReaderGestureArbitrator.shouldTurnPageOnZoomedOverdrag(overdragDistance: 49, isAtEdge: true))
    }

    func testLongPressThreeWayIsolation() {
        // 实况文本最高优先级
        XCTAssertEqual(
            ReaderGestureArbitrator.resolveLongPressMode(
                isTouchLocked: false,
                isLiveTextEnabled: true,
                isAIDrawerExpanded: true,
                isAISuperResEnabled: true,
                isOverlayHidden: true
            ),
            .liveText
        )

        // AI 抽屉展开且启用超分 -> 原图对比
        XCTAssertEqual(
            ReaderGestureArbitrator.resolveLongPressMode(
                isTouchLocked: false,
                isLiveTextEnabled: false,
                isAIDrawerExpanded: true,
                isAISuperResEnabled: true,
                isOverlayHidden: false
            ),
            .aiOriginalCompare
        )

        // 纯净阅读态（放大镜已移除）-> 禁用长按
        XCTAssertEqual(
            ReaderGestureArbitrator.resolveLongPressMode(
                isTouchLocked: false,
                isLiveTextEnabled: false,
                isAIDrawerExpanded: false,
                isAISuperResEnabled: true,
                isOverlayHidden: true
            ),
            .disabled
        )

        // 触控锁定 -> 禁用
        XCTAssertEqual(
            ReaderGestureArbitrator.resolveLongPressMode(
                isTouchLocked: true,
                isLiveTextEnabled: false,
                isAIDrawerExpanded: false,
                isAISuperResEnabled: false,
                isOverlayHidden: true
            ),
            .disabled
        )
    }

    // MARK: - §2.2 RTL 进度条变速精调与防误跳撤销

    func testScrubberSpeedTiersAndRTLDelta() {
        XCTAssertEqual(ReaderScrubberEngine.speedTier(forVerticalOffset: 0), .normal)
        XCTAssertEqual(ReaderScrubberEngine.speedTier(forVerticalOffset: -39), .normal)
        XCTAssertEqual(ReaderScrubberEngine.speedTier(forVerticalOffset: -40), .half)
        XCTAssertEqual(ReaderScrubberEngine.speedTier(forVerticalOffset: -99), .half)
        XCTAssertEqual(ReaderScrubberEngine.speedTier(forVerticalOffset: -100), .quarter)

        var engine = ReaderScrubberEngine()
        engine.begin(currentPage: 50, startX: 200, totalPages: 201)

        // RTL 下向左拖动 (currentX 减小) 应增加页码；0.25x 精调下 100pt/200pt 轨道宽度 = 0.5 * 200 * 0.25 = +25 页
        let target = engine.update(
            currentX: 100,
            verticalOffset: -120,
            trackWidth: 200,
            totalPages: 201,
            isRTL: true
        )
        XCTAssertEqual(engine.speedTier, .quarter)
        XCTAssertEqual(target, 75)

        // 跨度 25 >= 5 -> 应提供撤销锚点返回第 50 页
        let undoOrigin = engine.end(finalPage: target)
        XCTAssertEqual(undoOrigin, 50)
    }

    func testScrubberUndoThresholdRequiresAtLeastFivePages() {
        XCTAssertFalse(ReaderScrubberEngine.shouldOfferUndo(originPage: 10, finalPage: 14))
        XCTAssertTrue(ReaderScrubberEngine.shouldOfferUndo(originPage: 10, finalPage: 15))
        XCTAssertTrue(ReaderScrubberEngine.shouldOfferUndo(originPage: 10, finalPage: 5))
    }

    // MARK: - §2.3 跨卷阻尼拉动阈值

    func testCrossVolumePullEvaluation() {
        XCTAssertEqual(
            ReaderGestureArbitrator.evaluateCrossVolumePull(pullDistance: 4, direction: .nextVolume, hasTargetVolume: true),
            .idle
        )
        XCTAssertEqual(
            ReaderGestureArbitrator.evaluateCrossVolumePull(pullDistance: 40, direction: .nextVolume, hasTargetVolume: true),
            .pulling(progress: 0.5, direction: .nextVolume)
        )
        XCTAssertEqual(
            ReaderGestureArbitrator.evaluateCrossVolumePull(pullDistance: 85, direction: .nextVolume, hasTargetVolume: true),
            .readyToSwitch(direction: .nextVolume)
        )
        XCTAssertEqual(
            ReaderGestureArbitrator.evaluateCrossVolumePull(pullDistance: 90, direction: .nextVolume, hasTargetVolume: false),
            .atBoundary(direction: .nextVolume)
        )
    }

    // MARK: - 全格式优先级预加载与 AI 超分预推理窗口

    func testPrioritizedPreloadOrderPrefersUpcomingPagesFirst() {
        // 第 5 页 (index 4)，共 10 页 -> 先预加载 +1,+2,+3 (5,6,7)，再 -1 (3)
        XCTAssertEqual(
            PagePreloadCache.prioritizedPreloadIndices(around: 4, totalPages: 10),
            [5, 6, 7, 3]
        )
        // 首页 (index 0) -> 无上一页
        XCTAssertEqual(
            PagePreloadCache.prioritizedPreloadIndices(around: 0, totalPages: 5),
            [1, 2, 3]
        )
        // 末页 (index 4 / 5) -> 仅上一页
        XCTAssertEqual(
            PagePreloadCache.prioritizedPreloadIndices(around: 4, totalPages: 5),
            [3]
        )
    }

    func testAIPreInferencePagesAndWindowEviction() {
        // 单页模式第 3 页 -> 可见 [3]，预推理 [4, 5]
        let single = PagePreloadCache.aiPreInferencePages(visiblePages: [3], totalPages: 10, lookahead: 2)
        XCTAssertEqual(single.visible, [3])
        XCTAssertEqual(single.prefetch, [4, 5])

        // 双页模式 [8, 9] / 共 10 页 -> 可见 [8, 9]，预推理 [10]
        let spread = PagePreloadCache.aiPreInferencePages(visiblePages: [8, 9], totalPages: 10, lookahead: 2)
        XCTAssertEqual(spread.visible, [8, 9])
        XCTAssertEqual(spread.prefetch, [10])

        // 窗口淘汰：当前第 10 页，保留 [-2, +3] 即 8...13
        let evicted = PagePreloadCache.evictablePages(
            existingPages: [5, 7, 8, 10, 13, 14, 20],
            around: 10,
            keepBehind: 2,
            keepAhead: 3
        )
        XCTAssertEqual(evicted.sorted(), [5, 7, 14, 20])
    }
}

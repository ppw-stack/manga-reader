import SwiftUI
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

/// 阅读器互斥浮层状态机（严禁浮层叠罗汉，SPEC §5.2）
enum ReaderOverlayState: Equatable {
    case hidden
    case hudOnly
    case drawer(ReaderDockTab)
}

enum ReaderDockTab: String, CaseIterable, Hashable {
    case readingMode
    case cropBorders
    case aiSuperRes
    case autoScroll
    case moreSettings

    var title: String {
        switch self {
        case .readingMode: return "阅读模式"
        case .cropBorders: return "去白边"
        case .aiSuperRes: return "AI 超分"
        case .autoScroll: return "自动滚动"
        case .moreSettings: return "更多设置"
        }
    }

    var symbol: String {
        switch self {
        case .readingMode: return "book.pages"
        case .cropBorders: return "crop"
        case .aiSuperRes: return "sparkles"
        case .autoScroll: return "play.circle"
        case .moreSettings: return "slider.horizontal.3"
        }
    }
}

/// 06 / 07 沉浸阅读器（深色防刺眼 HUD、互斥状态机、60fps UIScrollView 缩放、热区与滑动翻页、双页/条漫、自动滚动、书签）
struct ImmersiveReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ReaderSettings.self) private var settings

    @Bindable var volume: ComicVolume
    var onSwitchVolume: ((ComicVolume) -> Void)? = nil

    init(volume: ComicVolume, onSwitchVolume: ((ComicVolume) -> Void)? = nil) {
        self._volume = Bindable(wrappedValue: volume)
        self.onSwitchVolume = onSwitchVolume
        self._currentDisplayIndex = State(initialValue: max(0, volume.currentPage - 1))
    }

    @State private var overlayState: ReaderOverlayState = .hidden
    @State private var isLiveTextEnabled = false
    @State private var isTouchLocked = false
    @State private var isComparingOriginal = false
    @State private var currentZoomScale: CGFloat = 1.0
    @State private var showBookmarksSheet = false
    @State private var undoJumpOriginPage: Int?
    @State private var undoJumpTask: Task<Void, Never>?
    @State private var pageDecodeTasks: [Int: Task<Void, Never>] = [:]
    @State private var pendingPreloadQueue: [Int] = []
    @State private var pageRenderRevision: Int = 0
    @State private var loadingBarAnimating = false
    @State private var networkTracker = NetworkPathTracker()
    @State private var memoryWarningUntil: Date = .distantPast
    @State private var lastPageTurnAt: Date = .distantPast
    @State private var isFastTurning = false
    @State private var recentFetchLatencyMs: Int = 0
    @State private var lastLoggedBudget: PreloadBudget?
    @State private var crossVolumePullState: CrossVolumePullState = .idle
    @State private var crossVolumePullEdge: HorizontalEdge = .leading
    @State private var crossVolumeDragOffset: CGFloat = 0
    @State private var topBarDragOffset: CGFloat = 0
    @State private var isAutoScrollPaused = false
    @State private var zoomSnapHapticToken = 0
    @State private var crossVolumeHapticToken = 0
    @State private var aiCompareHapticToken = 0

    @State private var decodedPages: [Int: CGImage] = [:]
    @State private var enhancedPages: [Int: CGImage] = [:]
    @State private var enhancedPageMeta: [Int: (colorType: PageColorType, modelName: String)] = [:]
    @State private var aiInferenceProgress: (page: Int, done: Int, total: Int)?
    @State private var aiEnhanceTask: Task<Void, Never>?
    @State private var aiEnhanceGeneration: Int = 0
    @State private var offlineUpscaleMarker: OfflineUpscaleMarker?
    @State private var widePageIndices: Set<Int> = []
    @State private var currentDisplayIndex: Int = 0
    @State private var temporarilyViewingFullSpread = false
    @State private var isViewportPortrait = true
    @State private var sessionStartDate = Date()
    @State private var sessionPagesTurned = 0
    @State private var zipReader: ZipArchiveReader?
    @State private var rarReader: RarArchiveReader?
    @State private var remoteZipReader: RemoteZipArchiveReader?
    @State private var smbZipReader: SMBZipArchiveReader?
    @State private var kavitaReader: KavitaPageStreamReader?
    @State private var pdfReader: PDFArchiveReader?
    @State private var remoteStreamError: String?

    @State private var autoScrollTask: Task<Void, Never>?
    @State private var sleepTimerTask: Task<Void, Never>?
    @State private var kavitaProgressSyncTask: Task<Void, Never>?
    @State private var inputController = ReaderInputController()

    private let preloadCache = PagePreloadCache()

    private var isRTL: Bool {
        settings.readingDirection == .rtl
    }

    private var isBookmarked: Bool {
        volume.bookmarkedPages.contains(volume.currentPage)
    }

    private var activeSpreads: [PageSpread] {
        DoublePageSpreadPlanner.buildSpreads(
            totalPages: volume.totalPages,
            coverOffset: settings.doublePageCoverOffset,
            widePageIndices: widePageIndices
        )
    }

    private var currentSpread: PageSpread {
        activeSpreads.first(where: { $0.pages.contains(volume.currentPage) })
            ?? PageSpread(pages: [volume.currentPage])
    }

    private var isAutoSplitActive: Bool {
        settings.layoutMode == .singlePage
            && isViewportPortrait
            && settings.autoSplitWideSpreads
            && !temporarilyViewingFullSpread
    }

    private var displayPages: [DisplayPage] {
        WideSpreadSplitPlanner.buildDisplayPages(
            totalPages: volume.totalPages,
            widePages: widePageIndices,
            direction: settings.readingDirection,
            autoSplitEnabled: isAutoSplitActive
        )
    }

    private var currentDisplayPage: DisplayPage {
        let pages = displayPages
        guard !pages.isEmpty else { return DisplayPage(physicalPage: volume.currentPage, half: .full) }
        let safeIdx = max(0, min(currentDisplayIndex, pages.count - 1))
        return pages[safeIdx]
    }

    private var isPageCurlActive: Bool {
        settings.layoutMode == .singlePage && settings.pageTransitionStyle == .pageCurl
    }

    private var activeLongPressMode: ReaderLongPressMode {
        ReaderGestureArbitrator.resolveLongPressMode(
            isTouchLocked: isTouchLocked,
            isLiveTextEnabled: isLiveTextEnabled,
            isAIDrawerExpanded: overlayState == .drawer(.aiSuperRes),
            isAISuperResEnabled: settings.aiSuperResEnabled && offlineUpscaleMarker == nil,
            isOverlayHidden: overlayState == .hidden
        )
    }

    private func adjacentVolume(for direction: CrossVolumeDirection) -> ComicVolume? {
        guard let volumes = volume.series?.sortedVolumes,
              let idx = volumes.firstIndex(where: { $0.id == volume.id }) else {
            return nil
        }
        switch direction {
        case .nextVolume:
            return (idx + 1 < volumes.count) ? volumes[idx + 1] : nil
        case .previousVolume:
            return (idx - 1 >= 0) ? volumes[idx - 1] : nil
        }
    }

    private var activeCrossVolumeTitle: String? {
        switch crossVolumePullState {
        case .pulling(_, let dir), .readyToSwitch(let dir):
            return adjacentVolume(for: dir)?.title
        default:
            return nil
        }
    }

    private var isCurrentPageLoading: Bool {
        #if canImport(UIKit)
        return resolvedCGImage(for: volume.currentPage) == nil
        #else
        return false
        #endif
    }

    var body: some View {
        ZStack {
            ThemeTokens.readerCanvasColor(for: settings.canvasTheme)
                .ignoresSafeArea()

            // 全屏 Aspect Fit 漫画画布（实时监听视口纵横比供竖屏拆页判断）
            GeometryReader { geo in
                readerCanvas
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                    .offset(x: reduceMotion ? 0 : crossVolumeDragOffset * 0.25)
                    .onAppear {
                        isViewportPortrait = geo.size.height >= geo.size.width
                    }
                    .onChange(of: geo.size) { _, newSize in
                        isViewportPortrait = newSize.height >= newSize.width
                    }
            }
            .ignoresSafeArea()
            .simultaneousGesture(isPageCurlActive ? nil : swipePagingGesture)
            .onLongPressGesture(minimumDuration: 0.25, pressing: { pressing in
                // 仅 AI 抽屉展开且开启超分时触发原图对比
                if activeLongPressMode == .aiOriginalCompare {
                    if pressing && !isComparingOriginal {
                        aiCompareHapticToken += 1
                    }
                    isComparingOriginal = pressing
                } else if !pressing && isComparingOriginal {
                    isComparingOriginal = false
                }
            }, perform: {})

            // 顶部 2pt #0A84FF 零阻塞流式加载细进度条 (SPEC v1.3 §4.1，流动动画防观感卡死)
            if isCurrentPageLoading && remoteStreamError == nil {
                VStack {
                    GeometryReader { geo in
                        let barWidth = max(48, geo.size.width * 0.38)
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(ThemeTokens.readerAccentBlue.opacity(0.22))
                            Rectangle()
                                .fill(ThemeTokens.readerAccentBlue)
                                .frame(width: reduceMotion ? geo.size.width * 0.65 : barWidth)
                                .offset(x: reduceMotion ? 0 : (loadingBarAnimating ? geo.size.width : -barWidth))
                        }
                        .clipped()
                    }
                    .frame(height: 2)
                    .onAppear {
                        guard !reduceMotion else { return }
                        loadingBarAnimating = false
                        withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) {
                            loadingBarAnimating = true
                        }
                    }
                    .onDisappear {
                        loadingBarAnimating = false
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // 跨卷阻尼拉动边缘指示面板 (SPEC v1.3 §2.3)
            if crossVolumePullState != .idle {
                CrossVolumePullIndicator(
                    state: crossVolumePullState,
                    targetVolumeTitle: activeCrossVolumeTitle,
                    edge: crossVolumePullEdge
                )
            }

            // 左上角动态 AI 角标 + 右下角长按对比浮标 (SPEC §5.2)
            if let badgeText = settings.aiOverlayBadgeText {
                aiOverlayBadges(badgeText: badgeText)
            }

            // 竖屏宽图跨页拆页提示与一键看全图切换胶囊 (SPEC v1.2 §2.1)
            if overlayState == .hidden
                && settings.layoutMode == .singlePage
                && isViewportPortrait
                && settings.autoSplitWideSpreads
                && widePageIndices.contains(volume.currentPage) {
                VStack {
                    Spacer()
                    HStack {
                        Button {
                            withAnimation(.snappy) {
                                temporarilyViewingFullSpread.toggle()
                                syncDisplayIndexToPhysicalPage(volume.currentPage)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: temporarilyViewingFullSpread ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(temporarilyViewingFullSpread
                                     ? "完整跨页 · 恢复拆页"
                                     : "\(currentDisplayPage.half.badgeText ?? "跨页") · 点此看全图")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.58), in: Capsule())
                        }
                        .padding(.leading, 14)
                        .padding(.bottom, 18)
                        Spacer()
                    }
                }
            }

            // 纯净阅读态右下角：防误跳撤销胶囊 + 自动滚动极简胶囊 / 极简页码角标 (SPEC v1.3 §2.2 & §2.4)
            if overlayState == .hidden {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Spacer()

                        if let originPage = undoJumpOriginPage {
                            Button {
                                undoJumpTask?.cancel()
                                undoJumpOriginPage = nil
                                volume.currentPage = originPage
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 10, weight: .bold))
                                    Text("返回 P.\(originPage)")
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(ThemeTokens.readerAccentBlue.opacity(0.92), in: Capsule())
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }

                        if settings.autoScrollActive {
                            HStack(spacing: 8) {
                                Button {
                                    isAutoScrollPaused.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: isAutoScrollPaused ? "play.fill" : "pause.fill")
                                            .font(.system(size: 10, weight: .bold))
                                        Text(String(format: "%.1f×", settings.autoScrollSpeed))
                                            .font(.system(size: 11, weight: .semibold))
                                            .monospacedDigit()
                                    }
                                    .foregroundStyle(.white)
                                }

                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        overlayState = .drawer(.autoScroll)
                                    }
                                } label: {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.7), in: Capsule())
                            .opacity(0.35)
                        } else if !settings.aiSuperResEnabled {
                            Text("\(volume.currentPage) / \(volume.totalPages)")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(0.65))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.45), in: Capsule())
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(.trailing, 14)
                    .padding(.bottom, 18)
                }
                .animation(.easeOut(duration: 0.18), value: undoJumpOriginPage)
            }

            // 互斥浮层 UI（严禁叠罗汉）
            if overlayState != .hidden {
                VStack(spacing: 0) {
                    topHUD
                        .offset(y: reduceMotion ? 0 : max(0, topBarDragOffset * 0.45))
                    Spacer()

                    if overlayState == .hudOnly {
                        RTLProgressSlider(
                            currentPage: $volume.currentPage,
                            totalPages: volume.totalPages,
                            isRTL: isRTL,
                            bookmarkedPages: Set(volume.bookmarkedPages),
                            onScrubEnded: { origin, final in
                                scheduleUndoJumpPill(originPage: origin, finalPage: final)
                            }
                        )
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(ThemeTokens.readerHudSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(.white.opacity(0.1), lineWidth: 1)
                        )
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    } else if case .drawer(let tab) = overlayState {
                        drawerContainer(for: tab)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }

                    bottomDock
                }
                .transition(.opacity)
            }
        }
        .sensoryFeedback(.selection, trigger: zoomSnapHapticToken)
        .sensoryFeedback(.impact(weight: .light), trigger: crossVolumeHapticToken)
        .sensoryFeedback(.impact(weight: .light), trigger: aiCompareHapticToken)
        .statusBarHidden(overlayState == .hidden)
        .persistentSystemOverlays(overlayState == .hidden ? .hidden : .automatic)
        .sheet(isPresented: $showBookmarksSheet) {
            bookmarksSheet
        }
        .onKeyPress(.leftArrow) {
            handleInputAction(isRTL ? .nextPage : .previousPage)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            handleInputAction(isRTL ? .previousPage : .nextPage)
            return .handled
        }
        .onKeyPress(.space) {
            handleInputAction(.nextPage)
            return .handled
        }
        .onAppear {
            sessionStartDate = Date()
            sessionPagesTurned = 0
            networkTracker.start()
            applyKeepScreenAwake(settings.keepScreenAwake)
            openArchiveIfLocal()
            syncDisplayIndexToPhysicalPage(volume.currentPage)
            loadVisiblePages()
            setupExternalInputController()
            if horizontalSizeClass == .regular && settings.layoutMode == .singlePage {
                settings.layoutMode = .doublePage
            }
            if settings.autoScrollActive { restartAutoScrollTimer() }
        }
        .onDisappear {
            networkTracker.stop()
            applyKeepScreenAwake(false)
            autoScrollTask?.cancel()
            sleepTimerTask?.cancel()
            kavitaProgressSyncTask?.cancel()
            aiEnhanceTask?.cancel()
            for task in pageDecodeTasks.values { task.cancel() }
            pageDecodeTasks.removeAll()
            pendingPreloadQueue.removeAll()
            undoJumpTask?.cancel()
            syncKavitaProgressImmediately(page: volume.currentPage)
            recordReadingSessionIfAllowed()
            syncThirdPartyTrackingOnExit()
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            handleSystemMemoryWarning()
        }
        #endif
        .onChange(of: settings.keepScreenAwake) { _, awake in
            applyKeepScreenAwake(awake)
        }
        .onChange(of: volume.currentPage) { oldPage, newPage in
            if oldPage != newPage {
                let now = Date()
                isFastTurning = now.timeIntervalSince(lastPageTurnAt) < 1.8
                lastPageTurnAt = now
                sessionPagesTurned += 1
                temporarilyViewingFullSpread = false
                if let undoTarget = undoJumpOriginPage, newPage != undoTarget {
                    // 非撤销触发的常规翻页自动淡出返回胶囊
                    if overlayState == .hidden {
                        undoJumpTask?.cancel()
                        undoJumpOriginPage = nil
                    }
                }
                if currentDisplayPage.physicalPage != newPage {
                    syncDisplayIndexToPhysicalPage(newPage)
                }
            }
            persistReadingProgress(newPage: newPage)
            loadVisiblePages()
        }
        .onChange(of: settings.layoutMode) { _, _ in
            loadVisiblePages()
        }
        .onChange(of: settings.autoCropBorders) { _, _ in
            decodedPages.removeAll()
            enhancedPages.removeAll()
            enhancedPageMeta.removeAll()
            loadVisiblePages()
        }
        .onChange(of: settings.cropTolerance) { _, _ in
            if settings.autoCropBorders {
                decodedPages.removeAll()
                enhancedPages.removeAll()
            enhancedPageMeta.removeAll()
                loadVisiblePages()
            }
        }
        .onChange(of: settings.aiSuperResEnabled) { _, _ in
            enhancedPages.removeAll()
            enhancedPageMeta.removeAll()
            triggerSuperResolutionForVisiblePages()
        }
        .onChange(of: settings.aiStrength) { _, _ in
            enhancedPages.removeAll()
            enhancedPageMeta.removeAll()
            triggerSuperResolutionForVisiblePages()
        }
        .onChange(of: settings.preserveScreentone) { _, _ in
            enhancedPages.removeAll()
            enhancedPageMeta.removeAll()
            triggerSuperResolutionForVisiblePages()
        }
        .onChange(of: settings.autoScrollActive) { _, active in
            if active {
                isAutoScrollPaused = false
                // SPEC v1.3 §2.4：开启自动滚动后立即隐去全部 HUD，进入极简态
                withAnimation(.easeOut(duration: 0.2)) {
                    overlayState = .hidden
                }
                restartAutoScrollTimer()
            } else {
                isAutoScrollPaused = false
                autoScrollTask?.cancel()
            }
        }
        .onChange(of: settings.autoScrollSpeed) { _, _ in
            if settings.autoScrollActive { restartAutoScrollTimer() }
        }
        .onChange(of: settings.sleepTimerMinutes) { _, minutes in
            restartSleepTimer(minutes: minutes)
        }
    }

    // MARK: - 滑动手势、跨卷阻尼与热区翻页

    private var isOnLastDisplayPage: Bool {
        if settings.layoutMode == .singlePage {
            return currentDisplayIndex >= max(0, displayPages.count - 1)
        }
        return volume.currentPage >= volume.totalPages
    }

    private var isOnFirstDisplayPage: Bool {
        if settings.layoutMode == .singlePage {
            return currentDisplayIndex <= 0
        }
        return volume.currentPage <= 1
    }

    private var swipePagingGesture: some Gesture {
        DragGesture(minimumDistance: 28)
            .onChanged { value in
                guard !isTouchLocked,
                      settings.layoutMode != .webtoon,
                      !ReaderGestureArbitrator.isZoomed(currentZoomScale) else {
                    return
                }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.15 else { return }

                // 判定当前拉动意图：RTL 向右拖看下一页，向左拖看上一页；LTR 相反
                let wantsNext = isRTL ? (dx > 0) : (dx < 0)
                let wantsPrev = !wantsNext

                if wantsNext && isOnLastDisplayPage {
                    let pullDist = abs(dx)
                    let target = adjacentVolume(for: .nextVolume)
                    let newState = ReaderGestureArbitrator.evaluateCrossVolumePull(
                        pullDistance: pullDist,
                        direction: .nextVolume,
                        hasTargetVolume: target != nil
                    )
                    if case .readyToSwitch = newState, case .readyToSwitch = crossVolumePullState {
                        // 已经震动过
                    } else if case .readyToSwitch = newState {
                        crossVolumeHapticToken += 1
                    }
                    crossVolumePullEdge = isRTL ? .leading : .trailing
                    crossVolumePullState = newState
                    crossVolumeDragOffset = dx
                } else if wantsPrev && isOnFirstDisplayPage {
                    let pullDist = abs(dx)
                    let target = adjacentVolume(for: .previousVolume)
                    let newState = ReaderGestureArbitrator.evaluateCrossVolumePull(
                        pullDistance: pullDist,
                        direction: .previousVolume,
                        hasTargetVolume: target != nil
                    )
                    if case .readyToSwitch = newState, case .readyToSwitch = crossVolumePullState {
                        // 已经震动过
                    } else if case .readyToSwitch = newState {
                        crossVolumeHapticToken += 1
                    }
                    crossVolumePullEdge = isRTL ? .trailing : .leading
                    crossVolumePullState = newState
                    crossVolumeDragOffset = dx
                } else if crossVolumePullState != .idle {
                    crossVolumePullState = .idle
                    crossVolumeDragOffset = 0
                }
            }
            .onEnded { value in
                let activePull = crossVolumePullState
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25)) {
                    crossVolumePullState = .idle
                    crossVolumeDragOffset = 0
                }

                if case .readyToSwitch(let direction) = activePull,
                   let targetVolume = adjacentVolume(for: direction) {
                    if direction == .nextVolume {
                        targetVolume.currentPage = 1
                    }
                    onSwitchVolume?(targetVolume)
                    return
                }
                if case .atBoundary = activePull {
                    return
                }

                guard !isTouchLocked,
                      settings.layoutMode != .webtoon,
                      !ReaderGestureArbitrator.isZoomed(currentZoomScale) else {
                    return
                }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.2 else { return }

                // RTL 右翻：向右滑看下一页，向左滑看上一页；LTR 相反
                if dx > 40 {
                    isRTL ? goToNextPage() : goToPreviousPage()
                } else if dx < -40 {
                    isRTL ? goToPreviousPage() : goToNextPage()
                }
            }
    }

    private func scheduleUndoJumpPill(originPage: Int, finalPage: Int) {
        undoJumpTask?.cancel()
        guard ReaderScrubberEngine.shouldOfferUndo(originPage: originPage, finalPage: finalPage) else {
            undoJumpOriginPage = nil
            return
        }
        undoJumpOriginPage = originPage
        undoJumpTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) {
                    undoJumpOriginPage = nil
                }
            }
        }
    }

    private func handleSingleTap(normalizedPoint: CGPoint) {
        guard !isTouchLocked else { return }
        // 若 HUD 或抽屉正在显示，轻点任何非 HUD 区域直接收起回到纯净阅读态
        if overlayState != .hidden {
            withAnimation(.easeInOut(duration: 0.2)) {
                overlayState = .hidden
            }
            return
        }
        // SPEC v1.3 §2.4：自动滚动极简态下单次轻点仅暂停/恢复，不弹出完整 HUD
        if settings.autoScrollActive {
            isAutoScrollPaused.toggle()
            return
        }
        let action = TapZoneResolver.resolve(
            normalizedPoint: normalizedPoint,
            preset: settings.tapZonePreset,
            direction: settings.readingDirection
        )
        handleInputAction(action)
    }

    private func handleInputAction(_ action: ReaderInputAction) {
        switch action {
        case .nextPage:
            goToNextPage()
        case .previousPage:
            goToPreviousPage()
        case .toggleHUD:
            withAnimation(.easeInOut(duration: 0.2)) {
                overlayState = (overlayState == .hidden) ? .hudOnly : .hidden
            }
        case .toggleAutoScroll:
            settings.autoScrollActive.toggle()
        }
    }

    private func syncDisplayIndexToPhysicalPage(_ physicalPage: Int) {
        currentDisplayIndex = WideSpreadSplitPlanner.firstDisplayIndex(
            forPhysicalPage: physicalPage,
            in: displayPages
        )
    }

    private func switchToNextVolumeIfAvailable() {
        volume.isRead = true
        persistReadingProgress(newPage: max(1, volume.totalPages))
        if let nextVol = adjacentVolume(for: .nextVolume), let onSwitchVolume {
            crossVolumeHapticToken += 1
            GlobalToastCenter.shared.show(
                icon: "book.pages.fill",
                title: "已自动切换至下一卷：\(nextVol.title)",
                duration: 2.5
            )
            onSwitchVolume(nextVol)
        } else {
            GlobalToastCenter.shared.show(
                icon: "checkmark.circle.fill",
                title: "已读完全部内容",
                duration: 2.2
            )
        }
    }

    private func goToNextPage() {
        if settings.layoutMode == .singlePage {
            let pages = displayPages
            let nextIdx = min(max(0, pages.count - 1), currentDisplayIndex + 1)
            if nextIdx != currentDisplayIndex, nextIdx < pages.count {
                let applyChange = {
                    currentDisplayIndex = nextIdx
                    volume.currentPage = pages[nextIdx].physicalPage
                }
                if settings.pageTransitionStyle == .none {
                    applyChange()
                } else {
                    withAnimation(.easeOut(duration: 0.16), applyChange)
                }
            } else if currentDisplayIndex >= max(0, pages.count - 1) {
                switchToNextVolumeIfAvailable()
            }
            return
        }

        let step = (settings.layoutMode == .doublePage && !currentSpread.isWideSolo) ? currentSpread.pages.count : 1
        let target = min(volume.totalPages, volume.currentPage + step)
        if target != volume.currentPage {
            if settings.pageTransitionStyle == .none {
                volume.currentPage = target
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    volume.currentPage = target
                }
            }
        } else {
            switchToNextVolumeIfAvailable()
        }
    }

    private func goToPreviousPage() {
        if settings.layoutMode == .singlePage {
            let pages = displayPages
            let prevIdx = max(0, currentDisplayIndex - 1)
            if prevIdx != currentDisplayIndex, prevIdx < pages.count {
                let applyChange = {
                    currentDisplayIndex = prevIdx
                    volume.currentPage = pages[prevIdx].physicalPage
                }
                if settings.pageTransitionStyle == .none {
                    applyChange()
                } else {
                    withAnimation(.easeOut(duration: 0.16), applyChange)
                }
            }
            return
        }

        let step = (settings.layoutMode == .doublePage) ? 2 : 1
        let target = max(1, volume.currentPage - step)
        if target != volume.currentPage {
            if settings.pageTransitionStyle == .none {
                volume.currentPage = target
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    volume.currentPage = target
                }
            }
        }
    }

    // MARK: - 画布渲染

    @ViewBuilder
    private var readerCanvas: some View {
        if settings.layoutMode == .webtoon {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(1...volume.totalPages, id: \.self) { page in
                        webtoonPageView(pageNumber: page)
                            .onAppear {
                                ensurePageDecoded(pageNumber: page)
                                if volume.currentPage != page {
                                    volume.currentPage = page
                                }
                            }
                    }
                }
            }
            .onTapGesture {
                handleInputAction(.toggleHUD)
            }
        } else if settings.layoutMode == .doublePage && currentSpread.pages.count == 2 {
            let pages = isRTL ? Array(currentSpread.pages.reversed()) : currentSpread.pages
            GeometryReader { geo in
                HStack(spacing: settings.doublePageGutterSpacing) {
                    ForEach(pages, id: \.self) { pageNum in
                        staticPageGraphic(pageNumber: pageNum)
                            .frame(width: (geo.size.width - settings.doublePageGutterSpacing) / 2, height: geo.size.height)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let normalized = CGPoint(
                        x: location.x / max(1, geo.size.width),
                        y: location.y / max(1, geo.size.height)
                    )
                    handleSingleTap(normalizedPoint: normalized)
                }
            }
        } else if isPageCurlActive {
            #if canImport(UIKit)
            let pages = displayPages
            let revision = pageRenderRevision * 8 + (isComparingOriginal ? 1 : 0) + (temporarilyViewingFullSpread ? 2 : 0) + (settings.aiSuperResEnabled ? 4 : 0)
            ReaderPageCurlView(
                totalCount: max(1, pages.count),
                currentIndex: currentDisplayIndex,
                isRTL: isRTL,
                isTouchLocked: isTouchLocked,
                isAICompareAllowed: activeLongPressMode == .aiOriginalCompare,
                backgroundColor: UIColor(ThemeTokens.readerCanvasColor(for: settings.canvasTheme)),
                imageRevision: revision,
                imageProvider: { idx in
                    guard idx >= 0, idx < pages.count else { return nil }
                    return resolvedUIImage(for: pages[idx])
                },
                onRequestPageDecode: { idx in
                    guard idx >= 0, idx < pages.count else { return }
                    let phys = pages[idx].physicalPage
                    Task { @MainActor in
                        ensurePageDecoded(pageNumber: phys)
                    }
                },
                onAICompareChanged: { comparing in
                    if comparing && !isComparingOriginal {
                        aiCompareHapticToken += 1
                    }
                    isComparingOriginal = comparing
                },
                onIndexChanged: { newIdx in
                    guard newIdx >= 0, newIdx < pages.count else { return }
                    currentDisplayIndex = newIdx
                    let phys = pages[newIdx].physicalPage
                    if volume.currentPage != phys {
                        volume.currentPage = phys
                    } else {
                        loadVisiblePages()
                    }
                },
                onSingleTapNormalized: { point in
                    handleSingleTap(normalizedPoint: point)
                },
                onReachedEndOfVolume: {
                    switchToNextVolumeIfAvailable()
                }
            )
            #else
            singleZoomablePage(displayPage: currentDisplayPage)
            #endif
        } else {
            singleZoomablePage(displayPage: currentDisplayPage)
        }
    }

    @ViewBuilder
    private func singleZoomablePage(displayPage: DisplayPage) -> some View {
        #if canImport(UIKit)
        if let uiImg = resolvedUIImage(for: displayPage) {
            ReaderZoomablePageView(
                image: uiImg,
                isLiveTextEnabled: isLiveTextEnabled,
                isTouchLocked: isTouchLocked,
                isAICompareAllowed: activeLongPressMode == .aiOriginalCompare,
                onSingleTapNormalized: { point in
                    handleSingleTap(normalizedPoint: point)
                },
                onZoomChanged: { scale in
                    currentZoomScale = scale
                },
                onZoomSnapToOne: {
                    zoomSnapHapticToken += 1
                },
                onEdgeOverdragPageTurn: { deltaX in
                    if deltaX > 0 {
                        isRTL ? goToNextPage() : goToPreviousPage()
                    } else {
                        isRTL ? goToPreviousPage() : goToNextPage()
                    }
                },
                onAICompareChanged: { comparing in
                    if comparing && !isComparingOriginal {
                        aiCompareHapticToken += 1
                    }
                    isComparingOriginal = comparing
                }
            )
        } else {
            fallbackPagePlaceholder(pageNumber: displayPage.physicalPage)
                .contentShape(Rectangle())
                .onTapGesture { handleInputAction(.toggleHUD) }
        }
        #else
        fallbackPagePlaceholder(pageNumber: displayPage.physicalPage)
        #endif
    }

    @ViewBuilder
    private func webtoonPageView(pageNumber: Int) -> some View {
        #if canImport(UIKit)
        if let uiImg = resolvedUIImage(for: pageNumber) {
            Image(uiImage: uiImg)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity)
        } else {
            fallbackPagePlaceholder(pageNumber: pageNumber)
                .frame(height: 520)
        }
        #else
        fallbackPagePlaceholder(pageNumber: pageNumber)
            .frame(height: 520)
        #endif
    }

    @ViewBuilder
    private func staticPageGraphic(pageNumber: Int) -> some View {
        #if canImport(UIKit)
        if let uiImg = resolvedUIImage(for: pageNumber) {
            Image(uiImage: uiImg)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            fallbackPagePlaceholder(pageNumber: pageNumber)
        }
        #else
        fallbackPagePlaceholder(pageNumber: pageNumber)
        #endif
    }

    #if canImport(UIKit)
    private func resolvedUIImage(for displayPage: DisplayPage) -> UIImage? {
        guard let baseCG = resolvedCGImage(for: displayPage.physicalPage) else { return nil }
        let finalCG = WideSpreadSplitPlanner.cropHalf(from: baseCG, half: displayPage.half)
        return UIImage(cgImage: finalCG)
    }

    private func resolvedUIImage(for pageNumber: Int) -> UIImage? {
        guard let cg = resolvedCGImage(for: pageNumber) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func pageCacheKey(forPageIndex idx: Int) -> String {
        let cropTag = settings.autoCropBorders ? Int((settings.cropTolerance * 100).rounded()) : -1
        return "\(volume.id.uuidString)_\(idx)_c\(cropTag)"
    }

    private func resolvedCGImage(for pageNumber: Int) -> CGImage? {
        if settings.aiSuperResEnabled && !isComparingOriginal, let enhanced = enhancedPages[pageNumber] {
            return enhanced
        }
        if let cg = decodedPages[pageNumber] {
            return cg
        }
        let key = pageCacheKey(forPageIndex: max(0, pageNumber - 1))
        if let cached = preloadCache.image(forKey: key) {
            return cached
        }
        // 严禁在异步加载第 N 页时回退展示封面/第 1 页，避免翻页闪屏
        return nil
    }
    #endif

    private func fallbackPagePlaceholder(pageNumber: Int) -> some View {
        ZStack(alignment: .center) {
            // SPEC v1.3 §4.1：纯黑画布 + 居中模糊封面缩略图骨架（零阻塞直入）
            #if canImport(UIKit)
            if let coverImg = ComicCoverView.loadUIImage(from: volume.series?.coverCachePath) {
                Image(uiImage: coverImg)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 390)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .blur(radius: 18)
                    .opacity(0.28)
                    .allowsHitTesting(false)
            }
            #endif

            if let err = remoteStreamError {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(ThemeTokens.statusWarning)
                    Text("在线流式加载失败")
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(ThemeTokens.readerTextSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    HStack(spacing: 12) {
                        Button("重试加载") {
                            remoteStreamError = nil
                            openArchiveIfLocal()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(ThemeTokens.readerAccentBlue, in: Capsule())

                        if volume.remotePath != nil {
                            Button("下载后打开") {
                                downloadRemoteToTempAndOpen()
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.white.opacity(0.18), in: Capsule())
                        }

                        Button("关闭") {
                            dismiss()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.12), in: Capsule())
                    }
                }
                .padding(20)
                .background(ThemeTokens.readerHudSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 24)
            } else {
                VStack(spacing: 8) {
                    Text(volume.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ThemeTokens.readerTextPrimary.opacity(0.85))
                    Text(volume.totalPages > 0 ? "第 \(pageNumber) / \(volume.totalPages) 页" : "正在连接云端解析目录...")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeTokens.readerTextSecondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.black.opacity(0.45), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - AI 动态浮标

    private func aiOverlayBadges(badgeText: String) -> some View {
        let pageMeta = enhancedPageMeta[volume.currentPage]
        let modelTitle = pageMeta?.modelName ?? ModelDownloadManager.shared.activeModelDisplayName
        let colorPrefix = pageMeta.map { $0.colorType == .color ? "彩页 · " : "黑白 · " } ?? ""
        let isReady = enhancedPages[volume.currentPage] != nil
        return VStack {
            HStack {
                HStack(spacing: 5) {
                    if let marker = offlineUpscaleMarker {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text("离线超分 · \(marker.modelDisplayName)")
                            .font(.system(size: 11, weight: .bold))
                    } else if let prog = aiInferenceProgress, prog.page == volume.currentPage, !isReady {
                        ProgressView()
                            .scaleEffect(0.65)
                            .tint(.white)
                        Text("AI 推理中 \(prog.done)/\(prog.total) · \(colorPrefix)\(modelTitle)")
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                    } else {
                        Image(systemName: isComparingOriginal ? "eye" : "sparkles")
                            .font(.system(size: 11, weight: .bold))
                        Text(isComparingOriginal ? "原图对比中" : (isReady ? "\(colorPrefix)\(modelTitle)" : badgeText))
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    (isComparingOriginal
                     ? Color.black.opacity(0.7)
                     : (offlineUpscaleMarker != nil ? ThemeTokens.statusSuccess.opacity(0.88) : ThemeTokens.readerAccentAI.opacity(0.88))),
                    in: Capsule()
                )
                .padding(.top, overlayState == .hidden ? 54 : 112)
                .padding(.leading, 16)
                Spacer()
            }
            Spacer()

            if overlayState == .hidden && isReady && offlineUpscaleMarker == nil {
                HStack {
                    Spacer()
                    Text("长按画面对比原图")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ThemeTokens.readerTextPrimary.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ThemeTokens.readerHudSurface, in: Capsule())
                        .padding(.trailing, 16)
                        .padding(.bottom, 24)
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - 顶部深色毛玻璃 HUD

    private var topHUD: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.1), in: Circle())
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(volume.series?.title ?? volume.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                        .lineLimit(1)
                    if volume.autoDetectedRTL {
                        PillBadge(
                            text: "RTL 自动",
                            foreground: ThemeTokens.readerAccentBlue,
                            background: ThemeTokens.readerAccentBlue.opacity(0.18)
                        )
                    }
                }
                Text("\(volume.title) · \(volume.fileFormat) 归档")
                    .font(.system(size: 11))
                    .foregroundStyle(ThemeTokens.readerTextSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                hudCircleButton(
                    symbol: isBookmarked ? "bookmark.fill" : "bookmark",
                    isActive: isBookmarked
                ) {
                    if let idx = volume.bookmarkedPages.firstIndex(of: volume.currentPage) {
                        volume.bookmarkedPages.remove(at: idx)
                    } else {
                        volume.bookmarkedPages.append(volume.currentPage)
                        volume.bookmarkedPages.sort()
                    }
                    try? modelContext.save()
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                        showBookmarksSheet = true
                    }
                )

                if !volume.bookmarkedPages.isEmpty {
                    hudCircleButton(symbol: "list.bullet.rectangle", isActive: showBookmarksSheet) {
                        showBookmarksSheet = true
                    }
                }

                hudCircleButton(symbol: "text.viewfinder", isActive: isLiveTextEnabled) {
                    isLiveTextEnabled.toggle()
                }

                hudCircleButton(symbol: isTouchLocked ? "lock.fill" : "lock", isActive: isTouchLocked) {
                    isTouchLocked.toggle()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ThemeTokens.readerHudSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5)
        }
        .gesture(
            // SPEC v1.3 §2.1.4：允许在顶部栏向下拉动收起阅读器
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    if value.translation.height > 0 {
                        topBarDragOffset = value.translation.height
                    }
                }
                .onEnded { value in
                    if value.translation.height > ReaderGestureArbitrator.topBarDismissPullThreshold {
                        dismiss()
                    } else {
                        withAnimation(.snappy(duration: 0.2)) {
                            topBarDragOffset = 0
                        }
                    }
                }
        )
    }

    private func hudCircleButton(symbol: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? ThemeTokens.readerAccentBlue : ThemeTokens.readerTextPrimary)
                .frame(width: 34, height: 34)
                .background(isActive ? ThemeTokens.readerAccentBlue.opacity(0.2) : .white.opacity(0.1), in: Circle())
        }
    }

    // MARK: - 书签跳转弹窗

    private var bookmarksSheet: some View {
        NavigationStack {
            List {
                if volume.bookmarkedPages.isEmpty {
                    Text("暂无书签，轻点顶栏书签图标即可添加当前页。")
                        .foregroundStyle(ThemeTokens.textSecondary)
                } else {
                    ForEach(volume.bookmarkedPages, id: \.self) { page in
                        Button {
                            volume.currentPage = page
                            showBookmarksSheet = false
                        } label: {
                            HStack {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(ThemeTokens.accentPrimary)
                                Text("第 \(page) 页")
                                    .monospacedDigit()
                                    .foregroundStyle(ThemeTokens.textPrimary)
                                Spacer()
                                if page == volume.currentPage {
                                    PillBadge(text: "当前页")
                                }
                            }
                        }
                    }
                    .onDelete { offsets in
                        volume.bookmarkedPages.remove(atOffsets: offsets)
                        try? modelContext.save()
                    }
                }
            }
            .navigationTitle("书签列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showBookmarksSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 底部 5 项 Dock

    private var bottomDock: some View {
        HStack(spacing: 0) {
            ForEach(ReaderDockTab.allCases, id: \.self) { tab in
                let isSelected = overlayState == .drawer(tab)
                let isAISpecial = tab == .aiSuperRes && (settings.aiSuperResEnabled || isSelected)
                let activeColor = isAISpecial ? ThemeTokens.readerAccentAILight : ThemeTokens.readerAccentBlue

                Button {
                    withAnimation(.snappy) {
                        if overlayState == .drawer(tab) {
                            overlayState = .hudOnly
                        } else {
                            overlayState = .drawer(tab)
                        }
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 18, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected || isAISpecial ? activeColor : ThemeTokens.readerTextSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
            }
        }
        .padding(.horizontal, 8)
        .background(ThemeTokens.readerHudSurface)
        .overlay(alignment: .top) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5)
        }
    }

    // MARK: - 5 个互斥子抽屉

    private func drawerContainer(for tab: ReaderDockTab) -> some View {
        @Bindable var bindable = settings
        return VStack(alignment: .leading, spacing: 14) {
            Capsule()
                .fill(.white.opacity(0.28))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)

            switch tab {
            case .readingMode:
                Text("阅读模式")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)

                Picker("阅读模式", selection: $bindable.layoutMode) {
                    ForEach(ReaderLayoutMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("首卷双页封面偏移校正")
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                    Spacer()
                    Picker("偏移", selection: $bindable.doublePageCoverOffset) {
                        Text("-1").tag(-1)
                        Text("0").tag(0)
                        Text("+1").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                }

                if settings.layoutMode == .singlePage && isViewportPortrait {
                    Toggle("竖屏宽图跨页自动拆页", isOn: $bindable.autoSplitWideSpreads)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                        .tint(ThemeTokens.readerAccentBlue)
                        .onChange(of: settings.autoSplitWideSpreads) { _, _ in
                            temporarilyViewingFullSpread = false
                            syncDisplayIndexToPhysicalPage(volume.currentPage)
                        }
                }

                if settings.layoutMode != .webtoon {
                    HStack {
                        Text("翻页动画")
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeTokens.readerTextPrimary)
                        Spacer()
                        Picker("翻页动画", selection: $bindable.pageTransitionStyle) {
                            ForEach(PageTransitionStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 210)
                    }
                }

            case .cropBorders:
                Toggle("自动去除扫描白边", isOn: $bindable.autoCropBorders)
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentBlue)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("裁切容差")
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeTokens.readerTextSecondary)
                        Spacer()
                        Text("\(Int(self.settings.cropTolerance * 100))%")
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.readerTextPrimary)
                    }
                    Slider(value: $bindable.cropTolerance, in: 0.02...0.25)
                        .tint(ThemeTokens.readerAccentBlue)
                }

            case .aiSuperRes:
                if let marker = offlineUpscaleMarker {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(ThemeTokens.statusSuccess)
                        Text("本卷已完成离线全量超分（\(marker.modelDisplayName) · \(marker.outputFormat.shortBadge)），阅读时免实时计算")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ThemeTokens.readerTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ThemeTokens.statusSuccess.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                }

                HStack {
                    Label("端侧 Core ML 超分 (Real-CUGAN)", systemImage: "sparkles")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                    Spacer()
                    Toggle("", isOn: $bindable.aiSuperResEnabled)
                        .labelsHidden()
                        .tint(ThemeTokens.readerAccentAI)
                }

                Picker("增强强度", selection: $bindable.aiStrength) {
                    ForEach(AISuperResStrength.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("保留漫画网点（仅增强不放大）", isOn: $bindable.preserveScreentone)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentAI)

            case .autoScroll:
                Toggle("开启自动滚动翻页", isOn: $bindable.autoScrollActive)
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentBlue)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("翻页节奏")
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeTokens.readerTextSecondary)
                        Spacer()
                        Text(String(format: "%.1f×", self.settings.autoScrollSpeed))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.readerTextPrimary)
                    }
                    Slider(value: $bindable.autoScrollSpeed, in: 0.3...3.0)
                        .tint(ThemeTokens.readerAccentBlue)
                }

                HStack {
                    Text("睡前定时自动停止")
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeTokens.readerTextSecondary)
                    Spacer()
                    Picker("定时", selection: $bindable.sleepTimerMinutes) {
                        Text("关闭").tag(0)
                        Text("15m").tag(15)
                        Text("30m").tag(30)
                        Text("60m").tag(60)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 200)
                }

            case .moreSettings:
                HStack {
                    Text("画布背景色")
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                    Spacer()
                    Picker("背景", selection: $bindable.canvasTheme) {
                        ForEach(ReaderCanvasTheme.allCases, id: \.self) { t in
                            Text(t.title).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }

                Toggle("阅读时保持屏幕常亮", isOn: $bindable.keepScreenAwake)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentBlue)

                Toggle("锁定当前屏幕方向", isOn: $bindable.orientationLocked)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentBlue)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: ThemeTokens.drawerTopRadius,
                topTrailingRadius: ThemeTokens.drawerTopRadius
            )
            .fill(ThemeTokens.readerDrawerSurface)
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: ThemeTokens.drawerTopRadius,
                topTrailingRadius: ThemeTokens.drawerTopRadius
            )
            .strokeBorder(.white.opacity(0.1), lineWidth: 1)
        )
    }

    // MARK: - 归档解码、[-1, +3] 预加载、自动滚动与外设

    private func openArchiveIfLocal() {
        if let url = volume.resolvedLocalCacheURL {
            if volume.localCachePath != url.path {
                volume.localCachePath = url.path
                try? modelContext.save()
            }
            guard let format = try? ArchiveEntryFilter.sniffFormat(at: url) else { return }
            switch format {
            case .zip:
                if let reader = try? ZipArchiveReader(url: url) {
                    zipReader = reader
                    offlineUpscaleMarker = OfflineSuperResolutionService.readUpscaleMarker(at: url)
                    if offlineUpscaleMarker != nil {
                        AppLogger.info(.ai, "reader detected offline upscaled volume=\(volume.title), skipping realtime AI")
                    }
                    if reader.pageCount > 0 && volume.totalPages != reader.pageCount {
                        volume.totalPages = reader.pageCount
                        volume.currentPage = min(volume.currentPage, reader.pageCount)
                    }
                }
            case .pdf:
                if let reader = try? PDFArchiveReader(url: url) {
                    pdfReader = reader
                    if reader.pageCount > 0 && volume.totalPages != reader.pageCount {
                        volume.totalPages = reader.pageCount
                        volume.currentPage = min(volume.currentPage, reader.pageCount)
                    }
                }
            case .rar:
                if let reader = try? RarArchiveReader(url: url) {
                    rarReader = reader
                    if reader.pageCount > 0 && volume.totalPages != reader.pageCount {
                        volume.totalPages = reader.pageCount
                        volume.currentPage = min(volume.currentPage, reader.pageCount)
                    }
                }
            default:
                break
            }
            return
        }

        // 若无本地缓存且 remotePath 是 guangyapan:// URL：换取临时签名直链 -> CBZ 走 HTTP Range 流式直读，PDF/CBR 下载至临时缓存
        if let remoteStr = volume.remotePath,
           let parsed = GuangYaPanURLCodec.parse(remoteStr) {
            let fmt = volume.fileFormat.uppercased()
            Task {
                do {
                    let signedURL = try await GuangYaPanClient.shared.fetchDownloadURL(
                        sourceID: parsed.sourceID,
                        fileID: parsed.fileID
                    )
                    if fmt == "CBZ" || fmt == "ZIP" {
                        let knownSize: Int64? = volume.fileSizeBytes > 0 ? volume.fileSizeBytes : nil
                        let reader = try await RemoteZipArchiveReader.open(
                            url: signedURL,
                            authHeader: nil,
                            knownFileSize: knownSize
                        )
                        await MainActor.run {
                            remoteZipReader = reader
                            if reader.pageCount > 0 {
                                volume.totalPages = reader.pageCount
                                volume.currentPage = min(max(1, volume.currentPage), reader.pageCount)
                                try? modelContext.save()
                            }
                            loadVisiblePages()
                        }
                    } else {
                        let dest = try await DownloadManager.shared.download(
                            from: signedURL,
                            suggestedFilename: "\(volume.id.uuidString).\(fmt.lowercased())",
                            authHeader: nil,
                            toTemporaryCache: true
                        )
                        await MainActor.run {
                            volume.localCachePath = dest.path
                            try? modelContext.save()
                            openArchiveIfLocal()
                            loadVisiblePages()
                        }
                    }
                } catch {
                    await MainActor.run {
                        remoteStreamError = error.localizedDescription
                    }
                }
            }
            return
        }

        // 若无本地缓存且 remotePath 是 kavita:// 章节 URL：启用 Kavita 原生按页流式直读 + 拉取服务端最新进度
        if let remoteStr = volume.remotePath,
           case .chapter(let sourceID, let libraryId, let seriesId, let volumeId, let chapterId, let pages)? = KavitaURLCodec.parse(remoteStr) {
            let resolvedPages = max(pages, volume.totalPages, 1)
            let reader = KavitaPageStreamReader(
                sourceID: sourceID,
                libraryId: libraryId,
                seriesId: seriesId,
                volumeId: volumeId,
                chapterId: chapterId,
                pageCount: resolvedPages
            )
            kavitaReader = reader
            if volume.totalPages != resolvedPages {
                volume.totalPages = resolvedPages
            }
            Task {
                if let remotePageNum = try? await KavitaClient.shared.fetchProgress(sourceID: sourceID, chapterId: chapterId) {
                    let remoteLocalPage = KavitaProgressMapper.toLocalPage(kavitaPageNum: remotePageNum, totalPages: resolvedPages)
                    await MainActor.run {
                        if remoteLocalPage > volume.currentPage {
                            volume.currentPage = min(remoteLocalPage, resolvedPages)
                            try? modelContext.save()
                        }
                        loadVisiblePages()
                    }
                } else {
                    await MainActor.run {
                        loadVisiblePages()
                    }
                }
            }
            return
        }

        // 若无本地缓存且 remotePath 是 smb:// URL：CBZ/ZIP 走流式直读，PDF/CBR 自动下载至临时缓存后打开
        if let remoteStr = volume.remotePath,
           remoteStr.lowercased().hasPrefix("smb://") {
            let creds = resolveRemoteCredentials()
            let fmt = volume.fileFormat.uppercased()
            if fmt == "CBZ" || fmt == "ZIP" {
                Task {
                    do {
                        let reader = try await SMBZipArchiveReader.open(
                            urlString: remoteStr,
                            username: creds.username,
                            password: creds.password
                        )
                        await MainActor.run {
                            smbZipReader = reader
                            if reader.pageCount > 0 {
                                volume.totalPages = reader.pageCount
                                volume.currentPage = min(volume.currentPage, reader.pageCount)
                            }
                            loadVisiblePages()
                        }
                    } catch {
                        await MainActor.run {
                            remoteStreamError = error.localizedDescription
                        }
                    }
                }
            } else {
                Task {
                    do {
                        StorageManager.shared.ensureDirectoriesExist()
                        let dest = StorageManager.shared.tempCacheDirectory
                            .appendingPathComponent("\(volume.id.uuidString).\(fmt.lowercased())")
                        try await SMBClient().downloadFile(
                            urlString: remoteStr,
                            username: creds.username,
                            password: creds.password,
                            to: dest
                        )
                        await MainActor.run {
                            volume.localCachePath = dest.path
                            try? modelContext.save()
                            openArchiveIfLocal()
                            loadVisiblePages()
                        }
                    } catch {
                        await MainActor.run {
                            remoteStreamError = error.localizedDescription
                        }
                    }
                }
            }
            return
        }

        // 若无本地缓存且 remotePath 是 HTTP(S) URL，则启用 HTTP Range 远端 CBZ 真·流式直读
        if let remoteStr = volume.remotePath,
           let remoteURL = URL(string: remoteStr),
           (remoteURL.scheme == "http" || remoteURL.scheme == "https") {
            let authHeader = resolveRemoteAuthHeader()
            let knownSize: Int64? = volume.fileSizeBytes > 0 ? volume.fileSizeBytes : nil
            Task {
                do {
                    let reader = try await RemoteZipArchiveReader.open(
                        url: remoteURL,
                        authHeader: authHeader,
                        knownFileSize: knownSize
                    )
                    await MainActor.run {
                        remoteZipReader = reader
                        if reader.pageCount > 0 {
                            volume.totalPages = reader.pageCount
                            volume.currentPage = min(max(1, volume.currentPage), reader.pageCount)
                        }
                        loadVisiblePages()
                    }
                } catch {
                    await MainActor.run {
                        remoteStreamError = error.localizedDescription
                    }
                }
            }
        }
    }

    /// 兜底：流式 Range 失败时将远端文件整包下载至临时缓存并以本地解析器打开
    private func downloadRemoteToTempAndOpen() {
        guard let remoteStr = volume.remotePath else { return }
        let fmt = volume.fileFormat.lowercased()
        let ext = fmt.isEmpty ? "cbz" : fmt
        remoteStreamError = nil

        Task {
            do {
                let downloadURL: URL
                let authHeader: String?
                if let parsed = GuangYaPanURLCodec.parse(remoteStr) {
                    downloadURL = try await GuangYaPanClient.shared.fetchDownloadURL(
                        sourceID: parsed.sourceID,
                        fileID: parsed.fileID
                    )
                    authHeader = nil
                } else if let directURL = URL(string: remoteStr),
                          (directURL.scheme == "http" || directURL.scheme == "https") {
                    downloadURL = directURL
                    authHeader = resolveRemoteAuthHeader()
                } else {
                    await MainActor.run { remoteStreamError = "当前源不支持整包下载回退" }
                    return
                }

                let dest = try await DownloadManager.shared.download(
                    from: downloadURL,
                    suggestedFilename: "\(volume.id.uuidString).\(ext)",
                    authHeader: authHeader,
                    toTemporaryCache: true
                )
                await MainActor.run {
                    volume.localCachePath = dest.path
                    try? modelContext.save()
                    openArchiveIfLocal()
                    loadVisiblePages()
                }
            } catch {
                await MainActor.run {
                    remoteStreamError = error.localizedDescription
                }
            }
        }
    }

    private func resolveRemoteCredentials() -> (username: String?, password: String?) {
        guard let sourceID = volume.remoteSourceID else { return (nil, nil) }
        let descriptor = FetchDescriptor<RemoteSource>(predicate: #Predicate { $0.id == sourceID })
        guard let source = (try? modelContext.fetch(descriptor))?.first else { return (nil, nil) }
        let password = KeychainService.shared.loadSecret(forAccount: sourceID.uuidString)
        return (source.username, password)
    }

    private func resolveRemoteAuthHeader() -> String? {
        let creds = resolveRemoteCredentials()
        guard let username = creds.username, !username.isEmpty, let password = creds.password else { return nil }
        return WebDAVClient.makeBasicAuthHeader(username: username, password: password)
    }

    private var isLocalReadingSource: Bool {
        zipReader != nil || pdfReader != nil || rarReader != nil
    }

    private func evaluateCurrentPreloadBudget() -> PreloadBudget {
        let availMem = DynamicPreloadPolicy.currentAvailableMemoryBytes()
        let avgDecodedBytes: Int
        if !decodedPages.isEmpty {
            let total = decodedPages.values.reduce(0) { $0 + ($1.bytesPerRow * $1.height) }
            avgDecodedBytes = max(1 * 1024 * 1024, total / decodedPages.count)
        } else {
            avgDecodedBytes = 16 * 1024 * 1024
        }

        let avgAIBytes: Int
        if !enhancedPages.isEmpty {
            let total = enhancedPages.values.reduce(0) { $0 + ($1.bytesPerRow * $1.height) }
            avgAIBytes = max(2 * 1024 * 1024, total / enhancedPages.count)
        } else {
            avgAIBytes = 18 * 1024 * 1024
        }

        let netKind = networkTracker.currentKind(isLocalSource: isLocalReadingSource)
        let thermal = PreloadThermalLevel.current()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let memWarn = Date() < memoryWarningUntil

        let env = PreloadEnvironment(
            availableMemoryBytes: availMem,
            averageDecodedPageBytes: avgDecodedBytes,
            averageEnhancedPageBytes: avgAIBytes,
            networkKind: netKind,
            thermalLevel: thermal,
            isLowPowerMode: lowPower,
            isDoublePageMode: settings.layoutMode == .doublePage,
            isFastTurning: isFastTurning,
            recentFetchLatencyMs: recentFetchLatencyMs,
            isUnderMemoryPressure: memWarn
        )
        let budget = DynamicPreloadPolicy.evaluate(env)

        // 仅在预算发生变化时写一条结构化诊断日志，便于上传分析且不刷屏
        if budget != lastLoggedBudget {
            lastLoggedBudget = budget
            let availMB = Int(availMem / (1024 * 1024))
            let decMB = String(format: "%.1f", Double(avgDecodedBytes) / (1024 * 1024))
            let aiMB = String(format: "%.1f", Double(avgAIBytes) / (1024 * 1024))
            AppLogger.info(
                .reader,
                "preload budget updated: ahead=\(budget.ahead) behind=\(budget.behind) aiLookahead=\(budget.aiLookahead) memCap=(\(budget.memoryDecodeCeiling),\(budget.memoryAICeiling)) keepDec=[-\(budget.keepDecodedBehind),+\(budget.keepDecodedAhead)] keepAI=[-\(budget.keepEnhancedBehind),+\(budget.keepEnhancedAhead)] reason=\(budget.reason) | availMemMB=\(availMB) avgDecMB=\(decMB) avgAIMB=\(aiMB) net=\(netKind.rawValue) latencyMs=\(recentFetchLatencyMs) thermal=\(thermal.rawValue) lowPower=\(lowPower) fastTurn=\(isFastTurning) memWarn=\(memWarn)"
            )
        }
        return budget
    }

    private func handleSystemMemoryWarning() {
        let beforeDecoded = decodedPages.count
        let beforeEnhanced = enhancedPages.count
        memoryWarningUntil = Date().addingTimeInterval(30)
        for task in pageDecodeTasks.values { task.cancel() }
        pageDecodeTasks.removeAll()
        pendingPreloadQueue.removeAll()
        aiEnhanceTask?.cancel()
        aiEnhanceTask = nil
        aiInferenceProgress = nil
        preloadCache.removeAll()

        let keepPages = Set(settings.layoutMode == .doublePage ? currentSpread.pages : [volume.currentPage])
        decodedPages = decodedPages.filter { keepPages.contains($0.key) }
        enhancedPages = enhancedPages.filter { keepPages.contains($0.key) }

        let availMB = Int(DynamicPreloadPolicy.currentAvailableMemoryBytes() / (1024 * 1024))
        AppLogger.warning(
            .reader,
            "system memory warning: evicted decoded \(beforeDecoded)->\(decodedPages.count), enhanced \(beforeEnhanced)->\(enhancedPages.count), availMemMB=\(availMB), entering 30s guard"
        )
        _ = evaluateCurrentPreloadBudget()
    }

    private func loadVisiblePages() {
        let budget = evaluateCurrentPreloadBudget()
        evictOutOfWindowPages(using: budget)

        let visiblePages = settings.layoutMode == .doublePage ? currentSpread.pages : [volume.currentPage]
        let idx = max(0, volume.currentPage - 1)

        let activeTotalCount: Int
        if let r = zipReader { activeTotalCount = r.pageCount }
        else if let r = pdfReader { activeTotalCount = r.pageCount }
        else if let r = rarReader { activeTotalCount = r.pageCount }
        else if let r = smbZipReader { activeTotalCount = r.pageCount }
        else if let r = remoteZipReader { activeTotalCount = r.pageCount }
        else if let r = kavitaReader { activeTotalCount = r.pageCount }
        else { activeTotalCount = 0 }

        let preloadPages: [Int]
        if activeTotalCount > 0 {
            preloadPages = PagePreloadCache.prioritizedPreloadIndices(
                around: idx,
                totalPages: activeTotalCount,
                ahead: budget.ahead,
                behind: budget.behind
            ).map { $0 + 1 }
        } else {
            preloadPages = []
        }

        // 仅取消滑出新窗口的在途任务；仍在窗口内（尤其是刚翻到的 +1 页）的下载/解码继续无中断完成，杜绝翻页重启转圈
        let desiredPages = Set(visiblePages).union(preloadPages)
        for (pageNum, task) in pageDecodeTasks where !desiredPages.contains(pageNum) {
            task.cancel()
            pageDecodeTasks.removeValue(forKey: pageNum)
        }

        for page in visiblePages {
            let hit = decodedPages[page] != nil || preloadCache.image(forKey: pageCacheKey(forPageIndex: max(0, page - 1))) != nil
            let inFlight = pageDecodeTasks[page] != nil
            if !hit {
                AppLogger.debug(.reader, "visible page miss page=\(page) inFlight=\(inFlight) activeTasks=\(pageDecodeTasks.count)")
            }
            ensurePageDecoded(pageNumber: page, priority: .userInitiated)
        }
        triggerSuperResolutionForVisiblePages(budget: budget)

        // 有界并发预加载队列：远程源最多 2 路并发（避免 6 路并发抢占单连接导致单页延迟飙升至 700ms+），本地最多 3 路
        pendingPreloadQueue = preloadPages
        pumpPreloadQueue()
    }

    private func pumpPreloadQueue() {
        let visiblePages = settings.layoutMode == .doublePage ? currentSpread.pages : [volume.currentPage]
        let hasVisibleLoading = visiblePages.contains { decodedPages[$0] == nil }
        let isRemote = (zipReader == nil && pdfReader == nil && rarReader == nil)
        let maxConcurrentPreloads: Int
        if isRemote {
            maxConcurrentPreloads = hasVisibleLoading ? 1 : 2
        } else {
            maxConcurrentPreloads = hasVisibleLoading ? 2 : 3
        }

        let visibleSet = Set(visiblePages)
        var activePreloadCount = pageDecodeTasks.keys.filter { !visibleSet.contains($0) }.count

        while activePreloadCount < maxConcurrentPreloads, !pendingPreloadQueue.isEmpty {
            let nextPage = pendingPreloadQueue.removeFirst()
            if decodedPages[nextPage] != nil { continue }
            if pageDecodeTasks[nextPage] != nil { continue }
            let key = pageCacheKey(forPageIndex: max(0, nextPage - 1))
            if let cached = preloadCache.image(forKey: key) {
                decodedPages[nextPage] = cached
                pageRenderRevision += 1
                continue
            }
            let isImmediateNext = (nextPage == volume.currentPage + 1)
            ensurePageDecoded(pageNumber: nextPage, priority: isImmediateNext ? .userInitiated : .medium)
            activePreloadCount += 1
        }
    }

    private func evictOutOfWindowPages(using budget: PreloadBudget) {
        let cur = volume.currentPage
        for p in PagePreloadCache.evictablePages(
            existingPages: decodedPages.keys,
            around: cur,
            keepBehind: budget.keepDecodedBehind,
            keepAhead: budget.keepDecodedAhead
        ) {
            decodedPages.removeValue(forKey: p)
        }
        for p in PagePreloadCache.evictablePages(
            existingPages: enhancedPages.keys,
            around: cur,
            keepBehind: budget.keepEnhancedBehind,
            keepAhead: budget.keepEnhancedAhead
        ) {
            enhancedPages.removeValue(forKey: p)
        }
    }

    private func ensurePageDecoded(pageNumber: Int, priority: TaskPriority = .userInitiated) {
        if decodedPages[pageNumber] != nil { return }
        let idx = max(0, pageNumber - 1)
        let key = pageCacheKey(forPageIndex: idx)

        // 命中内存缓存（已含去白边结果）：O(1) 瞬时返回，零主线程像素扫描
        if let cached = preloadCache.image(forKey: key) {
            if WideSpreadSplitPlanner.isWideSpread(width: cached.width, height: cached.height) {
                widePageIndices.insert(pageNumber)
            }
            decodedPages[pageNumber] = cached
            pageRenderRevision += 1
            return
        }

        // 去重：若该页已在下载/解码中，直接复用在途任务，绝不取消重启
        guard pageDecodeTasks[pageNumber] == nil else { return }

        let autoCrop = settings.autoCropBorders
        let tolerance = settings.cropTolerance
        let localZip = zipReader
        let localPdf = pdfReader
        let localRar = rarReader
        let smb = smbZipReader
        let remote = remoteZipReader
        let kavita = kavitaReader
        let cache = preloadCache

        let decodeStart = Date()
        let isRemoteDecode = (localZip == nil && localPdf == nil && localRar == nil)

        // 全部本地/远程解压、降采样与去白边均在后台线程完成，彻底不阻塞主线程 UI
        pageDecodeTasks[pageNumber] = Task.detached(priority: priority) {
            guard !Task.isCancelled else {
                await MainActor.run { _ = pageDecodeTasks.removeValue(forKey: pageNumber) }
                return
            }
            let rawCG: CGImage?
            if let localZip, idx < localZip.pageCount {
                rawCG = autoreleasepool {
                    guard let data = try? localZip.readImageData(at: idx) else { return nil }
                    return ImageIODecoder.downsample(data: data, maxPixelSize: 2400)
                }
            } else if let localPdf, idx < localPdf.pageCount {
                rawCG = autoreleasepool {
                    try? localPdf.renderPage(at: idx, maxPixelSize: 2400)
                }
            } else if let localRar, idx < localRar.pageCount {
                rawCG = autoreleasepool {
                    guard let data = try? localRar.readImageData(at: idx) else { return nil }
                    return ImageIODecoder.downsample(data: data, maxPixelSize: 2400)
                }
            } else if let smb, idx < smb.pageCount {
                if let data = try? await smb.readImageData(at: idx) {
                    rawCG = ImageIODecoder.downsample(data: data, maxPixelSize: 2400)
                } else {
                    rawCG = nil
                }
            } else if let remote, idx < remote.pageCount {
                if let data = try? await remote.readImageData(at: idx) {
                    rawCG = ImageIODecoder.downsample(data: data, maxPixelSize: 2400)
                } else {
                    rawCG = nil
                }
            } else if let kavita, idx < kavita.pageCount {
                if let data = try? await kavita.readImageData(at: idx) {
                    rawCG = ImageIODecoder.downsample(data: data, maxPixelSize: 2400)
                } else {
                    rawCG = nil
                }
            } else {
                rawCG = nil
            }

            let finalImg: CGImage?
            let isWide: Bool
            if !Task.isCancelled, let raw = rawCG {
                isWide = WideSpreadSplitPlanner.isWideSpread(width: raw.width, height: raw.height)
                let processed = autoCrop ? BorderCropDetector.cropBorders(from: raw, tolerance: tolerance) : raw
                cache.store(processed, forKey: key)
                finalImg = processed
            } else {
                isWide = false
                finalImg = nil
            }

            await MainActor.run {
                pageDecodeTasks.removeValue(forKey: pageNumber)
                let ms = Int(Date().timeIntervalSince(decodeStart) * 1000)
                if isRemoteDecode && !Task.isCancelled {
                    recentFetchLatencyMs = recentFetchLatencyMs == 0 ? ms : (recentFetchLatencyMs * 2 + ms) / 3
                }
                if !Task.isCancelled, let finalImg {
                    if isWide { widePageIndices.insert(pageNumber) }
                    decodedPages[pageNumber] = finalImg
                    pageRenderRevision += 1
                    AppLogger.debug(.reader, "page decode done page=\(pageNumber) remote=\(isRemoteDecode) ms=\(ms)")
                    if pageNumber == volume.currentPage || (settings.aiSuperResEnabled && aiEnhanceTask == nil && enhancedPages[pageNumber] == nil) {
                        triggerSuperResolutionForVisiblePages()
                    }
                }
                pumpPreloadQueue()
            }
        }
    }

    /// 两阶段 AI 超分推理队列：
    /// 阶段 1：高优推理当前可见页（显示实时推理进度）；
    /// 阶段 2：当前页就绪后，按动态预算 `budget.aiLookahead` 后台静默预推理后续页。
    private func triggerSuperResolutionForVisiblePages(budget providedBudget: PreloadBudget? = nil) {
        aiEnhanceTask?.cancel()
        aiEnhanceTask = nil
        aiEnhanceGeneration += 1
        let generation = aiEnhanceGeneration
        aiInferenceProgress = nil

        guard settings.aiSuperResEnabled, offlineUpscaleMarker == nil else {
            return
        }

        let budget = providedBudget ?? evaluateCurrentPreloadBudget()
        let visiblePages = settings.layoutMode == .doublePage ? currentSpread.pages : [volume.currentPage]
        let plan = PagePreloadCache.aiPreInferencePages(
            visiblePages: visiblePages,
            totalPages: volume.totalPages,
            lookahead: budget.aiLookahead
        )
        let strength = settings.aiStrength
        let preserve = settings.preserveScreentone

        let pendingVisible = plan.visible.compactMap { p -> (Int, CGImage)? in
            guard enhancedPages[p] == nil, let base = decodedPages[p] else { return nil }
            return (p, base)
        }
        let pendingPrefetch = plan.prefetch.filter { enhancedPages[$0] == nil }

        if budget.aiLookahead == 0 && pendingVisible.isEmpty {
            AppLogger.debug(.ai, "ai pre-inference paused by dynamic budget reason=\(budget.reason)")
            return
        }

        guard !pendingVisible.isEmpty || !pendingPrefetch.isEmpty else {
            return
        }

        aiEnhanceTask = Task {
            // 阶段 1：高优推理当前可见页（仅绑定当前 generation 与当前页，避免旧页异步回调串扰进度）
            for (page, base) in pendingVisible {
                guard !Task.isCancelled else { return }
                let t0 = Date()
                let colorType = PageColorClassifier.classify(base)
                let routedModelID = ModelDownloadManager.shared.resolveModelID(for: colorType)
                let routedModelName = ModelDownloadManager.shared.displayName(for: routedModelID)
                await MainActor.run {
                    if aiEnhanceGeneration == generation {
                        enhancedPageMeta[page] = (colorType, routedModelName)
                    }
                }
                let result = await SuperResolutionPipeline.shared.enhance(
                    image: base,
                    strength: strength,
                    preserveScreentone: preserve,
                    qualityMode: .realtime,
                    preferredModelID: routedModelID,
                    onProgress: { done, total in
                        Task { @MainActor in
                            guard aiEnhanceGeneration == generation, volume.currentPage == page else { return }
                            aiInferenceProgress = (page: page, done: done, total: total)
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                let outMB = String(format: "%.1f", Double(result.bytesPerRow * result.height) / (1024 * 1024))
                AppLogger.info(.ai, "ai visible enhance done page=\(page) color=\(colorType.rawValue) model=\(routedModelID ?? "builtin") ms=\(ms) outMB=\(outMB)")
                await MainActor.run {
                    guard aiEnhanceGeneration == generation else { return }
                    enhancedPages[page] = result
                    enhancedPageMeta[page] = (colorType, routedModelName)
                    pageRenderRevision += 1
                    if aiInferenceProgress?.page == page {
                        aiInferenceProgress = nil
                    }
                }
            }
            await MainActor.run {
                if aiEnhanceGeneration == generation {
                    aiInferenceProgress = nil
                }
            }

            // 阶段 2：后台静默预推理后续页（受动态预算 budget.aiLookahead 约束，不更新 aiInferenceProgress）
            for nextPage in pendingPrefetch {
                guard !Task.isCancelled else { return }
                let baseImage: CGImage? = await MainActor.run {
                    guard aiEnhanceGeneration == generation else { return nil }
                    if enhancedPages[nextPage] != nil { return nil }
                    if let decoded = decodedPages[nextPage] { return decoded }
                    let key = pageCacheKey(forPageIndex: max(0, nextPage - 1))
                    return preloadCache.image(forKey: key)
                }
                guard let base = baseImage, !Task.isCancelled else { continue }
                let t0 = Date()
                let colorType = PageColorClassifier.classify(base)
                let routedModelID = ModelDownloadManager.shared.resolveModelID(for: colorType)
                let routedModelName = ModelDownloadManager.shared.displayName(for: routedModelID)
                let result = await SuperResolutionPipeline.shared.enhance(
                    image: base,
                    strength: strength,
                    preserveScreentone: preserve,
                    qualityMode: .realtime,
                    preferredModelID: routedModelID
                )
                guard !Task.isCancelled else { return }
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                let outMB = String(format: "%.1f", Double(result.bytesPerRow * result.height) / (1024 * 1024))
                AppLogger.debug(.ai, "ai prefetch done page=\(nextPage) color=\(colorType.rawValue) model=\(routedModelID ?? "builtin") ms=\(ms) outMB=\(outMB)")
                await MainActor.run {
                    guard aiEnhanceGeneration == generation else { return }
                    enhancedPages[nextPage] = result
                    enhancedPageMeta[nextPage] = (colorType, routedModelName)
                    pageRenderRevision += 1
                }
            }

            await MainActor.run {
                if aiEnhanceGeneration == generation {
                    aiEnhanceTask = nil
                }
            }
        }
    }

    private func persistReadingProgress(newPage: Int) {
        guard !settings.incognitoMode else { return }
        volume.series?.lastReadAt = Date()
        if newPage >= volume.totalPages {
            volume.isRead = true
        }
        try? modelContext.save()

        // Kavita 章节：1.5 秒防抖回传阅读进度到服务端
        guard volume.remotePath?.lowercased().hasPrefix("\(KavitaURLCodec.scheme)://") == true else { return }
        kavitaProgressSyncTask?.cancel()
        kavitaProgressSyncTask = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            syncKavitaProgressImmediately(page: newPage)
        }
    }

    private func syncKavitaProgressImmediately(page: Int) {
        guard !settings.incognitoMode,
              let remoteStr = volume.remotePath,
              case .chapter(let sourceID, let libraryId, let seriesId, let volumeId, let chapterId, _)? = KavitaURLCodec.parse(remoteStr) else {
            return
        }
        let pageNum = KavitaProgressMapper.toKavitaPageNum(localPage: page, totalPages: volume.totalPages)
        let dto = KavitaProgressDTO(
            libraryId: libraryId,
            seriesId: seriesId,
            volumeId: volumeId,
            chapterId: chapterId,
            pageNum: pageNum
        )
        Task.detached(priority: .utility) {
            try? await KavitaClient.shared.saveProgress(sourceID: sourceID, progress: dto)
        }
    }

    /// 纯本地阅读流水记录（无痕模式或隐私书架严禁写入，SPEC v1.2 §4.2 & §7）
    private func recordReadingSessionIfAllowed() {
        guard !settings.incognitoMode else { return }
        guard !(volume.series?.isPrivateVault ?? false) else { return }
        let elapsed = Int(Date().timeIntervalSince(sessionStartDate))
        guard elapsed >= 5 || sessionPagesTurned > 0 else { return }
        let log = ReadingSessionLog(
            seriesID: volume.series?.id ?? volume.id,
            volumeID: volume.id,
            startedAt: sessionStartDate,
            durationSeconds: max(1, elapsed),
            pagesRead: max(1, sessionPagesTurned)
        )
        modelContext.insert(log)
        try? modelContext.save()
    }

    /// 退出阅读器时异步上报第三方追踪进度（未关联时自动尝试高置信度关联，无痕模式与隐私书架强制零请求，断网自动入队，SPEC v1.2 §3.1）
    private func syncThirdPartyTrackingOnExit() {
        guard let series = volume.series else { return }
        guard !TrackingSyncService.shouldBlockTracking(
            incognitoMode: settings.incognitoMode,
            isPrivateVault: series.isPrivateVault
        ) else {
            return
        }
        let seriesID = series.id
        let incognitoMode = settings.incognitoMode
        let context = modelContext

        Task { @MainActor in
            _ = await TrackingSyncService.shared.autoBindIfPossible(
                series: series,
                incognitoMode: incognitoMode,
                context: context
            )
            let allBindings = (try? context.fetch(FetchDescriptor<TrackingBinding>())) ?? []
            let targets = allBindings.filter { $0.series?.id == seriesID }
            guard !targets.isEmpty else { return }

            let progress = TrackingSyncService.computeLocalProgress(for: series)
            let snapshots = targets.map { ($0.providerEnum, $0.remoteSubjectID) }
            Task.detached(priority: .utility) {
                for (provider, subjectID) in snapshots {
                    _ = await TrackingSyncService.shared.syncBinding(
                        provider: provider,
                        subjectID: subjectID,
                        localProgress: progress.completedVolumeCount,
                        isCompleted: progress.isFullyCompleted,
                        incognitoMode: false,
                        isPrivateVault: false
                    )
                }
            }
        }
    }

    private func applyKeepScreenAwake(_ awake: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = awake
        #endif
    }

    private func restartAutoScrollTimer() {
        autoScrollTask?.cancel()
        let intervalSeconds = max(1.0, 4.0 / settings.autoScrollSpeed)
        autoScrollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(intervalSeconds))
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    guard !isAutoScrollPaused else { return }
                    if volume.currentPage < volume.totalPages {
                        goToNextPage()
                    } else {
                        settings.autoScrollActive = false
                    }
                }
            }
        }
    }

    private func restartSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        guard minutes > 0 else { return }
        sleepTimerTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                settings.autoScrollActive = false
                settings.sleepTimerMinutes = 0
            }
        }
    }

    private func setupExternalInputController() {
        inputController.bindings = ReaderInputController.defaultBindings(for: settings.readingDirection)
        inputController.onAction = { action in
            Task { @MainActor in
                handleInputAction(action)
            }
        }
        inputController.startListening()
    }
}

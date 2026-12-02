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

/// 06 / 07 沉浸阅读器（深色防刺眼 HUD、互斥状态机、Aspect Fit、RTL 进度条、5 个专属抽屉）
struct ImmersiveReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(ReaderSettings.self) private var settings

    @Bindable var volume: ComicVolume

    @State private var overlayState: ReaderOverlayState = .hidden
    @State private var isLiveTextEnabled = false
    @State private var isTouchLocked = false
    @State private var isComparingOriginal = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var decodedPageImage: CGImage?
    @State private var enhancedPageImage: CGImage?
    @State private var zipReader: ZipArchiveReader?
    @State private var pdfReader: PDFArchiveReader?

    private let preloadCache = PagePreloadCache()

    private var isRTL: Bool {
        settings.readingDirection == .rtl
    }

    private var isBookmarked: Bool {
        volume.bookmarkedPages.contains(volume.currentPage)
    }

    var body: some View {
        @Bindable var bindableSettings = settings

        ZStack {
            ThemeTokens.readerCanvasColor(for: settings.canvasTheme)
                .ignoresSafeArea()

            // 全屏 Aspect Fit 漫画画布（绝不裁切对白框，SPEC §5.2）
            readerCanvas
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isTouchLocked else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        switch overlayState {
                        case .hidden:
                            overlayState = .hudOnly
                        case .hudOnly, .drawer:
                            overlayState = .hidden
                        }
                    }
                }
                .onLongPressGesture(minimumDuration: 0.2, pressing: { pressing in
                    if settings.aiSuperResEnabled {
                        isComparingOriginal = pressing
                    }
                }, perform: {})

            // 左上角动态 AI 角标 + 右下角长按对比浮标 (SPEC §5.2)
            if let badgeText = settings.aiOverlayBadgeText {
                VStack {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .bold))
                            Text(isComparingOriginal ? "原图对比中" : badgeText)
                                .font(.system(size: 11, weight: .bold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            (isComparingOriginal ? Color.black.opacity(0.7) : ThemeTokens.readerAccentAI.opacity(0.88)),
                            in: Capsule()
                        )
                        .padding(.top, overlayState == .hidden ? 54 : 112)
                        .padding(.leading, 16)
                        Spacer()
                    }
                    Spacer()

                    if overlayState == .hidden {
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

            // 互斥浮层 UI
            if overlayState != .hidden {
                VStack(spacing: 0) {
                    topHUD
                    Spacer()

                    // .hudOnly 显示 RTL 进度条；.drawer 时自动隐藏进度条防止叠罗汉
                    if overlayState == .hudOnly {
                        RTLProgressSlider(
                            currentPage: $volume.currentPage,
                            totalPages: volume.totalPages,
                            isRTL: isRTL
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
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if case .drawer(let tab) = overlayState {
                        drawerContainer(for: tab, settings: bindableSettings)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    bottomDock
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(overlayState == .hidden)
        .persistentSystemOverlays(overlayState == .hidden ? .hidden : .automatic)
        .onAppear {
            openArchiveIfLocal()
            loadCurrentPage()
            if horizontalSizeClass == .regular && settings.layoutMode == .singlePage {
                settings.layoutMode = .doublePage
            }
        }
        .onChange(of: volume.currentPage) { _, newPage in
            if !settings.incognitoMode {
                volume.series?.lastReadAt = Date()
                if newPage >= volume.totalPages {
                    volume.isRead = true
                }
                try? modelContext.save()
            }
            loadCurrentPage()
        }
        .onChange(of: settings.autoCropBorders) { _, _ in
            loadCurrentPage()
        }
        .onChange(of: settings.cropTolerance) { _, _ in
            if settings.autoCropBorders { loadCurrentPage() }
        }
        .onChange(of: settings.aiSuperResEnabled) { _, _ in
            triggerSuperResolutionIfNeeded()
        }
        .onChange(of: settings.aiStrength) { _, _ in
            triggerSuperResolutionIfNeeded()
        }
        .onChange(of: settings.preserveScreentone) { _, _ in
            triggerSuperResolutionIfNeeded()
        }
    }

    // MARK: - 画布

    @ViewBuilder
    private var readerCanvas: some View {
        if settings.layoutMode == .webtoon {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(1...min(volume.totalPages, 12), id: \.self) { page in
                        pageGraphic(pageNumber: page)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        } else {
            GeometryReader { geo in
                HStack(spacing: settings.layoutMode == .doublePage ? settings.doublePageGutterSpacing : 0) {
                    if settings.layoutMode == .doublePage && volume.currentPage < volume.totalPages {
                        let leftPage = isRTL ? volume.currentPage + 1 : volume.currentPage
                        let rightPage = isRTL ? volume.currentPage : volume.currentPage + 1
                        pageGraphic(pageNumber: leftPage)
                            .frame(width: geo.size.width / 2, height: geo.size.height)
                        pageGraphic(pageNumber: rightPage)
                            .frame(width: geo.size.width / 2, height: geo.size.height)
                    } else {
                        pageGraphic(pageNumber: volume.currentPage)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .scaleEffect(zoomScale)
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in zoomScale = min(max(value, 1.0), 4.0) }
                        .onEnded { _ in
                            if zoomScale < 1.1 { withAnimation { zoomScale = 1.0 } }
                        }
                )
            }
        }
    }

    @ViewBuilder
    private func pageGraphic(pageNumber: Int) -> some View {
        #if canImport(UIKit)
        let activeCG: CGImage? = {
            guard pageNumber == volume.currentPage else { return nil }
            if settings.aiSuperResEnabled && !isComparingOriginal, let enhanced = enhancedPageImage {
                return enhanced
            }
            return decodedPageImage
        }()

        if let cg = activeCG {
            let uiImg = UIImage(cgImage: cg)
            #if canImport(VisionKit)
            if isLiveTextEnabled {
                LiveTextImageView(image: uiImg, isLiveTextEnabled: true)
            } else {
                Image(uiImage: uiImg)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
            #else
            Image(uiImage: uiImg)
                .resizable()
                .aspectRatio(contentMode: .fit)
            #endif
        } else if let cover = ComicCoverView.loadUIImage(from: volume.series?.coverCachePath) {
            Image(uiImage: cover)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    Text("P.\(pageNumber)")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(12)
                }
        } else {
            fallbackPagePlaceholder(pageNumber: pageNumber)
        }
        #else
        fallbackPagePlaceholder(pageNumber: pageNumber)
        #endif
    }

    private func fallbackPagePlaceholder(pageNumber: Int) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "book.pages")
                .font(.system(size: 40))
                .foregroundStyle(ThemeTokens.readerTextSecondary)
            Text("\(volume.title)")
                .font(.headline)
                .foregroundStyle(ThemeTokens.readerTextPrimary)
            Text("第 \(pageNumber) / \(volume.totalPages) 页")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(ThemeTokens.readerTextSecondary)
        }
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
                    }
                    try? modelContext.save()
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

    // MARK: - 5 个互斥子抽屉（保证至少 60% 以上漫画画面可见）

    private func drawerContainer(for tab: ReaderDockTab, settings: Bindable<ReaderSettings>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Capsule()
                .fill(.white.opacity(0.28))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)

            switch tab {
            case .readingMode:
                Text("阅读模式")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)

                Picker("阅读模式", selection: settings.layoutMode) {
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
                    Picker("偏移", selection: settings.doublePageCoverOffset) {
                        Text("-1").tag(-1)
                        Text("0").tag(0)
                        Text("+1").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                }

            case .cropBorders:
                Toggle("自动去除扫描白边", isOn: settings.autoCropBorders)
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
                    Slider(value: settings.cropTolerance, in: 0.02...0.25)
                        .tint(ThemeTokens.readerAccentBlue)
                }

            case .aiSuperRes:
                HStack {
                    Label("端侧 Core ML 超分 (Real-CUGAN)", systemImage: "sparkles")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ThemeTokens.readerTextPrimary)
                    Spacer()
                    Toggle("", isOn: settings.aiSuperResEnabled)
                        .labelsHidden()
                        .tint(ThemeTokens.readerAccentAI)
                }

                Picker("增强强度", selection: settings.aiStrength) {
                    ForEach(AISuperResStrength.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("保留漫画网点（仅增强不放大）", isOn: settings.preserveScreentone)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentAI)

            case .autoScroll:
                Toggle("开启自动滚动", isOn: settings.autoScrollActive)
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentBlue)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("滚动速度")
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeTokens.readerTextSecondary)
                        Spacer()
                        Text(String(format: "%.1f×", self.settings.autoScrollSpeed))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.readerTextPrimary)
                    }
                    Slider(value: settings.autoScrollSpeed, in: 0.3...3.0)
                        .tint(ThemeTokens.readerAccentBlue)
                }

                HStack {
                    Text("睡前定时自动停止")
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeTokens.readerTextSecondary)
                    Spacer()
                    Picker("定时", selection: settings.sleepTimerMinutes) {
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
                    Picker("背景", selection: settings.canvasTheme) {
                        ForEach(ReaderCanvasTheme.allCases, id: \.self) { t in
                            Text(t.title).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }

                Toggle("阅读时保持屏幕常亮", isOn: settings.keepScreenAwake)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .tint(ThemeTokens.readerAccentBlue)

                Toggle("锁定当前屏幕方向", isOn: settings.orientationLocked)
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

    // MARK: - 归档解码与 [-1, +3] 预加载

    private func openArchiveIfLocal() {
        guard let path = volume.localCachePath, FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(fileURLWithPath: path)
        guard let format = try? ArchiveEntryFilter.sniffFormat(at: url) else { return }
        switch format {
        case .zip:
            zipReader = try? ZipArchiveReader(url: url)
        case .pdf:
            pdfReader = try? PDFArchiveReader(url: url)
        default:
            break
        }
    }

    private func loadCurrentPage() {
        let idx = max(0, volume.currentPage - 1)
        let key = "\(volume.id.uuidString)_\(idx)"
        var resolvedImage: CGImage?
        if let cached = preloadCache.image(forKey: key) {
            resolvedImage = cached
        } else if let reader = zipReader, idx < reader.pageCount,
                  let data = try? reader.readImageData(at: idx),
                  let cg = ImageIODecoder.downsample(data: data, maxPixelSize: 2400) {
            preloadCache.store(cg, forKey: key)
            resolvedImage = cg
        } else if let reader = pdfReader, idx < reader.pageCount,
                  let cg = try? reader.renderPage(at: idx, maxPixelSize: 2400) {
            preloadCache.store(cg, forKey: key)
            resolvedImage = cg
        }

        if let img = resolvedImage, settings.autoCropBorders {
            decodedPageImage = BorderCropDetector.cropBorders(from: img, tolerance: settings.cropTolerance)
        } else {
            decodedPageImage = resolvedImage
        }
        enhancedPageImage = nil
        triggerSuperResolutionIfNeeded()

        if let reader = zipReader {
            preloadCache.preloadWindow(
                around: idx,
                totalPages: reader.pageCount,
                keyBuilder: { "\(volume.id.uuidString)_\($0)" },
                loader: { pageIdx in
                    guard let data = try? reader.readImageData(at: pageIdx) else { return nil }
                    return ImageIODecoder.downsample(data: data, maxPixelSize: 2400)
                }
            )
        }
    }

    private func triggerSuperResolutionIfNeeded() {
        guard settings.aiSuperResEnabled, let baseImage = decodedPageImage else {
            enhancedPageImage = nil
            return
        }
        let strength = settings.aiStrength
        let preserve = settings.preserveScreentone
        Task {
            let result = await SuperResolutionPipeline.shared.enhance(
                image: baseImage,
                strength: strength,
                preserveScreentone: preserve
            )
            await MainActor.run {
                enhancedPageImage = result
            }
        }
    }
}

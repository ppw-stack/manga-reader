import Foundation
import SwiftData

/// 演示数据与旧版模拟数据清理工具
public enum SampleLibrarySeeder {
    private static let legacyCleanupDefaultsKey = "com.mangareader.didCleanupLegacyMockData.v1"

    /// 一次性精准清理旧版自动播种的模拟书目与占位远程源，完整保留用户真实配置的 SMB/WebDAV 源与本地导入漫画
    @MainActor
    public static func removeLegacyMockDataIfNeeded(context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: legacyCleanupDefaultsKey) else { return }

        // 1. 清理封面路径为 bundle:// 的旧版模拟书目
        if let allSeries = try? context.fetch(FetchDescriptor<ComicSeries>()) {
            for series in allSeries {
                if let cover = series.coverCachePath, cover.hasPrefix("bundle://") {
                    context.delete(series)
                }
            }
        }

        // 2. 清理旧版默认占位远程源（绝不触碰用户自己添加的真实源）
        let legacyMockHosts: Set<String> = [
            "smb://192.168.1.10/Comics",
            "https://komga.local:25600/opds/v1.2/catalog",
            "https://dav.nas.local/manga",
            "icloud://MangaReader/Library",
            "openapi://alipan/Comics",
            "openapi://baidupan/Comics"
        ]
        if let allSources = try? context.fetch(FetchDescriptor<RemoteSource>()) {
            for source in allSources where legacyMockHosts.contains(source.hostURL) {
                context.delete(source)
            }
        }

        try? context.save()
        UserDefaults.standard.set(true, forKey: legacyCleanupDefaultsKey)
    }

    /// 按需导入 1 本内置真实多页示例漫画（用于首次空书架体验，绝不自动污染空书架）
    @MainActor
    public static func importBundledDemoComic(into context: ModelContext) -> ComicVolume? {
        guard let demo = installBundledDemoCBZ() else { return nil }
        let fileURL = URL(fileURLWithPath: demo.path)
        let fileName = fileURL.lastPathComponent

        if let existing = try? context.fetch(FetchDescriptor<ComicVolume>()),
           let matched = existing.first(where: { vol in
               guard let p = vol.localCachePath else { return false }
               return p == demo.path || (p as NSString).lastPathComponent == fileName
           }) {
            return matched
        }

        if let imported = try? ComicImporter.importLocalArchive(from: fileURL, into: context) {
            if imported.title == "echoes_vol4_demo" {
                imported.title = "苍穹回响 · 体验示例"
                imported.author = "内置体验样本"
                imported.summary = "内置多页演示漫画，可用于快速体验 RTL 翻页、白边裁切与端侧 AI 超分效果；阅读完可随时长按删除。"
                imported.volumes.first?.title = "示例卷 · 苍穹之翼"
                try? context.save()
            }
            return imported.sortedVolumes.first
        }

        return nil
    }

    @MainActor
    public static func seedIfEmpty(context: ModelContext) {
        let existingSeriesCount = (try? context.fetchCount(FetchDescriptor<ComicSeries>())) ?? 0
        if existingSeriesCount == 0 {
            seedSeries(into: context)
        } else {
            ensureBundledDemoCBZLinked(in: context)
        }
        let existingSourceCount = (try? context.fetchCount(FetchDescriptor<RemoteSource>())) ?? 0
        if existingSourceCount == 0 {
            seedRemoteSources(into: context)
        }
        try? context.save()
    }

    /// 将 Bundle 内置的真实多页原创 CBZ 复制到本地目录并绑定到演示卷，确保首次真机体验即可真实翻页
    private static func installBundledDemoCBZ() -> (path: String, size: Int64, pages: Int)? {
        guard let bundleURL = Bundle.main.url(
            forResource: "echoes_vol4_demo",
            withExtension: "cbz",
            subdirectory: "SampleCovers"
        ) ?? Bundle.main.url(forResource: "echoes_vol4_demo", withExtension: "cbz") else {
            return nil
        }
        StorageManager.shared.ensureDirectoriesExist()
        let dest = StorageManager.shared.localComicsDirectory.appendingPathComponent("echoes_vol4_demo.cbz")
        if !FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.copyItem(at: bundleURL, to: dest)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 6_500_000
        let pages = (try? ZipArchiveReader(url: dest).pageCount) ?? 6
        return (dest.path, size, pages)
    }

    @MainActor
    private static func ensureBundledDemoCBZLinked(in context: ModelContext) {
        guard let demo = installBundledDemoCBZ() else { return }
        let descriptor = FetchDescriptor<ComicVolume>()
        guard let volumes = try? context.fetch(descriptor) else { return }
        for vol in volumes where vol.title.contains("苍穹之翼") {
            if vol.localCachePath == nil || !FileManager.default.fileExists(atPath: vol.localCachePath!) {
                vol.localCachePath = demo.path
                vol.fileSizeBytes = demo.size
                vol.totalPages = demo.pages
                vol.currentPage = min(vol.currentPage, demo.pages)
            }
        }
    }

    @MainActor
    private static func seedSeries(into context: ModelContext) {
        let now = Date()

        let starDome = ComicSeries(
            title: "星穹回响：行星环观测日志",
            author: "林野航",
            summary: "在近地轨道环状空间站建成百年后，年轻的深空巡检员在废弃扇区拾获一段来自外环的异常脉冲信号。随着第四卷《苍穹之翼》展开，空间站隐藏的引力异常逐渐浮出水面。",
            tags: ["科幻", "硬核太空", "冒险", "单行本"],
            coverCachePath: "bundle://01-echoes-of-celestial-dome.png",
            sourceType: .smb,
            sourceName: "家庭 NAS · 流式直读",
            defaultDirection: .rtl,
            lastReadAt: now.addingTimeInterval(-300),
            collectionName: "科幻收藏",
            isOngoing: true
        )
        let demoCBZ = installBundledDemoCBZ()
        starDome.volumes = [
            ComicVolume(title: "第 1 卷 · 轨道起点", volumeNumber: 1, fileFormat: "CBZ", fileSizeBytes: 142_000_000, remotePath: "/Comics/星穹回响/Vol.01.cbz", localCachePath: demoCBZ?.path, totalPages: demoCBZ?.pages ?? 6, currentPage: demoCBZ?.pages ?? 6, isRead: true, series: starDome),
            ComicVolume(title: "第 2 卷 · 静默扇区", volumeNumber: 2, fileFormat: "CBZ", fileSizeBytes: 151_000_000, remotePath: "/Comics/星穹回响/Vol.02.cbz", localCachePath: demoCBZ?.path, totalPages: demoCBZ?.pages ?? 6, currentPage: demoCBZ?.pages ?? 6, isRead: true, series: starDome),
            ComicVolume(title: "第 3 卷 · 碎环信号", volumeNumber: 3, fileFormat: "CBZ", fileSizeBytes: 148_000_000, remotePath: "/Comics/星穹回响/Vol.03.cbz", totalPages: demoCBZ?.pages ?? 6, currentPage: demoCBZ?.pages ?? 6, isRead: true, series: starDome),
            ComicVolume(title: "第 4 卷 · 苍穹之翼", volumeNumber: 4, fileFormat: "CBZ", fileSizeBytes: demoCBZ?.size ?? 6_500_000, remotePath: "/Comics/星穹回响/Vol.04.cbz", localCachePath: demoCBZ?.path, totalPages: demoCBZ?.pages ?? 6, currentPage: 2, isRead: false, series: starDome),
            ComicVolume(title: "第 5 卷 · 远日点回声", volumeNumber: 5, fileFormat: "CBR", fileSizeBytes: 164_000_000, remotePath: "/Comics/星穹回响/Vol.05.cbr", totalPages: 196, currentPage: 1, isRead: false, series: starDome)
        ]

        let neon = ComicSeries(
            title: "义体霓虹缉凶：雨夜九号街区档案",
            author: "白川瞬",
            summary: "连绵酸雨笼罩的新港九号街区，义体维修师与警署调查员联手追查一桩记忆芯片篡改案。",
            tags: ["赛博朋克", "悬疑", "侦探"],
            coverCachePath: "bundle://02-cybernetic-neon-manhunt.png",
            sourceType: .local,
            sourceName: "本地导入",
            defaultDirection: .rtl,
            lastReadAt: now.addingTimeInterval(-7200),
            collectionName: "科幻收藏",
            isOngoing: true
        )
        neon.volumes = [
            ComicVolume(title: "第 1 卷 · 雨夜九号街", volumeNumber: 1, fileFormat: "CBZ", fileSizeBytes: 128_000_000, localCachePath: "/local/neon_v1.cbz", totalPages: 168, currentPage: 84, isRead: false, series: neon)
        ]

        let abyss = ComicSeries(
            title: "深渊锻造师",
            author: "赤铁工坊",
            summary: "深入古代遗迹地底熔炉的少年铁匠，以星尘矿石重铸失落光刃的奇幻旅程。",
            tags: ["奇幻", "冒险", "热血"],
            coverCachePath: "bundle://03-abyss-blacksmith.png",
            sourceType: .opds,
            sourceName: "Komga 书库 · OPDS-PSE",
            defaultDirection: .rtl,
            lastReadAt: now.addingTimeInterval(-86400),
            isOngoing: true
        )
        abyss.volumes = [
            ComicVolume(title: "第 1 卷 · 遗迹熔炉", volumeNumber: 1, fileFormat: "CBZ", fileSizeBytes: 136_000_000, remotePath: "/opds/abyss/1", totalPages: 176, currentPage: 44, isRead: false, series: abyss)
        ]

        let train = ComicSeries(
            title: "风栖列车时刻表",
            author: "青木微风",
            summary: "行驶在翡翠云海之上的蒸汽列车，记录着沿途十二座空中车站的温暖日常。",
            tags: ["治愈", "日常", "蒸汽奇幻"],
            coverCachePath: "bundle://04-windhaven-train-schedule.png",
            sourceType: .local,
            sourceName: "本地导入",
            defaultDirection: .rtl,
            lastReadAt: now.addingTimeInterval(-172800),
            isOngoing: false
        )
        train.volumes = [
            ComicVolume(title: "全 1 卷 · 云海终点站", volumeNumber: 1, fileFormat: "PDF", fileSizeBytes: 98_000_000, localCachePath: "/local/windhaven.pdf", totalPages: 140, currentPage: 140, isRead: true, series: train)
        ]

        let leap = ComicSeries(
            title: "破风之跃",
            author: "南风晴",
            summary: "海滨高中排球与田径部少年的夏日逆风起跳物语。",
            tags: ["运动", "青春", "校园"],
            coverCachePath: "bundle://05-breakwind-leap.png",
            sourceType: .smb,
            sourceName: "家庭 NAS · 流式直读",
            defaultDirection: .rtl,
            isOngoing: true
        )
        leap.volumes = [
            ComicVolume(title: "第 1 卷 · 逆风起跳", volumeNumber: 1, fileFormat: "CBZ", fileSizeBytes: 112_000_000, remotePath: "/Comics/破风之跃/Vol.01.cbz", totalPages: 160, currentPage: 22, isRead: false, series: leap)
        ]

        let gastro = ComicSeries(
            title: "魔药魔物赏味志",
            author: "炉火亭",
            summary: "边境酒馆主厨与植物学者共同编纂的异界食材烹饪图鉴。",
            tags: ["美食", "奇幻", "轻松"],
            coverCachePath: "bundle://06-monster-gastronomy-journal.png",
            sourceType: .local,
            sourceName: "本地导入",
            defaultDirection: .webtoon,
            isOngoing: true
        )
        gastro.volumes = [
            ComicVolume(title: "第 1 话 · 秘境炭烤菜单", volumeNumber: 1, fileFormat: "CBZ", fileSizeBytes: 86_000_000, localCachePath: "/local/gastro_v1.cbz", totalPages: 92, currentPage: 1, isRead: false, series: gastro)
        ]

        for series in [starDome, neon, abyss, train, leap, gastro] {
            context.insert(series)
        }
    }

    @MainActor
    private static func seedRemoteSources(into context: ModelContext) {
        let sources: [RemoteSource] = [
            RemoteSource(
                name: "家庭 NAS (SMB)",
                protocolType: .smb,
                hostURL: "smb://192.168.1.10/Comics",
                username: "manga_reader",
                rootFolderPath: "/Comics",
                lastSyncedAt: Date(),
                isOnline: true,
                latencyMs: 12,
                capabilities: ["SMB 3.0", "流式直读"]
            ),
            RemoteSource(
                name: "Komga 书库 (OPDS-PSE)",
                protocolType: .opds,
                hostURL: "https://komga.local:25600/opds/v1.2/catalog",
                username: "reader",
                rootFolderPath: "/opds/v1.2",
                lastSyncedAt: Date(),
                isOnline: true,
                latencyMs: 24,
                capabilities: ["双向进度同步", "流式直读"]
            ),
            RemoteSource(
                name: "WebDAV 服务器",
                protocolType: .webdav,
                hostURL: "https://dav.nas.local/manga",
                username: "reader",
                rootFolderPath: "/manga",
                lastSyncedAt: Date(),
                isOnline: true,
                latencyMs: 38,
                capabilities: ["HTTP Range", "流式直读"]
            ),
            RemoteSource(
                name: "iCloud Drive",
                protocolType: .icloud,
                hostURL: "icloud://MangaReader/Library",
                rootFolderPath: "/MangaReader",
                lastSyncedAt: Date(),
                isOnline: true,
                capabilities: ["按需下载", "系统托管"]
            )
        ]
        for source in sources {
            context.insert(source)
        }
    }
}

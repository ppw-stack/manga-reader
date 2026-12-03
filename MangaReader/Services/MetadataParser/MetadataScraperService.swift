import Foundation
import CoreGraphics
import ImageIO
import SwiftData
import UniformTypeIdentifiers

// MARK: - Provider & Candidate Models

public enum MetadataSourceProvider: String, CaseIterable, Sendable, Identifiable {
    case auto = "自动（中文优先）"
    case bangumi = "Bangumi"
    case anilist = "AniList"

    public var id: String { rawValue }

    public var shortName: String {
        switch self {
        case .auto: return "中文优先"
        case .bangumi: return "Bangumi"
        case .anilist: return "AniList"
        }
    }
}

public struct MetadataCandidate: Sendable, Equatable, Identifiable {
    public let id: String
    public let provider: MetadataSourceProvider
    public let subjectID: Int
    public let title: String
    public let originalTitle: String?
    public let author: String?
    public let summary: String
    public let tags: [String]
    public let coverURL: String?
    public let releaseYear: Int?
    public let isOngoing: Bool?
    public let score: Double?

    public init(
        id: String,
        provider: MetadataSourceProvider,
        subjectID: Int,
        title: String,
        originalTitle: String? = nil,
        author: String? = nil,
        summary: String = "",
        tags: [String] = [],
        coverURL: String? = nil,
        releaseYear: Int? = nil,
        isOngoing: Bool? = nil,
        score: Double? = nil
    ) {
        self.id = id
        self.provider = provider
        self.subjectID = subjectID
        self.title = title
        self.originalTitle = originalTitle
        self.author = author
        self.summary = summary
        self.tags = tags
        self.coverURL = coverURL
        self.releaseYear = releaseYear
        self.isOngoing = isOngoing
        self.score = score
    }
}

// MARK: - Bangumi DTOs & Parser

public enum BangumiMetadataParser {
    struct SearchResponse: Decodable {
        let data: [SubjectItem]?
    }

    struct SubjectItem: Decodable {
        let id: Int
        let name: String?
        let name_cn: String?
        let summary: String?
        let date: String?
        let air_date: String?
        let score: Double?
        let series: Bool?
        let rating: Rating?
        let images: Images?
        let tags: [Tag]?
        let infobox: [InfoboxEntry]?
    }

    struct Rating: Decodable {
        let score: Double?
    }

    struct Images: Decodable {
        let large: String?
        let common: String?
        let medium: String?
    }

    struct Tag: Decodable {
        let name: String?
        let count: Int?
    }

    struct InfoboxEntry: Decodable {
        let key: String?
        let value: InfoboxValue?
    }

    enum InfoboxValue: Decodable {
        case string(String)
        case list([InfoboxKV])
        case unknown

        struct InfoboxKV: Decodable {
            let k: String?
            let v: String?
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self) {
                self = .string(str)
            } else if let arr = try? container.decode([InfoboxKV].self) {
                self = .list(arr)
            } else {
                self = .unknown
            }
        }

        var flattenedText: String {
            switch self {
            case .string(let s):
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            case .list(let items):
                return items.compactMap { $0.v?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " / ")
            case .unknown:
                return ""
            }
        }
    }

    private static let ignoredGenericTags: Set<String> = [
        "漫画", "漫畫", "日本漫画", "单行本", "全一卷", "轻小说", "小说"
    ]

    public static func parseSearchResponse(_ data: Data) throws -> [MetadataCandidate] {
        let resp = try JSONDecoder().decode(SearchResponse.self, from: data)
        let items = resp.data ?? []
        // 优先排：系列条目(series==true) + 有中文译名 + 有中文简介，避免单行本日文条目排在最前面
        let sorted = items.enumerated().sorted { lhs, rhs in
            let lScore = chinesePreferenceScore(lhs.element)
            let rScore = chinesePreferenceScore(rhs.element)
            if lScore != rScore { return lScore > rScore }
            return lhs.offset < rhs.offset
        }
        return sorted.map { mapSubject($0.element) }
    }

    private static func chinesePreferenceScore(_ item: SubjectItem) -> Int {
        var score = 0
        if item.series == true { score += 4 }
        if let cn = item.name_cn, !cn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            score += 2
        }
        if let summary = item.summary, containsChineseCharacters(summary) && !containsJapaneseKana(summary) {
            score += 3
        } else if let summary = item.summary, containsChineseCharacters(summary) {
            score += 1
        }
        return score
    }

    private static func containsChineseCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    private static func containsJapaneseKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
    }

    public static func parseSubjectDetail(_ data: Data) throws -> MetadataCandidate {
        let item = try JSONDecoder().decode(SubjectItem.self, from: data)
        return mapSubject(item)
    }

    private static func mapSubject(_ item: SubjectItem) -> MetadataCandidate {
        let cn = item.name_cn?.trimmingCharacters(in: .whitespacesAndNewlines)
        let orig = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = (cn?.isEmpty == false) ? cn! : (orig ?? "未知作品")
        let altTitle = (cn?.isEmpty == false && orig != cn) ? orig : nil

        let dateStr = item.date ?? item.air_date
        let year = dateStr.flatMap { str -> Int? in
            let prefix = String(str.prefix(4))
            return Int(prefix)
        }

        let author = extractAuthor(from: item.infobox)
        let isOngoing = extractOngoingStatus(from: item.infobox)

        var tags = (item.tags ?? [])
            .sorted { ($0.count ?? 0) > ($1.count ?? 0) }
            .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !ignoredGenericTags.contains($0) }
        tags = Array(tags.prefix(8))
        if let year, year > 0 {
            let yTag = "\(year)年"
            if !tags.contains(yTag) { tags.append(yTag) }
        }

        let summary = (item.summary ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let cover = item.images?.large ?? item.images?.common ?? item.images?.medium
        let score = item.rating?.score ?? item.score

        return MetadataCandidate(
            id: "bgm_\(item.id)",
            provider: .bangumi,
            subjectID: item.id,
            title: displayTitle,
            originalTitle: altTitle,
            author: author,
            summary: summary,
            tags: tags,
            coverURL: cover,
            releaseYear: year,
            isOngoing: isOngoing,
            score: score
        )
    }

    private static func extractAuthor(from infobox: [InfoboxEntry]?) -> String? {
        guard let infobox else { return nil }
        let preferredKeys = ["作者", "作画", "原作", "漫画", "著", "文"]
        var collected: [String] = []
        for key in preferredKeys {
            for entry in infobox where entry.key == key {
                let text = entry.value?.flattenedText ?? ""
                if !text.isEmpty && !collected.contains(text) {
                    collected.append(text)
                }
            }
            if !collected.isEmpty && key == "作者" { break }
        }
        return collected.isEmpty ? nil : collected.joined(separator: " / ")
    }

    private static func extractOngoingStatus(from infobox: [InfoboxEntry]?) -> Bool? {
        guard let infobox else { return nil }
        for entry in infobox {
            guard let key = entry.key else { continue }
            let val = entry.value?.flattenedText ?? ""
            if key == "结束" || key == "完结" {
                return val.isEmpty ? true : false
            }
            if key == "连载状态" || key == "状态" {
                if val.contains("完结") || val.contains("完結") { return false }
                if val.contains("连载") || val.contains("連載") { return true }
            }
        }
        return nil
    }
}

// MARK: - AniList DTOs & Parser

public enum AniListMetadataParser {
    struct GraphQLResponse: Decodable {
        let data: DataNode?
    }

    struct DataNode: Decodable {
        let Page: PageNode?
    }

    struct PageNode: Decodable {
        let media: [MediaItem]?
    }

    struct MediaItem: Decodable {
        let id: Int
        let title: TitleNode?
        let description: String?
        let coverImage: CoverNode?
        let genres: [String]?
        let status: String?
        let averageScore: Int?
        let startDate: DateNode?
        let staff: StaffConnection?
    }

    struct TitleNode: Decodable {
        let native: String?
        let romaji: String?
        let english: String?
    }

    struct CoverNode: Decodable {
        let extraLarge: String?
        let large: String?
        let medium: String?
    }

    struct DateNode: Decodable {
        let year: Int?
    }

    struct StaffConnection: Decodable {
        let edges: [StaffEdge]?
    }

    struct StaffEdge: Decodable {
        let role: String?
        let node: StaffNode?
    }

    struct StaffNode: Decodable {
        let name: StaffName?
    }

    struct StaffName: Decodable {
        let full: String?
        let native: String?
    }

    public static func parseGraphQLResponse(_ data: Data) throws -> [MetadataCandidate] {
        let resp = try JSONDecoder().decode(GraphQLResponse.self, from: data)
        return (resp.data?.Page?.media ?? []).map { item in
            let primaryTitle = item.title?.native ?? item.title?.english ?? item.title?.romaji ?? "Unknown"
            let altTitle = [item.title?.english, item.title?.romaji]
                .compactMap { $0 }
                .first { $0 != primaryTitle }

            let staffEdges = item.staff?.edges ?? []
            let storyArtNames = staffEdges
                .filter { edge in
                    let r = (edge.role ?? "").lowercased()
                    return r.contains("story") || r.contains("art") || r.contains("original")
                }
                .compactMap { $0.node?.name?.native ?? $0.node?.name?.full }
                .filter { !$0.isEmpty }
            let uniqueAuthors = Array(NSOrderedSet(array: storyArtNames)).compactMap { $0 as? String }
            let author = uniqueAuthors.isEmpty ? nil : uniqueAuthors.prefix(2).joined(separator: " / ")

            let cleanedDesc = (item.description ?? "")
                .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            var tags = (item.genres ?? [])
                .filter { !$0.isEmpty }
                .map { Self.translateGenreToChinese($0) }
            if let year = item.startDate?.year, year > 0 {
                tags.append("\(year)年")
            }

            let isOngoing: Bool? = switch item.status?.uppercased() {
            case "RELEASING", "HIATUS": true
            case "FINISHED", "CANCELLED": false
            default: nil
            }

            let score = item.averageScore.map { Double($0) / 10.0 }
            let cover = item.coverImage?.extraLarge ?? item.coverImage?.large ?? item.coverImage?.medium

            return MetadataCandidate(
                id: "al_\(item.id)",
                provider: .anilist,
                subjectID: item.id,
                title: primaryTitle,
                originalTitle: altTitle,
                author: author,
                summary: cleanedDesc,
                tags: tags,
                coverURL: cover,
                releaseYear: item.startDate?.year,
                isOngoing: isOngoing,
                score: score
            )
        }
    }

    public static func translateGenreToChinese(_ genre: String) -> String {
        switch genre.lowercased() {
        case "action": return "动作"
        case "adventure": return "冒险"
        case "comedy": return "喜剧"
        case "drama": return "剧情"
        case "ecchi": return "卖肉"
        case "fantasy": return "奇幻"
        case "horror": return "恐怖"
        case "mahou shoujo": return "魔法少女"
        case "mecha": return "机战"
        case "music": return "音乐"
        case "mystery": return "悬疑"
        case "psychological": return "心理"
        case "romance": return "恋爱"
        case "sci-fi": return "科幻"
        case "slice of life": return "日常"
        case "sports": return "运动"
        case "supernatural": return "超自然"
        case "thriller": return "惊悚"
        case "dark fantasy": return "黑暗奇幻"
        default: return genre
        }
    }
}

// MARK: - Unified Metadata Scraper Service

public final class MetadataScraperService: @unchecked Sendable {
    public static let shared = MetadataScraperService()

    private static let userAgent = "MangaReader-iOS/1.0 (https://github.com/ppw-stack/stitch-ios-manga-reader-library)"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// 搜索外部元数据候选列表（支持自动 Bangumi 优先 + AniList 兜底）
    public func search(
        query: String,
        provider: MetadataSourceProvider = .auto
    ) async throws -> [MetadataCandidate] {
        let keyword = MangaTitleCleaner.clean(query)
        guard !keyword.isEmpty else { return [] }

        switch provider {
        case .bangumi:
            return try await searchBangumi(keyword: keyword)
        case .anilist:
            return try await searchAniList(keyword: keyword)
        case .auto:
            let bgmResults = (try? await searchBangumi(keyword: keyword)) ?? []
            if !bgmResults.isEmpty {
                return bgmResults
            }
            // 若英文/罗马音书名在 Bangumi 未直接命中，先查 AniList 拿到日文原名再回查 Bangumi 获取完整中文元数据
            let alResults = (try? await searchAniList(keyword: keyword)) ?? []
            if let nativeTitle = alResults.first?.title,
               !nativeTitle.isEmpty,
               nativeTitle.lowercased() != keyword.lowercased() {
                let bridgedBGM = (try? await searchBangumi(keyword: nativeTitle)) ?? []
                if !bridgedBGM.isEmpty {
                    return bridgedBGM
                }
            }
            return alResults
        }
    }

    /// 补全单条候选的完整详情（Bangumi 搜索结果不含 infobox 作者，需要调一次 /v0/subjects/{id}）
    public func enrichDetail(for candidate: MetadataCandidate) async -> MetadataCandidate {
        guard candidate.provider == .bangumi else { return candidate }
        guard let url = URL(string: "https://api.bgm.tv/v0/subjects/\(candidate.subjectID)") else {
            return candidate
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let detailed = try? BangumiMetadataParser.parseSubjectDetail(data) else {
            return candidate
        }
        return detailed
    }

    /// 将选中的外部元数据写入 ComicSeries（可选替换封面）
    @MainActor
    public func apply(
        candidate: MetadataCandidate,
        to series: ComicSeries,
        replaceCover: Bool,
        context: ModelContext,
        storage: StorageManager = .shared
    ) async {
        let enriched = await enrichDetail(for: candidate)

        if let author = enriched.author, !author.isEmpty {
            series.author = author
        }
        if !enriched.summary.isEmpty {
            series.summary = enriched.summary
        }
        if !enriched.tags.isEmpty {
            series.tags = enriched.tags
        }
        if let ongoing = enriched.isOngoing {
            series.isOngoing = ongoing
        }

        let hasExistingCover = series.coverCachePath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        if (replaceCover || !hasExistingCover),
           let coverURLStr = enriched.coverURL,
           let coverURL = URL(string: coverURLStr) {
            if let savedPath = await downloadAndCacheCover(from: coverURL, storage: storage) {
                series.coverCachePath = savedPath
            }
        }

        try? context.save()
    }

    /// 后台自动补全单部缺失元数据的作品（仅高置信度命中时写入，防止误匹配）
    @MainActor
    @discardableResult
    public func autoScrapeIfMissing(
        series: ComicSeries,
        context: ModelContext,
        storage: StorageManager = .shared
    ) async -> Bool {
        let isDefaultAuthor = series.author.isEmpty || series.author == "未知作者" || series.author == "Kavita"
        guard series.summary.isEmpty || isDefaultAuthor else { return false }

        guard let candidates = try? await search(query: series.title, provider: .auto),
              let top = candidates.first else {
            return false
        }

        let titles = [top.title, top.originalTitle].compactMap { $0 }
        guard MangaTitleCleaner.isHighConfidenceMatch(query: series.title, candidateTitles: titles) else {
            return false
        }

        await apply(candidate: top, to: series, replaceCover: false, context: context, storage: storage)
        return true
    }

    // MARK: - Provider Requests

    private func searchBangumi(keyword: String) async throws -> [MetadataCandidate] {
        guard let url = URL(string: "https://api.bgm.tv/v0/search/subjects?limit=8") else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let payload: [String: Any] = [
            "keyword": keyword,
            "sort": "match",
            "filter": [
                "type": [1],
                "tag": ["漫画"]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            let results = try BangumiMetadataParser.parseSearchResponse(data)
            if !results.isEmpty { return results }
        }

        // 若加了 "漫画" 标签过滤无结果，放宽到全部书籍类型 (type: [1]) 再搜一次
        let relaxedPayload: [String: Any] = [
            "keyword": keyword,
            "sort": "match",
            "filter": ["type": [1]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: relaxedPayload)
        let (data2, resp2) = try await session.data(for: req)
        guard let http2 = resp2 as? HTTPURLResponse, (200...299).contains(http2.statusCode) else {
            return []
        }
        return try BangumiMetadataParser.parseSearchResponse(data2)
    }

    private func searchAniList(keyword: String) async throws -> [MetadataCandidate] {
        guard let url = URL(string: "https://graphql.anilist.co") else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let query = """
        query ($search: String) {
          Page(page: 1, perPage: 8) {
            media(search: $search, type: MANGA) {
              id
              title { native romaji english }
              description(asHtml: false)
              coverImage { extraLarge large medium }
              genres
              status
              averageScore
              startDate { year }
              staff(perPage: 6) {
                edges {
                  role
                  node { name { full native } }
                }
              }
            }
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["search": keyword]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }
        return try AniListMetadataParser.parseGraphQLResponse(data)
    }

    private func downloadAndCacheCover(from url: URL, storage: StorageManager) async -> String? {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let cg = ImageIODecoder.downsample(data: data, maxPixelSize: 800) else {
            return nil
        }

        storage.ensureDirectoriesExist()
        let fileURL = storage.thumbnailsDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        guard let dest = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(dest, cg, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return fileURL.path
    }
}

import Foundation
import CoreGraphics
import ImageIO
import SwiftData
import UniformTypeIdentifiers

// MARK: - Provider & Candidate Models

public enum MetadataSourceProvider: String, CaseIterable, Sendable, Identifiable {
    case auto = "自动（智能降级）"
    case bangumi = "Bangumi"
    case mangadex = "MangaDex"
    case anilist = "AniList"

    public var id: String { rawValue }

    public var shortName: String {
        switch self {
        case .auto: return "自动"
        case .bangumi: return "Bangumi"
        case .mangadex: return "MangaDex"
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
    public let aliases: [String]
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
        aliases: [String] = [],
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
        self.aliases = aliases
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

    struct LegacySearchResponse: Decodable {
        let list: [SubjectItem]?
    }

    struct SubjectItem: Decodable {
        let id: Int
        let name: String?
        let name_cn: String?
        let platform: String?
        let summary: String?
        let date: String?
        let air_date: String?
        let score: Double?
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

        var flattenedValues: [String] {
            switch self {
            case .string(let s):
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? [] : [trimmed]
            case .list(let items):
                return items.compactMap { $0.v?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            case .unknown:
                return []
            }
        }

        var flattenedText: String {
            flattenedValues.joined(separator: " / ")
        }
    }

    private static let ignoredGenericTags: Set<String> = [
        "漫画", "漫畫", "日本漫画", "单行本", "全一卷", "轻小说", "小说"
    ]

    public static func parseSearchResponse(_ data: Data) throws -> [MetadataCandidate] {
        let resp = try JSONDecoder().decode(SearchResponse.self, from: data)
        let items = resp.data ?? []
        // 优先排列 platform == "漫画" 的条目
        let sorted = items.sorted { lhs, rhs in
            let lManga = (lhs.platform == "漫画")
            let rManga = (rhs.platform == "漫画")
            if lManga != rManga { return lManga && !rManga }
            return false
        }
        return sorted.map { mapSubject($0) }
    }

    public static func parseLegacySearchResponse(_ data: Data) throws -> [MetadataCandidate] {
        let resp = try JSONDecoder().decode(LegacySearchResponse.self, from: data)
        return (resp.list ?? []).map { mapSubject($0) }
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

        let aliases = extractAliases(from: item.infobox)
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
            aliases: aliases,
            author: author,
            summary: summary,
            tags: tags,
            coverURL: cover,
            releaseYear: year,
            isOngoing: isOngoing,
            score: score
        )
    }

    private static func extractAliases(from infobox: [InfoboxEntry]?) -> [String] {
        guard let infobox else { return [] }
        var aliases: [String] = []
        for entry in infobox where entry.key == "别名" || entry.key == "中文名" {
            for val in entry.value?.flattenedValues ?? [] {
                if !aliases.contains(val) {
                    aliases.append(val)
                }
            }
        }
        return aliases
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

            var tags = (item.genres ?? []).filter { !$0.isEmpty }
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
}

// MARK: - MangaDex DTOs & Parser

public enum MangaDexMetadataParser {
    struct SearchResponse: Decodable {
        let data: [MangaItem]?
    }

    struct MangaItem: Decodable {
        let id: String
        let attributes: Attributes
        let relationships: [Relationship]?
    }

    struct Attributes: Decodable {
        let title: [String: String]?
        let altTitles: [[String: String]]?
        let description: [String: String]?
        let status: String?
        let year: Int?
        let tags: [TagItem]?
    }

    struct TagItem: Decodable {
        let attributes: TagAttributes?
    }

    struct TagAttributes: Decodable {
        let name: [String: String]?
    }

    struct Relationship: Decodable {
        let type: String?
        let attributes: RelationshipAttributes?
    }

    struct RelationshipAttributes: Decodable {
        let name: String?
        let fileName: String?
    }

    public static func parseSearchResponse(_ data: Data) throws -> [MetadataCandidate] {
        let resp = try JSONDecoder().decode(SearchResponse.self, from: data)
        return (resp.data ?? []).map { item in
            let titleMap = item.attributes.title ?? [:]
            let altMaps = item.attributes.altTitles ?? []

            func firstLocalized(_ keys: [String]) -> String? {
                for key in keys {
                    if let v = titleMap[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                        return v
                    }
                    for alt in altMaps {
                        if let v = alt[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                            return v
                        }
                    }
                }
                return nil
            }

            let zhTitle = firstLocalized(["zh", "zh-hk", "zh-ro"])
            let fallbackTitle = firstLocalized(["ja", "en", "ja-ro"]) ?? titleMap.values.first ?? "未知作品"
            let displayTitle = zhTitle ?? fallbackTitle
            let origTitle = firstLocalized(["ja", "ja-ro", "en"]).flatMap { $0 == displayTitle ? nil : $0 }

            var aliases: [String] = []
            for v in titleMap.values {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !aliases.contains(t) { aliases.append(t) }
            }
            for alt in altMaps {
                for v in alt.values {
                    let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty && !aliases.contains(t) { aliases.append(t) }
                }
            }

            let descMap = item.attributes.description ?? [:]
            let summary = (descMap["zh"] ?? descMap["zh-hk"] ?? descMap["en"] ?? descMap["ja"] ?? descMap.values.first ?? "")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let rels = item.relationships ?? []
            var authorNames: [String] = []
            var coverFileName: String?
            for rel in rels {
                if rel.type == "author" || rel.type == "artist",
                   let name = rel.attributes?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty, !authorNames.contains(name) {
                    authorNames.append(name)
                } else if rel.type == "cover_art",
                          let fn = rel.attributes?.fileName?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !fn.isEmpty {
                    coverFileName = fn
                }
            }
            let author = authorNames.isEmpty ? nil : authorNames.prefix(2).joined(separator: " / ")
            let coverURL = coverFileName.map { "https://uploads.mangadex.org/covers/\(item.id)/\($0).512.jpg" }

            var tags = (item.attributes.tags ?? []).compactMap { tag -> String? in
                guard let nameMap = tag.attributes?.name else { return nil }
                return (nameMap["zh"] ?? nameMap["zh-hk"] ?? nameMap["en"] ?? nameMap.values.first)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            tags = Array(tags.prefix(8))
            if let year = item.attributes.year, year > 0 {
                let yTag = "\(year)年"
                if !tags.contains(yTag) { tags.append(yTag) }
            }

            let isOngoing: Bool? = switch item.attributes.status?.lowercased() {
            case "ongoing", "hiatus": true
            case "completed", "cancelled": false
            default: nil
            }

            return MetadataCandidate(
                id: "mdx_\(item.id)",
                provider: .mangadex,
                subjectID: abs(item.id.hashValue),
                title: displayTitle,
                originalTitle: origTitle,
                aliases: aliases,
                author: author,
                summary: summary,
                tags: tags,
                coverURL: coverURL,
                releaseYear: item.attributes.year,
                isOngoing: isOngoing,
                score: nil
            )
        }
    }
}

// MARK: - Unified Metadata Scraper Service

public final class MetadataScraperService: @unchecked Sendable {
    public static let shared = MetadataScraperService()

    private static let userAgent = "Taka-iOS/1.0 (https://github.com/ppw-stack/taka)"
    private let session: URLSession
    private let rateLimiter: MetadataAPIRateLimiter

    private static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.makeDefaultSession()
        self.rateLimiter = .shared
    }

    init(session: URLSession, rateLimiter: MetadataAPIRateLimiter) {
        self.session = session
        self.rateLimiter = rateLimiter
    }

    /// 搜索外部元数据候选列表（支持主标题 + 括号副标题自动降级，Bangumi 优先 + AniList 兜底）
    public func search(
        query: String,
        provider: MetadataSourceProvider = .auto
    ) async throws -> [MetadataCandidate] {
        let start = Date()
        let keywords = MangaTitleCleaner.extractSearchKeywords(from: query)
        AppLogger.info(.metadata, "search start raw='\(query)' keywords=\(keywords) provider=\(provider.shortName)")
        guard !keywords.isEmpty else {
            AppLogger.warning(.metadata, "search aborted: empty keywords after cleaning raw='\(query)'")
            return []
        }

        var lastError: Error?

        for keyword in keywords {
            switch provider {
            case .bangumi:
                do {
                    let res = try await searchBangumi(keyword: keyword)
                    if !res.isEmpty {
                        AppLogger.info(.metadata, "search hit bangumi keyword='\(keyword)' count=\(res.count) elapsedMs=\(Int(Date().timeIntervalSince(start) * 1000))")
                        return res
                    }
                } catch {
                    lastError = error
                }
            case .mangadex:
                do {
                    let res = try await searchMangaDex(keyword: keyword)
                    if !res.isEmpty {
                        AppLogger.info(.metadata, "search hit mangadex keyword='\(keyword)' count=\(res.count) elapsedMs=\(Int(Date().timeIntervalSince(start) * 1000))")
                        return res
                    }
                } catch {
                    lastError = error
                }
            case .anilist:
                do {
                    let res = try await searchAniList(keyword: keyword)
                    if !res.isEmpty {
                        AppLogger.info(.metadata, "search hit anilist keyword='\(keyword)' count=\(res.count) elapsedMs=\(Int(Date().timeIntervalSince(start) * 1000))")
                        return res
                    }
                } catch {
                    lastError = error
                }
            case .auto:
                do {
                    let bgmResults = try await searchBangumi(keyword: keyword)
                    if !bgmResults.isEmpty {
                        AppLogger.info(.metadata, "search(auto) hit bangumi keyword='\(keyword)' count=\(bgmResults.count) elapsedMs=\(Int(Date().timeIntervalSince(start) * 1000))")
                        return bgmResults
                    }
                } catch {
                    lastError = error
                }
                do {
                    let mdxResults = try await searchMangaDex(keyword: keyword)
                    if !mdxResults.isEmpty {
                        AppLogger.info(.metadata, "search(auto) hit mangadex keyword='\(keyword)' count=\(mdxResults.count) elapsedMs=\(Int(Date().timeIntervalSince(start) * 1000))")
                        return mdxResults
                    }
                } catch {
                    if lastError == nil { lastError = error }
                }
                do {
                    let alResults = try await searchAniList(keyword: keyword)
                    if !alResults.isEmpty {
                        AppLogger.info(.metadata, "search(auto) hit anilist keyword='\(keyword)' count=\(alResults.count) elapsedMs=\(Int(Date().timeIntervalSince(start) * 1000))")
                        return alResults
                    }
                } catch {
                    if lastError == nil { lastError = error }
                }
            }
        }

        let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        if let lastError {
            AppLogger.error(.metadata, "search failed raw='\(query)' provider=\(provider.shortName) elapsedMs=\(elapsedMs)", error: lastError)
            if let urlErr = lastError as? URLError, urlErr.code == .timedOut {
                throw NSError(
                    domain: "MetadataScraper",
                    code: urlErr.errorCode,
                    userInfo: [NSLocalizedDescriptionKey: "连接 Bangumi / AniList 超时，当前移动网络可能受限，请稍后重试或切换网络/代理。"]
                )
            }
            throw lastError
        }
        AppLogger.warning(.metadata, "search returned 0 candidates raw='\(query)' keywords=\(keywords) provider=\(provider.shortName) elapsedMs=\(elapsedMs)")
        return []
    }

    /// 补全单条候选的完整详情（Bangumi 搜索结果不含 infobox 作者，需要调一次 /v0/subjects/{id}）
    public func enrichDetail(for candidate: MetadataCandidate) async -> MetadataCandidate {
        guard candidate.provider == .bangumi else { return candidate }
        guard let url = URL(string: "https://api.bgm.tv/v0/subjects/\(candidate.subjectID)") else {
            return candidate
        }
        let start = Date()
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "GET"
        req.assumesHTTP3Capable = false
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, resp) = try await rateLimiter.data(for: req, using: session)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            guard (200...299).contains(status) else {
                let preview = String(decoding: data.prefix(200), as: UTF8.self)
                AppLogger.warning(.metadata, "enrichDetail HTTP \(status) subject=\(candidate.subjectID) ms=\(ms) body=\(preview)")
                return candidate
            }
            let detailed = try BangumiMetadataParser.parseSubjectDetail(data)
            AppLogger.info(.metadata, "enrichDetail ok subject=\(candidate.subjectID) ms=\(ms) author='\(detailed.author ?? "")' tags=\(detailed.tags.count) hasCover=\(detailed.coverURL != nil)")
            return detailed
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            AppLogger.warning(.metadata, "enrichDetail failed subject=\(candidate.subjectID) ms=\(ms) err=\(error.localizedDescription)")
            return candidate
        }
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
        AppLogger.info(.metadata, "apply start series='\(series.title)' candidate='\(candidate.title)' id=\(candidate.id) replaceCover=\(replaceCover)")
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

        let hasExistingCover = series.hasValidCover
        if (replaceCover || !hasExistingCover),
           let coverURLStr = enriched.coverURL,
           let coverURL = URL(string: coverURLStr) {
            if let savedPath = await downloadAndCacheCover(from: coverURL, storage: storage) {
                series.coverCachePath = savedPath
                AppLogger.info(.metadata, "apply saved cover='\(savedPath)' from=\(coverURLStr)")
            } else {
                AppLogger.warning(.metadata, "apply failed to download/decode cover from=\(coverURLStr)")
            }
        }

        // 若元数据来自 Bangumi / AniList，顺手建立进度追踪关联（不覆盖已有绑定、隐私书架不绑定）
        TrackingSyncService.shared.autoBindFromMetadataCandidate(enriched, to: series, context: context)

        try? context.save()
        AppLogger.info(.metadata, "apply done series='\(series.title)' author='\(series.author)' summaryLen=\(series.summary.count) tags=\(series.tags.count)")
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
        guard series.summary.isEmpty || isDefaultAuthor else {
            AppLogger.debug(.metadata, "autoScrape skip already complete series='\(series.title)'")
            return false
        }

        let candidates: [MetadataCandidate]
        do {
            candidates = try await search(query: series.title, provider: .auto)
        } catch {
            AppLogger.warning(.metadata, "autoScrape search error series='\(series.title)' err=\(error.localizedDescription)")
            return false
        }
        guard let top = candidates.first else {
            AppLogger.info(.metadata, "autoScrape no candidates series='\(series.title)'")
            return false
        }

        let titles = [top.title, top.originalTitle].compactMap { $0 } + top.aliases
        let queryKeywords = MangaTitleCleaner.extractSearchKeywords(from: series.title)
        let matched = queryKeywords.contains { kw in
            MangaTitleCleaner.isHighConfidenceMatch(query: kw, candidateTitles: titles)
        }
        guard matched else {
            AppLogger.info(.metadata, "autoScrape rejected low-confidence series='\(series.title)' keywords=\(queryKeywords) topTitles=\(titles)")
            return false
        }

        await apply(candidate: top, to: series, replaceCover: false, context: context, storage: storage)
        return true
    }

    // MARK: - Provider Requests

    private func searchBangumi(keyword: String) async throws -> [MetadataCandidate] {
        var v0Error: Error?
        var shouldSkipSameHostFallback = false
        if let url = URL(string: "https://api.bgm.tv/v0/search/subjects?limit=8") {
            // 国内直连 Bangumi 若被阻断，5 秒快速超时立刻降级到 MangaDex
            var req = URLRequest(url: url, timeoutInterval: 5)
            req.httpMethod = "POST"
            req.assumesHTTP3Capable = false
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

            // 直接按书籍类型 (type: [1]) 搜索并客户端优先排「漫画」，避免因缺少用户标签漏检
            let payload: [String: Any] = [
                "keyword": keyword,
                "sort": "match",
                "filter": ["type": [1]]
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)

            let v0Start = Date()
            AppLogger.info(.metadata, "bangumi v0 POST start keyword='\(keyword)'")
            do {
                let (data, resp) = try await rateLimiter.data(for: req, using: session)
                let ms = Int(Date().timeIntervalSince(v0Start) * 1000)
                if let http = resp as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) {
                        let results = try BangumiMetadataParser.parseSearchResponse(data)
                        let previewTitles = results.prefix(3).map { "\($0.title)(\($0.subjectID))" }.joined(separator: ", ")
                        AppLogger.info(.metadata, "bangumi v0 HTTP \(http.statusCode) bytes=\(data.count) ms=\(ms) parsed=\(results.count) top=[\(previewTitles)]")
                        if !results.isEmpty { return results }
                    } else {
                        let preview = String(decoding: data.prefix(240), as: UTF8.self)
                        AppLogger.warning(.metadata, "bangumi v0 HTTP \(http.statusCode) ms=\(ms) body=\(preview)")
                        v0Error = NSError(
                            domain: "MetadataScraper",
                            code: http.statusCode,
                            userInfo: [NSLocalizedDescriptionKey: "Bangumi 接口返回 HTTP \(http.statusCode)"]
                        )
                    }
                }
            } catch {
                let ms = Int(Date().timeIntervalSince(v0Start) * 1000)
                let nsErr = error as NSError
                AppLogger.error(.metadata, "bangumi v0 failed keyword='\(keyword)' ms=\(ms) domain=\(nsErr.domain) code=\(nsErr.code)", error: error)
                v0Error = error
                if let urlErr = error as? URLError,
                   urlErr.code == .timedOut || urlErr.code == .cannotConnectToHost || urlErr.code == .notConnectedToInternet {
                    // 网络超时/断连时跳过同域名 Legacy 重试，立刻故障转移
                    shouldSkipSameHostFallback = true
                    AppLogger.info(.metadata, "bangumi legacy skipped due to network error code=\(urlErr.code.rawValue)")
                }
            }
        }

        // 兜底：Bangumi Legacy GET 搜索接口（仅在同域名网络可达但 v0 无结果/非 2xx 时尝试）
        if !shouldSkipSameHostFallback,
           let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let legacyURL = URL(string: "https://api.bgm.tv/search/subject/\(encoded)?type=1&responseGroup=large&max_results=8") {
            let legacyStart = Date()
            var legacyReq = URLRequest(url: legacyURL, timeoutInterval: 12)
            legacyReq.httpMethod = "GET"
            legacyReq.assumesHTTP3Capable = false
            legacyReq.setValue("application/json", forHTTPHeaderField: "Accept")
            legacyReq.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            do {
                let (legacyData, legacyResp) = try await rateLimiter.data(for: legacyReq, using: session)
                let ms = Int(Date().timeIntervalSince(legacyStart) * 1000)
                let status = (legacyResp as? HTTPURLResponse)?.statusCode ?? -1
                if (200...299).contains(status) {
                    let legacyResults = try BangumiMetadataParser.parseLegacySearchResponse(legacyData)
                    AppLogger.info(.metadata, "bangumi legacy HTTP \(status) bytes=\(legacyData.count) ms=\(ms) parsed=\(legacyResults.count)")
                    if !legacyResults.isEmpty { return legacyResults }
                } else {
                    AppLogger.warning(.metadata, "bangumi legacy HTTP \(status) ms=\(ms)")
                }
            } catch {
                let ms = Int(Date().timeIntervalSince(legacyStart) * 1000)
                AppLogger.warning(.metadata, "bangumi legacy failed ms=\(ms) err=\(error.localizedDescription)")
            }
        }

        if let v0Error {
            throw v0Error
        }
        return []
    }

    private func searchMangaDex(keyword: String) async throws -> [MetadataCandidate] {
        var comps = URLComponents(string: "https://api.mangadex.org/manga")
        comps?.queryItems = [
            URLQueryItem(name: "title", value: keyword),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "includes[]", value: "author"),
            URLQueryItem(name: "includes[]", value: "artist"),
            URLQueryItem(name: "includes[]", value: "cover_art")
        ]
        guard let url = comps?.url else { return [] }
        let start = Date()
        AppLogger.info(.metadata, "mangadex GET start keyword='\(keyword)'")

        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "GET"
        req.assumesHTTP3Capable = false
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await rateLimiter.data(for: req, using: session)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200...299).contains(status) else {
                let preview = String(decoding: data.prefix(240), as: UTF8.self)
                AppLogger.warning(.metadata, "mangadex HTTP \(status) ms=\(ms) body=\(preview)")
                return []
            }
            let results = try MangaDexMetadataParser.parseSearchResponse(data)
            let previewTitles = results.prefix(3).map { $0.title }.joined(separator: ", ")
            AppLogger.info(.metadata, "mangadex HTTP \(status) bytes=\(data.count) ms=\(ms) parsed=\(results.count) top=[\(previewTitles)]")
            return results
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let nsErr = error as NSError
            AppLogger.error(.metadata, "mangadex failed keyword='\(keyword)' ms=\(ms) domain=\(nsErr.domain) code=\(nsErr.code)", error: error)
            throw error
        }
    }

    private func searchAniList(keyword: String) async throws -> [MetadataCandidate] {
        guard let url = URL(string: "https://graphql.anilist.co") else { return [] }
        let start = Date()
        AppLogger.info(.metadata, "anilist POST start keyword='\(keyword)'")
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.assumesHTTP3Capable = false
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

        do {
            let (data, resp) = try await rateLimiter.data(for: req, using: session)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200...299).contains(status) else {
                let preview = String(decoding: data.prefix(240), as: UTF8.self)
                AppLogger.warning(.metadata, "anilist HTTP \(status) ms=\(ms) body=\(preview)")
                return []
            }
            let results = try AniListMetadataParser.parseGraphQLResponse(data)
            AppLogger.info(.metadata, "anilist HTTP \(status) bytes=\(data.count) ms=\(ms) parsed=\(results.count)")
            return results
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let nsErr = error as NSError
            AppLogger.error(.metadata, "anilist failed keyword='\(keyword)' ms=\(ms) domain=\(nsErr.domain) code=\(nsErr.code)", error: error)
            throw error
        }
    }

    private func downloadAndCacheCover(from url: URL, storage: StorageManager) async -> String? {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.assumesHTTP3Capable = false
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await rateLimiter.data(for: req, using: session),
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
        return fileURL.lastPathComponent
    }
}

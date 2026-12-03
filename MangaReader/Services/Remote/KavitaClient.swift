import Foundation

// MARK: - Credential & Normalization

public struct KavitaCredential: Codable, Sendable, Equatable {
    public let serverURL: String
    public let apiKey: String?
    public let jwtToken: String
    public let refreshToken: String?
    public let username: String?

    public init(
        serverURL: String,
        apiKey: String? = nil,
        jwtToken: String,
        refreshToken: String? = nil,
        username: String? = nil
    ) {
        self.serverURL = KavitaAddressNormalizer.normalize(serverURL)
        self.apiKey = apiKey
        self.jwtToken = jwtToken
        self.refreshToken = refreshToken
        self.username = username
    }

    public func toJSONString() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let str = String(data: data, encoding: .utf8) else {
            throw KavitaError.invalidResponse("凭证序列化失败")
        }
        return str
    }

    public static func fromJSONString(_ raw: String) throws -> KavitaCredential {
        guard let data = raw.data(using: .utf8) else {
            throw KavitaError.invalidResponse("凭证格式无效")
        }
        return try JSONDecoder().decode(KavitaCredential.self, from: data)
    }
}

public enum KavitaAddressNormalizer {
    /// 自动规范化 Kavita 服务器地址（支持纯 IP:端口，自动补全 http:// 并去除末尾 /）
    public static func normalize(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }
}

// MARK: - Virtual URI Codec (kavita://)

public enum KavitaRoute: Sendable, Equatable {
    case libraries(sourceID: UUID)
    case library(sourceID: UUID, libraryId: Int)
    case series(sourceID: UUID, libraryId: Int, seriesId: Int)
    case chapter(sourceID: UUID, libraryId: Int, seriesId: Int, volumeId: Int, chapterId: Int, pages: Int)

    public var sourceID: UUID {
        switch self {
        case .libraries(let id),
             .library(let id, _),
             .series(let id, _, _),
             .chapter(let id, _, _, _, _, _):
            return id
        }
    }
}

public enum KavitaURLCodec {
    public static let scheme = "kavita"

    public static func makeURL(_ route: KavitaRoute) -> String {
        switch route {
        case .libraries(let sourceID):
            return "\(scheme)://\(sourceID.uuidString)/libraries"
        case .library(let sourceID, let libraryId):
            return "\(scheme)://\(sourceID.uuidString)/library/\(libraryId)"
        case .series(let sourceID, let libraryId, let seriesId):
            return "\(scheme)://\(sourceID.uuidString)/library/\(libraryId)/series/\(seriesId)"
        case .chapter(let sourceID, let libraryId, let seriesId, let volumeId, let chapterId, let pages):
            return "\(scheme)://\(sourceID.uuidString)/library/\(libraryId)/series/\(seriesId)/volume/\(volumeId)/chapter/\(chapterId)?pages=\(max(0, pages))"
        }
    }

    public static func parse(_ urlString: String) -> KavitaRoute? {
        guard let comps = URLComponents(string: urlString),
              comps.scheme?.lowercased() == scheme,
              let host = comps.host,
              let sourceID = UUID(uuidString: host) else {
            return nil
        }

        let parts = comps.path.split(separator: "/").map(String.init)
        guard !parts.isEmpty else {
            return .libraries(sourceID: sourceID)
        }

        if parts.count == 1 && parts[0] == "libraries" {
            return .libraries(sourceID: sourceID)
        }
        if parts.count == 2 && parts[0] == "library", let libId = Int(parts[1]) {
            return .library(sourceID: sourceID, libraryId: libId)
        }
        if parts.count == 4 && parts[0] == "library" && parts[2] == "series",
           let libId = Int(parts[1]), let serId = Int(parts[3]) {
            return .series(sourceID: sourceID, libraryId: libId, seriesId: serId)
        }
        if parts.count == 8 && parts[0] == "library" && parts[2] == "series" && parts[4] == "volume" && parts[6] == "chapter",
           let libId = Int(parts[1]),
           let serId = Int(parts[3]),
           let volId = Int(parts[5]),
           let chId = Int(parts[7]) {
            let pages = comps.queryItems?.first(where: { $0.name == "pages" }).flatMap { Int($0.value ?? "") } ?? 0
            return .chapter(sourceID: sourceID, libraryId: libId, seriesId: serId, volumeId: volId, chapterId: chId, pages: pages)
        }
        return nil
    }
}

// MARK: - Progress Page Mapping

public enum KavitaProgressMapper {
    /// 本地 1-based 页码 -> Kavita 服务端 pageNum（进行中为 0-based，读完为 totalPages）
    public static func toKavitaPageNum(localPage: Int, totalPages: Int) -> Int {
        guard totalPages > 0 else { return max(0, localPage - 1) }
        if localPage >= totalPages {
            return totalPages
        }
        return max(0, localPage - 1)
    }

    /// Kavita 服务端 pageNum -> 本地 1-based 页码
    public static func toLocalPage(kavitaPageNum: Int, totalPages: Int) -> Int {
        guard totalPages > 0 else { return 1 }
        if kavitaPageNum <= 0 { return 1 }
        if kavitaPageNum >= totalPages { return totalPages }
        return min(max(1, kavitaPageNum + 1), totalPages)
    }
}

// MARK: - DTOs

public struct KavitaLibraryDTO: Codable, Sendable, Equatable {
    public let id: Int
    public let name: String
    public let type: Int?
}

public struct KavitaSeriesDTO: Codable, Sendable, Equatable {
    public let id: Int
    public let name: String
    public let sortName: String?
    public let libraryId: Int
    public let pages: Int?
    public let pagesRead: Int?
    public let format: Int?
}

public struct KavitaPersonDTO: Codable, Sendable, Equatable {
    public let id: Int?
    public let name: String?
}

public struct KavitaTagDTO: Codable, Sendable, Equatable {
    public let id: Int?
    public let title: String?
    public let name: String?

    public var displayText: String? {
        let raw = (title ?? name)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }
}

public struct KavitaSeriesMetadataDTO: Codable, Sendable, Equatable {
    public let summary: String?
    public let writers: [KavitaPersonDTO]?
    public let coverArtists: [KavitaPersonDTO]?
    public let publishers: [KavitaPersonDTO]?
    public let pencillers: [KavitaPersonDTO]?
    public let inkers: [KavitaPersonDTO]?
    public let colorists: [KavitaPersonDTO]?
    public let translators: [KavitaPersonDTO]?
    public let genres: [KavitaTagDTO]?
    public let tags: [KavitaTagDTO]?
    public let publicationStatus: Int?
    public let releaseYear: Int?
    public let language: String?

    public var resolvedAuthor: String? {
        let candidates: [[KavitaPersonDTO]?] = [
            writers, pencillers, coverArtists, inkers, publishers, translators
        ]
        for group in candidates {
            let names = (group ?? [])
                .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !names.isEmpty {
                return Array(NSOrderedSet(array: names)).compactMap { $0 as? String }.joined(separator: " / ")
            }
        }
        return nil
    }

    public var cleanedSummary: String {
        guard let raw = summary else { return "" }
        let stripped = raw
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped
    }

    public var resolvedTags: [String] {
        var result: [String] = []
        for item in (genres ?? []) + (tags ?? []) {
            if let text = item.displayText, !result.contains(text) {
                result.append(text)
            }
        }
        if let year = releaseYear, year > 0 {
            let yearTag = "\(year)年"
            if !result.contains(yearTag) { result.append(yearTag) }
        }
        return result
    }

    /// Kavita PublicationStatus: 0=Ongoing, 1=Hiatus, 2=Completed, 3=Cancelled, 4=Ended
    public var isOngoingStatus: Bool? {
        guard let status = publicationStatus else { return nil }
        switch status {
        case 0, 1: return true
        case 2, 3, 4: return false
        default: return nil
        }
    }
}

public struct KavitaChapterDTO: Codable, Sendable, Equatable {
    public let id: Int
    public let range: String?
    public let number: String?
    public let minNumber: Double?
    public let sortOrder: Double?
    public let title: String?
    public let titleName: String?
    public let summary: String?
    public let pages: Int?
    public let pagesRead: Int?
    public let volumeId: Int?
    public let isSpecial: Bool?

    /// 过滤 Kavita 哨兵值（-100000 = Default/LooseLeaf, 100000 = Special）
    public static func isValidOrderNumber(_ value: Double?) -> Bool {
        guard let value else { return false }
        return abs(value) < 99_999
    }

    public var validChapterNumber: Double? {
        if let n = minNumber, Self.isValidOrderNumber(n) { return n }
        if let raw = number, let parsed = Double(raw), Self.isValidOrderNumber(parsed) { return parsed }
        if let s = sortOrder, Self.isValidOrderNumber(s) { return s }
        return nil
    }

    public var displayTitle: String {
        if let titleName, !titleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return titleName
        }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        if let range, !range.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           Double(range).map({ Self.isValidOrderNumber($0) }) ?? true {
            return range
        }
        if let number, !number.isEmpty,
           Double(number).map({ Self.isValidOrderNumber($0) }) ?? true {
            return "第 \(number) 话"
        }
        return "章节 #\(id)"
    }
}

public struct KavitaVolumeDTO: Codable, Sendable, Equatable {
    public let id: Int
    public let name: String?
    public let number: Double?
    public let minNumber: Double?
    public let pages: Int?
    public let pagesRead: Int?
    public let chapters: [KavitaChapterDTO]?

    public var validVolumeNumber: Double? {
        if let m = minNumber, KavitaChapterDTO.isValidOrderNumber(m) { return m }
        if let n = number, KavitaChapterDTO.isValidOrderNumber(n) { return n }
        return nil
    }

    public var sortRank: (Int, Double, String) {
        let raw = minNumber ?? number ?? 0
        if raw >= 99_999 {
            return (2, raw, name ?? "")      // Special 排在最后
        } else if raw <= -99_999 {
            return (1, 0, name ?? "")        // Loose-leaf 散话排在正卷之后、番外之前
        } else {
            return (0, raw, name ?? "")      // 正卷按卷号升序
        }
    }

    public var sortedChapters: [KavitaChapterDTO] {
        (chapters ?? []).sorted { lhs, rhs in
            let lSpecial = lhs.isSpecial ?? false
            let rSpecial = rhs.isSpecial ?? false
            if lSpecial != rSpecial { return !lSpecial && rSpecial }
            let lNum = lhs.sortOrder ?? lhs.validChapterNumber
            let rNum = rhs.sortOrder ?? rhs.validChapterNumber
            if let l = lNum, let r = rNum, l != r {
                return l < r
            }
            return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
        }
    }
}

public struct KavitaProgressDTO: Codable, Sendable, Equatable {
    public let libraryId: Int
    public let seriesId: Int
    public let volumeId: Int
    public let chapterId: Int
    public let pageNum: Int

    public init(libraryId: Int, seriesId: Int, volumeId: Int, chapterId: Int, pageNum: Int) {
        self.libraryId = libraryId
        self.seriesId = seriesId
        self.volumeId = volumeId
        self.chapterId = chapterId
        self.pageNum = pageNum
    }
}

public struct KavitaGetProgressDTO: Codable, Sendable, Equatable {
    public let pageNum: Int?
}

private struct KavitaAuthResponseDTO: Codable {
    let token: String?
    let refreshToken: String?
    let username: String?
    let apiKey: String?
}

// MARK: - Errors

public enum KavitaError: Error, LocalizedError {
    case invalidServerURL(String)
    case missingCredential
    case unauthorized
    case httpError(Int, String?)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL(let raw):
            return "无效的 Kavita 服务器地址：\(raw)"
        case .missingCredential:
            return "未找到 Kavita 登录凭证，请重新登录"
        case .unauthorized:
            return "Kavita 认证失败或 Token 已过期，请检查 API Key / 账号密码"
        case .httpError(let code, let detail):
            if let detail, !detail.isEmpty {
                return "Kavita 服务器错误 (HTTP \(code))：\(detail)"
            }
            return "Kavita 服务器错误 (HTTP \(code))"
        case .invalidResponse(let msg):
            return "Kavita 响应解析失败：\(msg)"
        }
    }
}

// MARK: - Kavita Native REST API Client

public final class KavitaClient: @unchecked Sendable {
    public static let shared = KavitaClient()

    private let session: URLSession
    private let keychain: KeychainService

    public init(session: URLSession = .shared, keychain: KeychainService = .shared) {
        self.session = session
        self.keychain = keychain
    }

    // MARK: Credential Persistence

    public func saveCredential(_ credential: KavitaCredential, forSourceID sourceID: UUID) throws {
        let json = try credential.toJSONString()
        try keychain.saveSecret(json, forAccount: sourceID.uuidString)
    }

    public func loadCredential(forSourceID sourceID: UUID) -> KavitaCredential? {
        guard let raw = keychain.loadSecret(forAccount: sourceID.uuidString) else { return nil }
        return try? KavitaCredential.fromJSONString(raw)
    }

    // MARK: Authentication

    /// 使用 Kavita API Key 换取 JWT（推荐）
    public func authenticateWithAPIKey(serverURL: String, apiKey: String) async throws -> KavitaCredential {
        let base = KavitaAddressNormalizer.normalize(serverURL)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, var comps = URLComponents(string: "\(base)/api/Plugin/authenticate") else {
            throw KavitaError.invalidServerURL(serverURL)
        }
        comps.queryItems = [
            URLQueryItem(name: "apiKey", value: trimmedKey),
            URLQueryItem(name: "pluginName", value: "MangaReader")
        ]
        guard let url = comps.url else {
            throw KavitaError.invalidServerURL(serverURL)
        }

        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw KavitaError.invalidResponse("无有效 HTTP 响应")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw KavitaError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)
            throw KavitaError.httpError(http.statusCode, body)
        }

        let dto = try JSONDecoder().decode(KavitaAuthResponseDTO.self, from: data)
        guard let token = dto.token, !token.isEmpty else {
            throw KavitaError.invalidResponse("服务端未返回 JWT Token")
        }
        return KavitaCredential(
            serverURL: base,
            apiKey: trimmedKey,
            jwtToken: token,
            refreshToken: dto.refreshToken,
            username: dto.username
        )
    }

    /// 使用 Kavita 账号密码登录换取 JWT
    public func loginWithPassword(serverURL: String, username: String, password: String) async throws -> KavitaCredential {
        let base = KavitaAddressNormalizer.normalize(serverURL)
        guard !base.isEmpty, let url = URL(string: "\(base)/api/Account/login") else {
            throw KavitaError.invalidServerURL(serverURL)
        }

        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let payload: [String: String] = [
            "username": username.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw KavitaError.invalidResponse("无有效 HTTP 响应")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw KavitaError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)
            throw KavitaError.httpError(http.statusCode, body)
        }

        let dto = try JSONDecoder().decode(KavitaAuthResponseDTO.self, from: data)
        guard let token = dto.token, !token.isEmpty else {
            throw KavitaError.invalidResponse("服务端未返回 JWT Token")
        }
        return KavitaCredential(
            serverURL: base,
            apiKey: dto.apiKey,
            jwtToken: token,
            refreshToken: dto.refreshToken,
            username: dto.username ?? username
        )
    }

    /// 401 时自动刷新 JWT 并回写 Keychain
    @discardableResult
    public func refreshToken(forSourceID sourceID: UUID) async throws -> KavitaCredential {
        guard let current = loadCredential(forSourceID: sourceID) else {
            throw KavitaError.missingCredential
        }

        if let apiKey = current.apiKey, !apiKey.isEmpty {
            let fresh = try await authenticateWithAPIKey(serverURL: current.serverURL, apiKey: apiKey)
            try? saveCredential(fresh, forSourceID: sourceID)
            return fresh
        }

        if let refreshToken = current.refreshToken, !refreshToken.isEmpty,
           let url = URL(string: "\(current.serverURL)/api/Account/refresh-token") {
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let body = ["token": current.jwtToken, "refreshToken": refreshToken]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let dto = try? JSONDecoder().decode(KavitaAuthResponseDTO.self, from: data),
               let newToken = dto.token, !newToken.isEmpty {
                let updated = KavitaCredential(
                    serverURL: current.serverURL,
                    apiKey: dto.apiKey ?? current.apiKey,
                    jwtToken: newToken,
                    refreshToken: dto.refreshToken ?? refreshToken,
                    username: dto.username ?? current.username
                )
                try? saveCredential(updated, forSourceID: sourceID)
                return updated
            }
        }

        throw KavitaError.unauthorized
    }

    // MARK: Connectivity Test

    public func testConnection(credential: KavitaCredential) async -> ConnectivityResult {
        let start = Date()
        do {
            let libs = try await fetchLibraries(credential: credential)
            let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
            _ = libs
            return .online(latencyMs: ms)
        } catch KavitaError.unauthorized {
            let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
            return .authRequired(latencyMs: ms)
        } catch {
            return .offline(reason: error.localizedDescription)
        }
    }

    // MARK: Core REST APIs

    public func fetchLibraries(sourceID: UUID) async throws -> [KavitaLibraryDTO] {
        let data = try await authenticatedData(sourceID: sourceID, path: "/api/Library/libraries", method: "GET")
        return try JSONDecoder().decode([KavitaLibraryDTO].self, from: data)
    }

    private func fetchLibraries(credential: KavitaCredential) async throws -> [KavitaLibraryDTO] {
        let data = try await rawData(credential: credential, path: "/api/Library/libraries", method: "GET")
        return try JSONDecoder().decode([KavitaLibraryDTO].self, from: data)
    }

    public func fetchSeries(sourceID: UUID, libraryId: Int) async throws -> [KavitaSeriesDTO] {
        var allSeries: [KavitaSeriesDTO] = []
        var page = 1
        let pageSize = 200
        let emptyBody = Data("{}".utf8)

        while page <= 20 {
            let path = "/api/Series/all-v2?pageNumber=\(page)&pageSize=\(pageSize)"
            let data = try await authenticatedData(sourceID: sourceID, path: path, method: "POST", body: emptyBody)
            let batch = try JSONDecoder().decode([KavitaSeriesDTO].self, from: data)
            allSeries.append(contentsOf: batch.filter { $0.libraryId == libraryId })
            if batch.count < pageSize {
                break
            }
            page += 1
        }

        return allSeries.sorted {
            ($0.sortName ?? $0.name).localizedStandardCompare($1.sortName ?? $1.name) == .orderedAscending
        }
    }

    public func fetchSeriesDetail(sourceID: UUID, seriesId: Int) async throws -> KavitaSeriesDTO {
        let data = try await authenticatedData(sourceID: sourceID, path: "/api/Series/\(seriesId)", method: "GET")
        return try JSONDecoder().decode(KavitaSeriesDTO.self, from: data)
    }

    public func fetchSeriesMetadata(sourceID: UUID, seriesId: Int) async throws -> KavitaSeriesMetadataDTO {
        let data = try await authenticatedData(sourceID: sourceID, path: "/api/Series/metadata?seriesId=\(seriesId)", method: "GET")
        return try JSONDecoder().decode(KavitaSeriesMetadataDTO.self, from: data)
    }

    public func fetchVolumes(sourceID: UUID, seriesId: Int) async throws -> [KavitaVolumeDTO] {
        let data = try await authenticatedData(sourceID: sourceID, path: "/api/Series/volumes?seriesId=\(seriesId)", method: "GET")
        let volumes = try JSONDecoder().decode([KavitaVolumeDTO].self, from: data)
        return volumes.sorted { lhs, rhs in
            let lr = lhs.sortRank
            let rr = rhs.sortRank
            if lr.0 != rr.0 { return lr.0 < rr.0 }
            if lr.1 != rr.1 { return lr.1 < rr.1 }
            return lr.2.localizedStandardCompare(rr.2) == .orderedAscending
        }
    }

    public func fetchSeriesCoverData(sourceID: UUID, seriesId: Int) async throws -> Data {
        let cred = try requireCredential(sourceID: sourceID)
        var query = "seriesId=\(seriesId)"
        if let apiKey = cred.apiKey, !apiKey.isEmpty,
           let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            query += "&apiKey=\(encodedKey)"
        }
        return try await authenticatedData(sourceID: sourceID, path: "/api/Image/series-cover?\(query)", method: "GET")
    }

    public func fetchPageImageData(sourceID: UUID, chapterId: Int, pageIndex: Int) async throws -> Data {
        let cred = try requireCredential(sourceID: sourceID)
        var query = "chapterId=\(chapterId)&page=\(max(0, pageIndex))&extractPdf=true"
        if let apiKey = cred.apiKey, !apiKey.isEmpty,
           let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            query += "&apiKey=\(encodedKey)"
        }
        return try await authenticatedData(sourceID: sourceID, path: "/api/Reader/image?\(query)", method: "GET")
    }

    public func fetchProgress(sourceID: UUID, chapterId: Int) async throws -> Int {
        let data = try await authenticatedData(sourceID: sourceID, path: "/api/Reader/get-progress?chapterId=\(chapterId)", method: "GET")
        let dto = try JSONDecoder().decode(KavitaGetProgressDTO.self, from: data)
        return dto.pageNum ?? 0
    }

    public func saveProgress(sourceID: UUID, progress: KavitaProgressDTO) async throws {
        let body = try JSONEncoder().encode(progress)
        _ = try await authenticatedData(sourceID: sourceID, path: "/api/Reader/progress", method: "POST", body: body)
    }

    public func downloadChapter(
        sourceID: UUID,
        chapterId: Int,
        to destinationURL: URL
    ) async throws {
        var cred = try requireCredential(sourceID: sourceID)
        for attempt in 0..<2 {
            var path = "/api/Download/chapter?chapterId=\(chapterId)"
            if let apiKey = cred.apiKey, !apiKey.isEmpty,
               let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                path += "&apiKey=\(encodedKey)"
            }
            guard let url = URL(string: "\(cred.serverURL)\(path)") else {
                throw KavitaError.invalidServerURL(cred.serverURL)
            }
            var req = URLRequest(url: url, timeoutInterval: 120)
            req.httpMethod = "GET"
            req.setValue("Bearer \(cred.jwtToken)", forHTTPHeaderField: "Authorization")
            if let apiKey = cred.apiKey, !apiKey.isEmpty {
                req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }

            let (tempURL, response) = try await session.download(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw KavitaError.invalidResponse("无有效下载响应")
            }
            if (http.statusCode == 401 || http.statusCode == 403), attempt == 0 {
                cred = try await refreshToken(forSourceID: sourceID)
                continue
            }
            guard (200...299).contains(http.statusCode) else {
                throw KavitaError.httpError(http.statusCode, nil)
            }

            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: tempURL, to: destinationURL)
            return
        }
        throw KavitaError.unauthorized
    }

    // MARK: Directory Browser Adapter

    public func listDirectory(urlString: String) async throws -> [RemoteDirectoryItem] {
        guard let route = KavitaURLCodec.parse(urlString) else {
            throw KavitaError.invalidServerURL(urlString)
        }

        switch route {
        case .libraries(let sourceID):
            let libs = try await fetchLibraries(sourceID: sourceID)
            return libs.map { lib in
                RemoteDirectoryItem(
                    href: KavitaURLCodec.makeURL(.library(sourceID: sourceID, libraryId: lib.id)),
                    name: lib.name,
                    isDirectory: true,
                    contentLength: 0
                )
            }

        case .library(let sourceID, let libraryId):
            let seriesList = try await fetchSeries(sourceID: sourceID, libraryId: libraryId)
            return seriesList.map { series in
                RemoteDirectoryItem(
                    href: KavitaURLCodec.makeURL(.series(sourceID: sourceID, libraryId: libraryId, seriesId: series.id)),
                    name: series.name,
                    isDirectory: true,
                    contentLength: 0
                )
            }

        case .series(let sourceID, let libraryId, let seriesId):
            let volumes = try await fetchVolumes(sourceID: sourceID, seriesId: seriesId)
            var items: [RemoteDirectoryItem] = []
            for volume in volumes {
                let chapters = volume.sortedChapters
                for chapter in chapters {
                    let pages = chapter.pages ?? volume.pages ?? 0
                    let name: String
                    if chapters.count == 1,
                       let volName = volume.name,
                       !volName.isEmpty,
                       volName != "0",
                       volume.validVolumeNumber != nil {
                        name = "\(volName) (\(pages)页)"
                    } else {
                        name = "\(chapter.displayTitle) (\(pages)页)"
                    }
                    let href = KavitaURLCodec.makeURL(
                        .chapter(
                            sourceID: sourceID,
                            libraryId: libraryId,
                            seriesId: seriesId,
                            volumeId: volume.id,
                            chapterId: chapter.id,
                            pages: pages
                        )
                    )
                    items.append(
                        RemoteDirectoryItem(
                            href: href,
                            name: name,
                            isDirectory: false,
                            contentLength: Int64(pages)
                        )
                    )
                }
            }
            return items

        case .chapter:
            return []
        }
    }

    // MARK: Internal HTTP Helpers

    private func requireCredential(sourceID: UUID) throws -> KavitaCredential {
        guard let cred = loadCredential(forSourceID: sourceID) else {
            throw KavitaError.missingCredential
        }
        return cred
    }

    private func authenticatedData(
        sourceID: UUID,
        path: String,
        method: String,
        body: Data? = nil
    ) async throws -> Data {
        var cred = try requireCredential(sourceID: sourceID)
        do {
            return try await rawData(credential: cred, path: path, method: method, body: body)
        } catch KavitaError.unauthorized {
            cred = try await refreshToken(forSourceID: sourceID)
            return try await rawData(credential: cred, path: path, method: method, body: body)
        }
    }

    private func rawData(
        credential: KavitaCredential,
        path: String,
        method: String,
        body: Data? = nil
    ) async throws -> Data {
        guard let url = URL(string: "\(credential.serverURL)\(path)") else {
            throw KavitaError.invalidServerURL(credential.serverURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(credential.jwtToken)", forHTTPHeaderField: "Authorization")
        if let apiKey = credential.apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw KavitaError.invalidResponse("无有效 HTTP 响应")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw KavitaError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8)
            throw KavitaError.httpError(http.statusCode, msg)
        }
        return data
    }
}

// MARK: - Page-by-Page Stream Reader

public final class KavitaPageStreamReader: Sendable {
    public let sourceID: UUID
    public let libraryId: Int
    public let seriesId: Int
    public let volumeId: Int
    public let chapterId: Int
    public let pageCount: Int

    public init(
        sourceID: UUID,
        libraryId: Int,
        seriesId: Int,
        volumeId: Int,
        chapterId: Int,
        pageCount: Int
    ) {
        self.sourceID = sourceID
        self.libraryId = libraryId
        self.seriesId = seriesId
        self.volumeId = volumeId
        self.chapterId = chapterId
        self.pageCount = max(1, pageCount)
    }

    public func readImageData(at pageIndex: Int) async throws -> Data {
        try await KavitaClient.shared.fetchPageImageData(
            sourceID: sourceID,
            chapterId: chapterId,
            pageIndex: pageIndex
        )
    }
}

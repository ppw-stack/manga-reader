import Foundation

public struct OPDSEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let author: String?
    public let summary: String?
    public let thumbnailURL: String?
    public let subsectionURL: String?
    public let acquisitionURL: String?
    public let pageStreamTemplateURL: String?
    public let pageCount: Int?

    public init(
        id: String,
        title: String,
        author: String? = nil,
        summary: String? = nil,
        thumbnailURL: String? = nil,
        subsectionURL: String? = nil,
        acquisitionURL: String? = nil,
        pageStreamTemplateURL: String? = nil,
        pageCount: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.summary = summary
        self.thumbnailURL = thumbnailURL
        self.subsectionURL = subsectionURL
        self.acquisitionURL = acquisitionURL
        self.pageStreamTemplateURL = pageStreamTemplateURL
        self.pageCount = pageCount
    }

    public var supportsPageStreaming: Bool {
        pageStreamTemplateURL != nil
    }

    /// 将 OPDS-PSE 模板中的 {pageNumber} 替换为实际页码（0-based）
    public func resolvePageStreamURL(pageIndex: Int, baseURL: URL? = nil) -> URL? {
        guard let template = pageStreamTemplateURL else { return nil }
        let replaced = template.replacingOccurrences(of: "{pageNumber}", with: "\(max(0, pageIndex))")
        if let baseURL {
            return URL(string: replaced, relativeTo: baseURL)?.absoluteURL
        }
        return URL(string: replaced)
    }
}

public struct OPDSFeed: Sendable, Equatable {
    public let title: String
    public let entries: [OPDSEntry]
}

public enum OPDSError: Error, LocalizedError {
    case httpError(Int)
    case xmlParseFailed

    public var errorDescription: String? {
        switch self {
        case .httpError(let code): return "OPDS / Komga 服务器错误 (HTTP \(code))"
        case .xmlParseFailed: return "OPDS Atom XML 解析失败"
        }
    }
}

/// Komga / Kavita OPDS & OPDS-PSE 流式阅读客户端 (SPEC §2.1 & §8.1)
public final class OPDSClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchFeed(
        url: URL,
        username: String? = nil,
        password: String? = nil
    ) async throws -> OPDSFeed {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/atom+xml, application/xml", forHTTPHeaderField: "Accept")
        if let username, let password {
            request.setValue(WebDAVClient.makeBasicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw OPDSError.httpError(http.statusCode)
        }
        return try Self.parseFeed(data: data)
    }

    public static func parseFeed(data: Data) throws -> OPDSFeed {
        let delegate = OPDSXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw OPDSError.xmlParseFailed
        }
        return OPDSFeed(title: delegate.feedTitle, entries: delegate.entries)
    }
}

private final class OPDSXMLDelegate: NSObject, XMLParserDelegate {
    var feedTitle = ""
    var entries: [OPDSEntry] = []

    private var inEntry = false
    private var inAuthor = false
    private var currentText = ""

    private var entryID = ""
    private var entryTitle = ""
    private var entryAuthor: String?
    private var entrySummary: String?
    private var thumbnailURL: String?
    private var subsectionURL: String?
    private var acquisitionURL: String?
    private var pageStreamURL: String?
    private var pageCount: Int?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentText = ""
        switch elementName {
        case "entry":
            inEntry = true
            entryID = ""
            entryTitle = ""
            entryAuthor = nil
            entrySummary = nil
            thumbnailURL = nil
            subsectionURL = nil
            acquisitionURL = nil
            pageStreamURL = nil
            pageCount = nil
        case "author":
            if inEntry { inAuthor = true }
        case "link":
            guard inEntry, let href = attributeDict["href"] else { return }
            let rel = attributeDict["rel"] ?? ""
            let type = attributeDict["type"] ?? ""

            if rel.contains("opds-pse/stream") {
                pageStreamURL = href
                if let countStr = attributeDict["pse:count"] ?? attributeDict["count"], let count = Int(countStr) {
                    pageCount = count
                }
            } else if rel.contains("opds-spec.org/image/thumbnail") || rel.contains("opds-spec.org/image") {
                if thumbnailURL == nil { thumbnailURL = href }
            } else if rel.contains("opds-spec.org/acquisition") {
                acquisitionURL = href
            } else if rel == "subsection" || type.contains("application/atom+xml") {
                subsectionURL = href
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inEntry {
            if elementName == "title", feedTitle.isEmpty {
                feedTitle = trimmed
            }
            return
        }

        switch elementName {
        case "id":
            entryID = trimmed
        case "title":
            entryTitle = trimmed
        case "name":
            if inAuthor { entryAuthor = trimmed }
        case "author":
            inAuthor = false
        case "summary", "content":
            if entrySummary == nil && !trimmed.isEmpty {
                entrySummary = trimmed
            }
        case "entry":
            entries.append(
                OPDSEntry(
                    id: entryID.isEmpty ? UUID().uuidString : entryID,
                    title: entryTitle,
                    author: entryAuthor,
                    summary: entrySummary,
                    thumbnailURL: thumbnailURL,
                    subsectionURL: subsectionURL,
                    acquisitionURL: acquisitionURL,
                    pageStreamTemplateURL: pageStreamURL,
                    pageCount: pageCount
                )
            )
            inEntry = false
        default:
            break
        }
    }
}

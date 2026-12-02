import Foundation

public struct RemoteDirectoryItem: Sendable, Equatable, Identifiable {
    public var id: String { href }
    public let href: String
    public let name: String
    public let isDirectory: Bool
    public let contentLength: Int64
    public let fileFormat: String

    public init(
        href: String,
        name: String,
        isDirectory: Bool,
        contentLength: Int64
    ) {
        self.href = href
        self.name = name
        self.isDirectory = isDirectory
        self.contentLength = contentLength
        if isDirectory {
            self.fileFormat = "DIR"
        } else {
            let ext = (name as NSString).pathExtension.uppercased()
            self.fileFormat = ext.isEmpty ? "FILE" : ext
        }
    }

    public var isStreamable: Bool {
        if isDirectory { return true }
        return ["CBZ", "ZIP", "PDF"].contains(fileFormat)
    }
}

public enum WebDAVError: Error, LocalizedError {
    case invalidURL
    case httpError(Int)
    case xmlParseFailed

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "无效的 WebDAV 地址"
        case .httpError(let code): return "WebDAV 服务器返回错误 (HTTP \(code))"
        case .xmlParseFailed: return "WebDAV PROPFIND 响应解析失败"
        }
    }
}

/// WebDAV 客户端（支持 PROPFIND 目录浏览 + HTTP Range 分块直读 CBZ）
public final class WebDAVClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public static func makeBasicAuthHeader(username: String, password: String) -> String {
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        return "Basic \(token)"
    }

    public func makePropfindRequest(
        url: URL,
        username: String? = nil,
        password: String? = nil,
        depth: Int = 1
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("\(depth)", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let username, let password {
            request.setValue(Self.makeBasicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")
        }
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:propfind xmlns:D="DAV:">
          <D:prop>
            <D:displayname/>
            <D:getcontentlength/>
            <D:resourcetype/>
          </D:prop>
        </D:propfind>
        """
        request.httpBody = Data(body.utf8)
        return request
    }

    /// 构造 HTTP Range 请求，支持远端 CBZ Central Directory 局部字节流直读
    public func makeRangeRequest(
        url: URL,
        range: ClosedRange<Int64>,
        username: String? = nil,
        password: String? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        if let username, let password {
            request.setValue(Self.makeBasicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    public func listDirectory(
        url: URL,
        username: String? = nil,
        password: String? = nil
    ) async throws -> [RemoteDirectoryItem] {
        let request = makePropfindRequest(url: url, username: username, password: password)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WebDAVError.httpError(http.statusCode)
        }
        return try Self.parsePropfindResponse(data: data, requestPath: url.path)
    }

    public func fetchByteRange(
        url: URL,
        range: ClosedRange<Int64>,
        username: String? = nil,
        password: String? = nil
    ) async throws -> Data {
        let request = makeRangeRequest(url: url, range: range, username: username, password: password)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WebDAVError.httpError(http.statusCode)
        }
        return data
    }

    public static func parsePropfindResponse(data: Data, requestPath: String = "/") throws -> [RemoteDirectoryItem] {
        let delegate = PropfindXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw WebDAVError.xmlParseFailed
        }
        let normalizedSelf = requestPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return delegate.items
            .filter { item in
                let normalizedItem = item.href.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return normalizedItem != normalizedSelf && !ArchiveEntryFilter.isJunkPath(item.name)
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }
}

private final class PropfindXMLDelegate: NSObject, XMLParserDelegate {
    var items: [RemoteDirectoryItem] = []

    private var inResponse = false
    private var currentElement = ""
    private var currentText = ""

    private var href = ""
    private var displayName = ""
    private var contentLength: Int64 = 0
    private var isCollection = false

    private func localName(_ element: String) -> String {
        if let idx = element.lastIndex(of: ":") {
            return String(element[element.index(after: idx)...]).lowercased()
        }
        return element.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)
        currentElement = name
        currentText = ""

        if name == "response" {
            inResponse = true
            href = ""
            displayName = ""
            contentLength = 0
            isCollection = false
        } else if inResponse && name == "collection" {
            isCollection = true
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
        let name = localName(elementName)
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if inResponse {
            switch name {
            case "href":
                href = trimmed.removingPercentEncoding ?? trimmed
            case "displayname":
                displayName = trimmed
            case "getcontentlength":
                contentLength = Int64(trimmed) ?? 0
            case "response":
                let resolvedName: String
                if !displayName.isEmpty {
                    resolvedName = displayName
                } else {
                    resolvedName = href
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        .split(separator: "/")
                        .last
                        .map(String.init) ?? href
                }
                if !href.isEmpty {
                    items.append(
                        RemoteDirectoryItem(
                            href: href,
                            name: resolvedName,
                            isDirectory: isCollection,
                            contentLength: contentLength
                        )
                    )
                }
                inResponse = false
            default:
                break
            }
        }

        currentElement = ""
        currentText = ""
    }
}

import Foundation

public struct ComicInfoMetadata: Sendable, Equatable {
    public var series: String?
    public var title: String?
    public var number: Double?
    public var writer: String?
    public var summary: String?
    public var genres: [String] = []
    public var pageCount: Int?
    public var manga: String?

    public init(
        series: String? = nil,
        title: String? = nil,
        number: Double? = nil,
        writer: String? = nil,
        summary: String? = nil,
        genres: [String] = [],
        pageCount: Int? = nil,
        manga: String? = nil
    ) {
        self.series = series
        self.title = title
        self.number = number
        self.writer = writer
        self.summary = summary
        self.genres = genres
        self.pageCount = pageCount
        self.manga = manga
    }

    /// 若 Manga == "YesAndRightToLeft"，自动设为日漫右翻 .rtl (SPEC §7.3)
    public var inferredReadingDirection: ReadingDirection {
        if manga?.caseInsensitiveCompare("YesAndRightToLeft") == .orderedSame {
            return .rtl
        }
        if manga?.caseInsensitiveCompare("Yes") == .orderedSame {
            return .rtl
        }
        return .ltr
    }

    public var isAutoDetectedRTL: Bool {
        manga?.caseInsensitiveCompare("YesAndRightToLeft") == .orderedSame
    }
}

/// ComicInfo.xml 解析器 (SPEC §7.3)
public final class ComicInfoParser: NSObject, XMLParserDelegate {
    private var metadata = ComicInfoMetadata()
    private var currentElement = ""
    private var currentText = ""

    public static func parse(data: Data) -> ComicInfoMetadata? {
        let delegate = ComicInfoParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.metadata
    }

    public func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        currentText = ""
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    public func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            currentElement = ""
            currentText = ""
            return
        }

        switch elementName {
        case "Series":
            metadata.series = trimmed
        case "Title":
            metadata.title = trimmed
        case "Number":
            metadata.number = Double(trimmed)
        case "Writer":
            metadata.writer = trimmed
        case "Summary":
            metadata.summary = trimmed
        case "Genre":
            metadata.genres = trimmed
                .split(whereSeparator: { $0 == "," || $0 == "、" || $0 == ";" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        case "PageCount":
            metadata.pageCount = Int(trimmed)
        case "Manga":
            metadata.manga = trimmed
        default:
            break
        }

        currentElement = ""
        currentText = ""
    }
}

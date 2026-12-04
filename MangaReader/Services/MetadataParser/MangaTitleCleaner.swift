import Foundation

/// 漫画书名智能清洗器：剔除常见汉化组、出版社前缀、卷号范围与状态词，提高外部刮削命中率
public enum MangaTitleCleaner {
    public static func clean(_ rawTitle: String) -> String {
        var text = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // 1. 去掉常见压缩包后缀并将下划线转为空格（便于后续词边界匹配）
        let extPattern = #"\.(cbz|cbr|zip|rar|pdf)$"#
        text = text.replacingOccurrences(of: extPattern, with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"[_]+"#, with: " ", options: .regularExpression)

        // 2. 去掉括号内噪声标签：[汉化组]、【东立】、(单行本)、（完结）、{高清}
        let bracketPatterns = [
            #"\[[^\]]*\]"#,
            #"【[^】]*】"#,
            #"\([^)]*\)"#,
            #"（[^）]*）"#,
            #"\{[^}]*\}"#
        ]
        for pattern in bracketPatterns {
            let candidate = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = candidate
            }
        }

        // 3. 去掉卷号/话数范围与状态词
        let suffixPatterns = [
            #"(?i)\bvol\.?\s*\d+(?:\s*[-~～]\s*\d+)?\b"#,
            #"(?i)\bch(?:apter)?\.?\s*\d+(?:\s*[-~～]\s*\d+)?\b"#,
            #"(?i)\bv\d+(?:\s*[-~～]\s*v?\d+)?\b"#,
            #"第\s*\d+(?:\s*[-~～]\s*\d+)?\s*[卷话話冊册集]"#,
            #"全\s*\d+\s*[卷话話冊册集]"#,
            #"(完结|完結|连载中|連載中|全彩|无修|無修|高画质|高清|单行本|單行本|合集|精校版|扫描版)"#
        ]
        for pattern in suffixPatterns {
            let candidate = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = candidate
            }
        }

        // 4. 合并多余空格与连字符
        text = text
            .replacingOccurrences(of: #"[_]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—·")))

        return text.isEmpty ? rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }

    /// 提取主标题与括号内有意义的副标题/外文原名（如 `"废渊战鬼 (GACHI AKUTA)"` -> `["废渊战鬼", "GACHI AKUTA"]`），
    /// 供刮削器在主标题无果时自动降级检索。
    public static func extractSearchKeywords(from rawTitle: String) -> [String] {
        var keywords: [String] = []
        let primary = clean(rawTitle)
        if !primary.isEmpty {
            keywords.append(primary)
        }

        let noiseWords: Set<String> = [
            "完结", "完結", "连载中", "連載中", "全彩", "无修", "無修", "高清", "高画质",
            "单行本", "單行本", "合集", "精校版", "扫描版", "汉化", "漢化", "东立", "東立",
            "角川", "讲谈社", "集英社", "小学馆", "raw", "digital", "cbz", "cbr"
        ]

        // 提取 () / （） 内的候选副标题
        let pattern = #"[(\（]([^)\）]{2,60})[)\）]"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let ns = rawTitle as NSString
            let matches = regex.matches(in: rawTitle, range: NSRange(location: 0, length: ns.length))
            for m in matches where m.numberOfRanges > 1 {
                let inner = ns.substring(with: m.range(at: 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = inner.lowercased()
                guard inner.count >= 2,
                      !noiseWords.contains(lower),
                      !inner.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "~" }) else {
                    continue
                }
                if !keywords.contains(where: { $0.caseInsensitiveCompare(inner) == .orderedSame }) {
                    keywords.append(inner)
                }
            }
        }
        return keywords
    }

    /// 计算两个书名的归一化匹配度（用于自动刮削防误匹配）
    public static func isHighConfidenceMatch(query: String, candidateTitles: [String]) -> Bool {
        let q = normalizeForMatch(clean(query))
        guard q.count >= 2 else { return false }

        for raw in candidateTitles {
            let c = normalizeForMatch(raw)
            guard !c.isEmpty else { continue }
            if q == c { return true }
            if q.count >= 3 && (c.contains(q) || q.contains(c)) {
                let shorter = min(q.count, c.count)
                let longer = max(q.count, c.count)
                if Double(shorter) / Double(longer) >= 0.6 {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizeForMatch(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
    }
}

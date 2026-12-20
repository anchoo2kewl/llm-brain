import Foundation

/// Web links in answers and tool output, including URLs printed without Markdown.
enum ReaderLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func linked(_ value: AttributedString) -> AttributedString {
        var out = value
        let text = String(value.characters)
        for match in detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            guard let url = match.url, web(url), let range = Range(match.range, in: text),
                  let start = AttributedString.Index(range.lowerBound, within: out),
                  let end = AttributedString.Index(range.upperBound, within: out) else { continue }
            let raw = text[range].lowercased()
            guard raw.hasPrefix("https://") || raw.hasPrefix("http://") else { continue }
            // Keep an explicit Markdown target when its label is also a URL.
            if out[start..<end].runs.allSatisfy({ $0.link == nil }) { out[start..<end].link = url }
        }
        for run in out.runs {
            if let url = run.link, !web(url) { out[run.range].link = nil }
        }
        return out
    }

    static func recent(_ text: String) -> [URL] {
        let sample = String(text.suffix(32768))
        var seen = Set<String>()
        var links = [URL]()
        for match in (detector?.matches(in: sample, range: NSRange(sample.startIndex..., in: sample)) ?? []).reversed() {
            guard let url = match.url, web(url), let scheme = url.scheme, let range = Range(match.range, in: sample),
                  sample[range].lowercased().hasPrefix(scheme.lowercased() + "://"),
                  seen.insert(url.absoluteString).inserted else { continue }
            links.append(url)
            if links.count == 20 { break }
        }
        return links
    }

    static func web(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }
}

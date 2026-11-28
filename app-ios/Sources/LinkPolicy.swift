import Foundation

/// What the web view does with a link. The Android app has the same rules (LinkPolicy in HubAddress.java).
enum LinkPolicy: Equatable {
    case inside, external, block

    /// `hub` is a checked origin from `HubURL.validate`.
    static func decide(_ url: URL, hub: String) -> LinkPolicy {
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard let origin = try? HubURL.validate(url.absoluteString) else { return .external }
            return canonical(origin) == canonical(hub) ? .inside : .external
        case "about":
            return .inside
        case "mailto", "tel":
            return .external
        default:
            return .block
        }
    }

    /// An IPv6 address has many spellings, and a web view rewrites links to the short one. Compare that form.
    private static func canonical(_ origin: String) -> String {
        guard let open = origin.firstIndex(of: "["), let close = origin.firstIndex(of: "]") else { return origin }
        var address = in6_addr()
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_pton(AF_INET6, String(origin[origin.index(after: open)..<close]), &address) == 1,
              inet_ntop(AF_INET6, &address, &text, socklen_t(INET6_ADDRSTRLEN)) != nil else { return origin }
        let short = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return String(origin[...open]) + short + String(origin[close...])
    }
}

/// A file name from a server, made safe to use inside one folder.
func safeFileName(_ suggested: String) -> String {
    let name = (suggested as NSString).lastPathComponent
    return name.isEmpty || name == "." || name == ".." || name == "/" ? "download" : name
}

/// The saved hubs, kept as one origin on each line.
enum HubList {
    static func decode(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init).filter { (try? HubURL.validate($0)) == $0 }
    }

    static func adding(_ origin: String, to text: String) -> String {
        ([origin] + decode(text).filter { $0 != origin }).joined(separator: "\n")
    }

    static func removing(_ origin: String, from text: String) -> String {
        decode(text).filter { $0 != origin }.joined(separator: "\n")
    }
}

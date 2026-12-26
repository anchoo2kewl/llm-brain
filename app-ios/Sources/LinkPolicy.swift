import Foundation

/// What the web view does with a link. The Android app has the same rules (LinkPolicy in HubAddress.java).
enum LinkPolicy: Equatable {
    case inside, external, block

    static func cancelled(_ error: NSError) -> Bool {
        error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102)
    }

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

/// The saved hubs: one hub on each line, its addresses with spaces between them. The first address names the hub.
enum HubList {
    static func decode(_ text: String) -> [[String]] {
        text.split(separator: "\n").map { line in
            line.split(separator: " ").map(String.init).filter { (try? HubURL.validate($0)) == $0 }
        }.filter { !$0.isEmpty }
    }

    /// The addresses of one hub as a person types them (spaces, commas or new lines). All must be permitted.
    static func parse(_ typed: String) throws -> [String] {
        var out: [String] = []
        for raw in typed.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            let origin = try HubURL.validate(String(raw))
            if !out.contains(origin) { out.append(origin) }
        }
        if out.isEmpty { throw HubError("Enter a full URL, for example http://127.0.0.1:8787") }
        return out
    }

    /// The new hub goes first. It replaces each saved hub that has one of its addresses.
    static func adding(_ hub: [String], to text: String) -> String {
        encode([hub] + decode(text).filter { Set($0).isDisjoint(with: hub) })
    }

    static func removing(_ first: String, from text: String) -> String {
        encode(decode(text).filter { $0.first != first })
    }

    /// The saved hubs plus the hubs of a hubs.txt file in a local build, and the hub to open. Nil when the file
    /// has no permitted address.
    static func preset(_ file: String, to text: String) -> (hubs: String, first: String)? {
        let added = file.split(whereSeparator: \.isNewline).compactMap { try? parse(String($0)) }
        guard let first = added.first?.first else { return nil }
        return (added.reversed().reduce(text) { adding($1, to: $0) }, first)
    }

    private static func encode(_ hubs: [[String]]) -> String {
        hubs.map { $0.joined(separator: " ") }.joined(separator: "\n")
    }
}

/// How the app finds the address to use, when a hub has more than one.
enum HubRoute {
    /// The node name in a hub's answer to /api/cluster/nodes.
    static func node(in data: Data) -> String? {
        let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let name = (top?["self"] as? [String: Any])?["node"] as? String
        return name?.isEmpty == false ? name : nil
    }

    /// Tailscale comes first: a home network address counts only when no other address of the hub answers.
    /// A switch loads the page again, so the address in use stays while it answers as the same hub.
    static func choose(_ all: [(address: String, node: String, seconds: Double)], first: String,
                       expected: String?, current: String?, pins: LanPins = .shared) -> (address: String, node: String)? {
        let tailnet = all.filter { pins.pin(for: $0.address) == nil }
        let answers = RoutePick.pick(tailnet, first: first, expected: expected) == nil ? all : tailnet
        guard let best = RoutePick.pick(answers, first: first, expected: expected) else { return nil }
        let keeps = answers.contains { $0.address == current && $0.node == best.node }
        return keeps ? (current ?? best.address, best.node) : best
    }

    enum TextLink: Equatable {
        case stay, page(String), browser, block
    }

    static func textLink(_ url: URL, on page: URL) -> TextLink {
        guard let origin = try? HubURL.validate(page.absoluteString) else { return .block }
        switch LinkPolicy.decide(url, hub: origin) {
        case .external: return .browser
        case .block: return .block
        case .inside:
            if url.scheme?.lowercased() == "about" { return .stay }
            if url.path == page.path {
                if url.query == page.query { return .stay }
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if items.first(where: { $0.name == "view" })?.value == "text" {
                    return items.first(where: { $0.name == "embed" })?.value == "1" ? .stay : .block
                }
            }
            guard let path = relativePath(url) else { return .block }
            if url.path.hasPrefix("/files/") || (url.path.hasPrefix("/hosts/") && url.lastPathComponent == "download") {
                return .browser
            }
            return .page(path)
        }
    }

    /// The same page on another address of the hub.
    static func moved(_ page: URL?, from old: String, to new: String) -> URL? {
        URL(string: new + (path(page, on: old) ?? "/"))
    }

    static func path(_ page: URL?, on origin: String) -> String? {
        guard let page, ["http", "https"].contains(page.scheme?.lowercased()),
              LinkPolicy.decide(page, hub: origin) == .inside else { return nil }
        return relativePath(page)
    }

    private static func relativePath(_ page: URL) -> String? {
        guard let parts = URLComponents(url: page, resolvingAgainstBaseURL: false),
              !parts.percentEncodedPath.hasPrefix("//") else { return nil }
        let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
        let fragment = parts.percentEncodedFragment.map { "#" + $0 } ?? ""
        return (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + query + fragment
    }
}

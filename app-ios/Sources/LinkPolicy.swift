import Foundation

/// What the web view does with a link. The Android app has the same rules (LinkPolicy in HubAddress.java).
enum LinkPolicy: Equatable {
    case inside, external, block

    /// `hub` is a checked origin from `HubURL.validate`.
    static func decide(_ url: URL, hub: String) -> LinkPolicy {
        switch url.scheme?.lowercased() {
        case "http", "https":
            return (try? HubURL.validate(url.absoluteString)) == hub ? .inside : .external
        case "about":
            return .inside
        case "mailto", "tel":
            return .external
        default:
            return .block
        }
    }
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

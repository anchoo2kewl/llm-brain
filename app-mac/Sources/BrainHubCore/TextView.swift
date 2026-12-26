import Foundation

/// A session as text: the hub's Text page, over the terminal, which continues to run.
public enum TextView {
    /// The page without the hub's own menus.
    public static func page(_ id: Int64) -> String { "/terminals/\(id)?view=text&embed=1" }

    public static func shouldRetry(_ error: Error) -> Bool {
        let cause = error as NSError
        guard let error = (error as? URLError) ?? (cause.userInfo[NSUnderlyingErrorKey] as? URLError) else { return false }
        switch error.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    /// The hub's settings that the app reads.
    public struct Prefs: Decodable, Sendable {
        public var deskas: String?
        public var setting: String? { deskas.flatMap { ["text", "term"].contains($0) ? $0 : nil } }
    }

    /// What a session opens as: the last choice on this Mac, until the hub's setting ("On a computer, open as")
    /// changes. A hub without that setting has no Text pages.
    public static func shows(chosen: Bool?, chosenFor: String?, setting: String?) -> Bool {
        guard let setting else { return false }
        if let chosen, chosenFor == setting { return chosen }
        return setting == "text"
    }
}

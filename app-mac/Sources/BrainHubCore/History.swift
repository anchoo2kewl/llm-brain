import Foundation

public struct HistoryMessage: Decodable, Identifiable, Sendable {
    public let id: Int64
    public let role, kind, text: String
    public let tool_name, tool_input: String?
}

public struct HistoryWindow: Sendable {
    public struct UnsupportedPaging: Error {}
    public enum Direction: Sendable { case latest, older, newer }
    public struct Page: Decodable, Sendable {
        public let messages: [HistoryMessage]
    }

    private static let size = 16
    public private(set) var rows: [HistoryMessage] = []
    public private(set) var older = false
    public private(set) var newer = false
    public init() {}

    public func path(_ session: Int64, _ direction: Direction) -> String {
        let base = "/api/sessions/\(session)/messages?limit=\(Self.size)"
        switch direction {
        case .latest: return base
        case .older: return base + "&before=\(rows.first?.id ?? 0)"
        case .newer: return base + "&after=\(rows.last?.id ?? 0)"
        }
    }

    public mutating func apply(_ page: Page, _ direction: Direction) throws {
        let batch = page.messages
        let full = batch.count == Self.size
        let capacity = 2 * Self.size
        guard batch.count <= Self.size, zip(batch, batch.dropFirst()).allSatisfy({ $0.id < $1.id }) else {
            throw URLError(.cannotParseResponse)
        }
        switch direction {
        case .latest:
            rows = batch
            older = full
            newer = false
        case .older:
            // An older Hub ignores before and returns the tail again.
            if let last = batch.last, let first = rows.first, last.id >= first.id {
                throw UnsupportedPaging()
            }
            older = full
            newer = newer || rows.count + batch.count > capacity
            rows = Array((batch + rows).prefix(capacity))
        case .newer:
            if let first = batch.first, let last = rows.last, first.id <= last.id {
                throw URLError(.cannotParseResponse)
            }
            newer = full
            older = older || rows.count + batch.count > capacity
            rows = Array((rows + batch).suffix(capacity))
        }
    }
}

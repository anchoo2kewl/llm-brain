import BrainHubCore
import Foundation
import Testing

@Test func historyPagesStayBounded() throws {
    func page(_ ids: some Sequence<Int>) throws -> HistoryWindow.Page {
        let rows = ids.map { ["id": $0, "role": "user", "kind": "text", "text": "hello"] as [String: Any] }
        return try JSONDecoder().decode(HistoryWindow.Page.self, from: JSONSerialization.data(withJSONObject: ["messages": rows]))
    }
    var window = HistoryWindow()
    #expect(window.path(7, .latest) == "/api/sessions/7/messages?limit=16")
    try window.apply(page(33..<49), .latest)
    #expect(window.path(7, .older).hasSuffix("&before=33"))
    #expect(throws: HistoryWindow.UnsupportedPaging.self) { try window.apply(page(33..<49), .older) }
    #expect(throws: URLError.self) { try window.apply(page(48..<51), .newer) }
    #expect(throws: URLError.self) { try window.apply(page(1..<18), .latest) }
    #expect(throws: URLError.self) { try window.apply(page([2, 1]), .latest) }
    try window.apply(page(17..<33), .older)
    try window.apply(page(1..<17), .older)
    #expect(window.rows.map(\.id) == Array(1...32).map(Int64.init))
    try window.apply(page(0..<0), .older)
    #expect(!window.older && window.newer)
    #expect(window.path(7, .newer).hasSuffix("&after=32"))
    try window.apply(page(33..<49), .newer)
    #expect(window.rows.map(\.id) == Array(17...48).map(Int64.init))
    try window.apply(page(49..<50), .newer)
    #expect(window.older && !window.newer)
}

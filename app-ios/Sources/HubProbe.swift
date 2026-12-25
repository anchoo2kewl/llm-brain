import Foundation

/// Asks each address of a hub, at the same time, which node it is.
enum HubProbe {
    typealias Answer = (address: String, node: String, seconds: Double)
    private enum Event: Sendable {
        case answer(String, Answer?)
        case waitOver
        case limit
    }

    static func ask(_ addresses: [String], expected: String? = nil, current: String? = nil) async -> [Answer] {
        await collect(addresses, expected: expected, current: current, wait: 700_000_000, limit: 2_000_000_000,
                      question: one)
    }

    /// All the answers, or those that arrive up to a short wait after the first good one: an address that does not
    /// answer must not delay one that does. `expected` is the node of the hub, when the app knows it. A change of
    /// address loads the page again, so the address in use (`current`) gets more time, up to `limit`.
    static func collect(_ addresses: [String], expected: String?, current: String?, wait: UInt64, limit: UInt64,
                        question: @escaping @Sendable (String) async -> Answer?) async -> [Answer] {
        await withTaskGroup(of: Event.self) { group in
            for address in addresses { group.addTask { .answer(address, await question(address)) } }
            func after(_ nanoseconds: UInt64, _ event: Event) {
                group.addTask {
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    return event
                }
            }
            var out: [Answer] = []
            var left = addresses.count
            var waits = false
            var waited = false
            var currentLeft = current.map(addresses.contains) ?? false
            collecting: while left > 0, let event = await group.next() {
                switch event {
                case .limit:
                    break collecting
                case .waitOver:
                    waited = true
                case .answer(let address, let answer):
                    left -= 1
                    if address == current { currentLeft = false }
                    if let answer {
                        out.append(answer)
                        if !waits && (expected == nil || answer.node == expected) {
                            waits = true
                            after(wait, .waitOver)
                            after(limit, .limit)
                        }
                    }
                }
                if waited && !currentLeft { break }
            }
            group.cancelAll()
            return out
        }
    }

    @Sendable private static func one(_ address: String) async -> Answer? {
        guard let url = try? HubURL.join(address, "/api/cluster/nodes") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        LanPins.shared.authorize(&request)
        let start = Date()
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let node = HubRoute.node(in: data) else { return nil }
        return (address, node, Date().timeIntervalSince(start))
    }

    /// The hub's settings; an older hub answers 404, without them. Nil for no answer or an error that can pass.
    static func prefs(_ address: String) async -> Data? {
        guard let url = try? HubURL.join(address, "/api/prefs") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        LanPins.shared.authorize(&request)
        guard let (data, response) = try? await session.data(for: request),
              let code = (response as? HTTPURLResponse)?.statusCode, code == 200 || code == 404 else { return nil }
        return code == 200 ? data : Data()
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // The request timeout limits only a quiet time. This one limits the whole question.
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration, delegate: StayOnHost(), delegateQueue: nil)
    }()

    /// A redirect must not send the question to another host.
    private final class StayOnHost: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) { LanPins.shared.answer(challenge) }
    }
}

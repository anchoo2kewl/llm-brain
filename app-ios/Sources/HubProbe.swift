import Foundation

/// Asks each address of a hub, at the same time, which node it is.
enum HubProbe {
    static func ask(_ addresses: [String]) async -> [(address: String, node: String, seconds: Double)] {
        await withTaskGroup(of: (address: String, node: String, seconds: Double)?.self) { group in
            for address in addresses { group.addTask { await one(address) } }
            var out: [(address: String, node: String, seconds: Double)] = []
            for await answer in group { if let answer { out.append(answer) } }
            return out
        }
    }

    private static func one(_ address: String) async -> (address: String, node: String, seconds: Double)? {
        guard let url = try? HubURL.join(address, "/api/cluster/nodes") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let start = Date()
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let node = HubRoute.node(in: data) else { return nil }
        return (address, node, Date().timeIntervalSince(start))
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // The request timeout limits only a quiet time. This one limits the whole question.
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration, delegate: StayOnHost(), delegateQueue: nil)
    }()

    /// A redirect must not send the question to another host.
    private final class StayOnHost: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

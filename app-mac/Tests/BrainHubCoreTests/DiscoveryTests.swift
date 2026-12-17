import Foundation
import Testing
@testable import BrainHubCore

@Test func standaloneDiscovery() throws {
    let client = try HubClient(base: "http://127.0.0.1:8787")
    let data = Data(#"{"self":{"node":"mini"},"peers":[]}"#.utf8)
    let nodes = try #require(try client.decodeNodes(data, status: 200))
    #expect(nodes.me.node == "mini")
    #expect(nodes.peers.isEmpty)
    #expect(try client.decodeNodes(Data(), status: 404) == nil)
    for status in [200, 403, 500] {
        #expect(throws: HubError.self) { try client.decodeNodes(Data(), status: status) }
    }
}

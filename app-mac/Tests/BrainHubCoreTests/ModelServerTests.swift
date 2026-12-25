import Foundation
import Testing
import BrainHubCore

@Suite struct ModelServerTests {
    @Test func profilesShowDistinctConfiguredServersWithoutOAuthClaims() throws {
        let data = Data(#"""
        [{"name":"local","server":{"name":"Local models","endpoint":"http://127.0.0.1:11434"}},
         {"name":"lab","server":{"name":"Lab models","endpoint":"https://models.example.test"}}]
        """#.utf8)
        let profiles = try JSONDecoder().decode([Profile].self, from: data)
        #expect(profiles[0].label(for: .codex) == "local · server Local models (http://127.0.0.1:11434)")
        #expect(profiles[1].label(for: .codex) == "lab · server Lab models (https://models.example.test)")
        #expect(profiles[0].login(for: .codex) == nil)
        #expect(profiles[0].label(for: .claude) == "local · not logged in")
        let oauth = Profile(name: "work", codex: "me@example.test")
        #expect(oauth.label(for: .codex) == "work · me@example.test")
    }

    @Test func namedAccountsNeedProviderSupport() {
        let server = Profile(name: "local", server: ModelServer(name: "Local", endpoint: "http://localhost"))
        #expect(server.offered(for: .codex))
        #expect(!server.offered(for: .antigravity))
        #expect(!server.offered(for: .shell))
        #expect(Profile(name: "work", antigravity: "me@example.test").offered(for: .antigravity))
    }

    @Test func endpointDisplayRemovesPrivateURLComponents() {
        #expect(ModelServer(name: "   ", endpoint: "http://localhost").label == "Custom server (http://localhost)")
        #expect(ModelServer(name: "Local", endpoint: "http://localhost:/v1").label == "Local (http://localhost)")
        let server = ModelServer(name: "Local", endpoint: "http://localhost:1234/v1/private?api_key=hidden#hidden")
        #expect(server.label == "Local (http://localhost:1234)")
        for endpoint in ["https://api:hidden@models.example.test/v1", "file:///private/key", "", "https://", "http://localhost:0", "http://localhost:65536", "http://localhost/" + String(repeating: "a", count: 4100)] {
            #expect(ModelServer(name: "Local", endpoint: endpoint).label == nil)
        }
    }
}

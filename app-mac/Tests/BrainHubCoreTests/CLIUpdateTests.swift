import Foundation
import Testing
import BrainHubCore

@Suite struct CLIUpdates {
    func terminal() -> Terminal {
        var t = Terminal(id: 7, title: "work", host: "mac", cli: "Codex", provider: "codex", cwd: "~",
                         status: "live", updated: "", state: .waiting, askKind: "done")
        t.started = "2026-12-11T18:00:00Z"
        t.needsOwner = false
        t.lastActivity = "2026-12-11T18:05:00Z"
        t.lastInput = "2026-12-11T18:04:00Z"
        return t
    }

    @Test func resumesOnlyACompletedConversation() {
        let t = terminal()
        let request = CLIResume(ref: TerminalRef(hub: "http://127.0.0.1:8787", id: t.id), started: t.started!)
        #expect(request.ready(t))
        #expect(!request.ready(t, localInput: Date(timeIntervalSince1970: 2_000_000_000)))
        for state in [AgentState.working, .blocked, .ended] {
            var changed = t; changed.state = state
            #expect(!request.ready(changed))
        }
        var changed = t; changed.askKind = "question"
        #expect(!request.ready(changed))
        changed = t; changed.needsOwner = true
        #expect(!request.ready(changed))
        changed = t; changed.needsOwner = nil
        #expect(!request.ready(changed))
        changed = t; changed.childCount = 1
        #expect(!request.ready(changed))
        changed = t; changed.subagents = 1
        #expect(!request.ready(changed))
        changed = t; changed.lastInput = "2026-12-11T18:06:00Z"
        #expect(!request.ready(changed))
        changed = t; changed.started = "2026-12-11T19:00:00Z"
        #expect(!request.ready(changed))
        changed = t; changed.lastActivity = nil
        #expect(!request.ready(changed))
        changed = t; changed.provider = "antigravity"
        #expect(!request.ready(changed))
        changed = t; changed.provider = "gemini"
        #expect(!request.ready(changed))
    }

    @Test func updateRequiresSameProviderAndUnpausedSession() {
        var t = terminal()
        t.provider = "antigravity"
        let request = CLIResume(ref: TerminalRef(hub: "http://localhost", id: t.id), started: t.started!, provider: t.provider, update: 42)
        #expect(request.ready(t))
        t.paused = true
        #expect(!request.ready(t))
        t.paused = false
        t.pauseUnconfirmed = true
        #expect(!request.ready(t))
        t.pauseUnconfirmed = false
        t.provider = "codex"
        #expect(!request.ready(t))
    }

    @Test func threadOptionsFollowTheActiveCLI() {
        var t = terminal()
        #expect(t.canStartThread && !t.canForkThread)
        t.sessionId = 12
        #expect(t.canForkThread)
        for provider in ["claude", "codex", "antigravity"] {
            t.provider = provider
            #expect(t.canForkThread == (provider != "antigravity"))
        }
        t.provider = "codex"
        var changed = t
        changed.sessionId = 0
        #expect(!changed.canForkThread)
        changed = t
        changed.pauseUnconfirmed = true
        #expect(!changed.canStartThread)
        changed = t
        changed.started = nil
        #expect(!changed.canStartThread)
        changed = t
        changed.status = "ended"
        #expect(!changed.canStartThread)
        t.openedAs = "claude"
        #expect(t.canStartThread && !t.canForkThread)
        t.paused = true
        #expect(!t.canStartThread)
    }

    @Test func pinsAndActiveThreadsKeepGroupsTogether() throws {
        var first = terminal()
        first.id = 1
        first.hubNode = "mac"
        var other = first
        other.id = 2
        other.lastActivity = "2026-12-11T19:05:00Z"
        var child = first
        child.id = 3
        child.parentHub = "mac"
        child.parentId = 1
        child.needsOwner = true
        let rows = [first, other, child].map { (hub: "local", terminal: $0) }
        let normal = machines(terminals: rows, live: [], nodes: [])
        #expect(normal[0].terminals[0].terminal.id == 2)
        let active = machines(terminals: rows, live: [], nodes: [], activeFirst: true)
        #expect(active[0].terminals[0].terminal.id == 1)
        let key = try #require(active[0].terminals.last?.pinKey)
        let held = machines(terminals: rows, live: [], nodes: [], activeFirst: true, heldPriority: [active[0].terminals[0].ref: 3])
        #expect(held[0].terminals[0].terminal.id == 2)
        var entry = normal[0].terminals[0]
        entry.terminal.started = nil
        #expect(entry.pinKey == nil)
        entry.terminal.state = .working
        #expect(entry.hasWork)
        entry.terminal.paused = true
        #expect(!entry.hasWork)
        let pinned = machines(terminals: rows, live: [], nodes: [], pins: [key], activeFirst: true)
        #expect(pinned[0].terminals[0].terminal.id == 2)
        #expect(pinned[0].terminals[1].children.first?.terminal.id == 3)
    }

    @Test func requestSurvivesAppRestart() throws {
        let t = terminal()
        let request = CLIResume(ref: TerminalRef(hub: "http://127.0.0.1:8787", id: t.id), started: t.started!)
        let data = try JSONEncoder().encode([request])
        #expect(try JSONDecoder().decode([CLIResume].self, from: data) == [request])
    }

    @Test func oneSessionSourcePerNodeWithFallbackAddresses() throws {
        let json = #"""
        {"self":{"node":"laptop"},"peers":[
          {"url":"https://studio.tail1.ts.net","info":{"node":"studio"},"ok":true},
          {"url":"http://127.0.0.1:28787","info":{"node":"studio"},"ok":true},
          {"url":"http://127.0.0.1:28787","info":{"node":"studio"},"ok":true},
          {"url":"http://100.64.0.2:8787","info":{"node":"other"},"ok":true},
          {"url":"http://127.0.0.1:8787","info":{"node":"laptop"},"ok":true},
          {"url":"http://100.64.0.3:8787","info":{"node":"offline"},"ok":false},
          {"url":"https://example.com","info":{"node":"unsafe"},"ok":true}
        ]}
        """#
        let nodes = try JSONDecoder().decode(ClusterNodes.self, from: Data(json.utf8))
        #expect(nodes.terminalPeers.map { $0.map(\.url) } == [
            ["https://studio.tail1.ts.net", "http://127.0.0.1:28787"], ["http://100.64.0.2:8787"]])
    }
}

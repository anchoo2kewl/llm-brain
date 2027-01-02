import Testing
@testable import BrainHubCore

@Test func piModelsAreNotAccountsOfOtherCLIs() {
    let local = Profile(name: "local", claude: "c@x.test", pi: "Qwen"), work = Profile(name: "work", codex: "w@x.test")
    let both = Profile(name: "both", codex: "b@x.test", pi: "Qwen"), empty = Profile(name: "new"), unnamed = Profile(name: "", claude: "d@x.test", pi: "Qwen")
    let all = [local, work, both, empty]
    #expect(all.filter { $0.offered(for: .pi) }.map(\.name) == ["local", "both"])
    #expect(all.filter { $0.offered(for: .codex) }.map(\.name) == ["work", "both", "new"])
    #expect(all.filter { $0.offered(for: .claude) }.map(\.name) == ["local", "work", "new"])
    #expect(!all.contains { $0.offered(for: .shell) })
    #expect(!unnamed.offered(for: .pi) && unnamed.offered(for: .claude))
    #expect(local.label(for: .pi) == "local · Qwen")
}

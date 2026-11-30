import Testing
import BrainHubCore

// The owner chose Codex and Claude Code started (terminal 166, 2026-11-30): the app must notice and refuse.
@Suite struct CLIMismatchTests {
    private func term(_ id: Int64, _ provider: String, _ cli: String) -> Terminal {
        Terminal(id: id, title: "t", host: "mac", cli: cli, provider: provider, cwd: "~", status: "live", updated: "", state: nil)
    }

    @Test func sameCLIPasses() {
        let list = [term(1, "claude", "Claude Code"), term(2, "codex", "Codex"), term(3, "antigravity", "Antigravity"), term(4, "shell", "Shell")]
        for (id, cli) in [(Int64(1), CLI.claude), (2, .codex), (3, .antigravity), (4, .shell)] {
            #expect(cli.mismatch(started: id, in: list) == nil, "\(cli)")
        }
    }

    @Test func otherCLIFails() {
        let wrong = CLI.codex.mismatch(started: 166, in: [term(166, "claude", "Claude Code")])
        #expect(wrong == "You chose Codex, but the hub started Claude Code in terminal 166.")
        #expect(CLI.codex.mismatch(started: 5, in: [term(5, "claude", "")]) == "You chose Codex, but the hub started claude in terminal 5.")
        #expect(CLI.codex.mismatch(started: 5, in: [term(5, "", "")]) == "You chose Codex, but the hub started an unknown CLI in terminal 5.")
    }

    @Test func unlistedTerminalFails() {
        #expect(CLI.codex.mismatch(started: 9, in: [term(1, "codex", "Codex")]) != nil)
        #expect(CLI.codex.mismatch(started: 9, in: []) != nil)
    }
}

import Foundation
import Testing
import BrainHubCore

// The hub's shared label cases (tests/fixtures/session_label.json, a copy of hub/internal/web/testdata/session_label.json):
// the Mac app, the web and the hub write the same label.
@Suite struct SessionLabelTests {
    struct Case: Decodable {
        var name, title, provider, text: String
        var profile_label, model_label: String
        var model: String?
    }

    @Test func sharedCases() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../tests/fixtures/session_label.json").standardized
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        #expect(!cases.isEmpty)
        for c in cases {
            var t = Terminal(id: 1, title: c.title, host: "mac", cli: "", provider: c.provider, cwd: "~", status: "live", updated: "")
            (t.profileLabel, t.modelLabel, t.model) = (c.profile_label, c.model_label, c.model)
            #expect(SessionLabel(t).text == c.text, "\(c.name)")
        }
    }

    @Test func olderHubAndReference() {
        var t = Terminal(id: 183, title: "DB Agent", host: "mac", cli: "Antigravity", provider: "antigravity", cwd: "~", status: "live", updated: "")
        t.profile = "work" // an older hub: no profile_label, no model_label
        t.model = "gemini-4-hydrogen-high"
        #expect(SessionLabel(t).text == "DB Agent · work · Antigravity · Gemini 4 Hydrogen High")
        (t.profileLabel, t.modelLabel) = ("Acme Work", "Gemini 4 Hydrogen (High)")
        #expect(SessionLabel(t).mark == "AG")
        #expect(SessionLabel(t).meta == "Acme Work · Antigravity · Gemini 4 Hydrogen (High)")
        #expect(t.reference == "DB Agent · Acme Work · Antigravity · Gemini 4 Hydrogen (High) (terminal 183 on mac)")
    }

    @Test func shellRunningACLIHasNoMoves() throws {
        let j = #"{"id":191,"title":"x","host":"mac","cli":"Antigravity","provider":"antigravity","opened_as":"shell","cwd":"~","status":"live","updated":""}"#
        let t = try JSONDecoder().decode(Terminal.self, from: Data(j.utf8))
        #expect(t.openedAs == "shell")
        #expect(SessionLabel(t).mark == "AG")
        let p = Profile(name: "work", antigravity: "me@example.com")
        #expect(moveTargets([p], cli: CLI(rawValue: t.openedAs ?? t.provider) ?? .shell, current: nil).isEmpty)
    }
}

import Foundation
import Testing
import BrainHubCore

// Hub 0.1.22: a terminal whose account is out of quota is blocked with kind "quota" and the reset time.
@Suite struct QuotaRestartTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = ISO8601DateFormatter().date(from: "2026-11-30T12:00:00Z")!

    private func decode(_ extra: String, status: String = "live", provider: String = "claude") throws -> Terminal {
        let json = #"{"id":7,"title":"t","host":"mac","cli":"Claude Code","provider":"\#(provider)","cwd":"~","status":"\#(status)","updated":""\#(extra)}"#
        return try JSONDecoder().decode(Terminal.self, from: Data(json.utf8))
    }

    @Test func quotaMarkShowsTheResetTime() throws {
        let today = try decode(#","state":"blocked","blocked":{"kind":"quota","resets":"2026-11-30T18:05:00.000Z","reason":"","since":""}"#)
        #expect(today.quotaMark(now: now, timeZone: utc) == "Out of quota until 18:05")
        let later = try decode(#","blocked":{"kind":"quota","resets":"2026-12-01T09:00:00.000Z"}"#)
        #expect(later.quotaMark(now: now, timeZone: utc) == "Out of quota until Dec 1, 09:00")
    }

    @Test func quotaMarkWithoutResetTime() throws {
        #expect(try decode(#","blocked":{"kind":"quota"}"#).quotaMark(now: now, timeZone: utc) == "Out of quota")
        #expect(try decode(#","blocked":{"kind":"quota","resets":"soon"}"#).quotaMark(now: now, timeZone: utc) == "Out of quota")
    }

    @Test func noQuotaMarkForAFrozenCLIOrNoBlock() throws {
        #expect(try decode(#","blocked":{"reason":"macOS privacy prompt","since":""}"#).quotaMark() == nil)
        #expect(try decode("").quotaMark() == nil) // an older hub sends no blocked field
    }

    @Test func restartOnlyForALiveCLI() throws {
        #expect(try decode("").canRestart)
        #expect(try !decode("", status: "ended").canRestart)
        #expect(try !decode("", provider: "shell").canRestart)
        // A shell where the owner started a CLI by hand: the hub refuses to restart it.
        #expect(try !decode(#","opened_as":"shell""#).canRestart)
    }

    @Test func paths() {
        #expect(Paths.restart(7) == "/api/terminals/7/restart")
        #expect(Paths.continueTerminal(7) == "/terminals/7/continue")
        #expect(Paths.continueNow(7) == "/api/terminals/7/continue")
        #expect(Paths.accountsPage == "/settings/accounts")
        #expect(Paths.clientsPage == "/clients")
    }
}

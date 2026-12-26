import Foundation

/// A request to resume an installed CLI after its current turn. The start time prevents terminal ID reuse.
public struct CLIResume: Codable, Equatable, Sendable {
    public var ref: TerminalRef
    public var started: String

    public var provider: String?
    public var update: Int64?

    public init(ref: TerminalRef, started: String, provider: String? = nil, update: Int64? = nil) {
        self.ref = ref
        self.started = started
        self.provider = provider
        self.update = update
    }

    public static func canUpdate(_ t: Terminal) -> Bool {
        t.canRestart && t.started != nil && ["claude", "codex", "antigravity"].contains(t.provider)
    }

    public static func supported(_ t: Terminal) -> Bool {
        t.canRestart && (t.provider == "claude" || t.provider == "codex") && t.started != nil
    }

    public func ready(_ t: Terminal, localInput: Date? = nil) -> Bool {
        guard t.paused != true, t.pauseUnconfirmed != true, provider == nil || provider == t.provider,
              (update == nil ? Self.supported(t) : Self.canUpdate(t)), t.started == started, t.askKind == "done", t.needsOwner == false,
              t.state == .waiting || t.state == .idle,
              (t.childCount ?? 0) == 0, (t.subagents ?? 0) == 0,
              let activity = t.lastActivity.flatMap(parseHubTime) else { return false }
        if let localInput, localInput > activity { return false }
        // A new prompt can arrive before the hub reports the next working state.
        if let input = t.lastInput.flatMap(parseHubTime), input > activity { return false }
        return true
    }
}

import AppKit
import BrainHubCore
import Observation

/// One hub terminal: a Ghostty surface running `brain-attach`, which holds the hub's websocket (the hub bridges it to
/// `tmux attach` on the machine) and reconnects by itself after a network drop. When brain-attach exits, this asks
/// the hub why: the terminal ended, or brain-attach could not connect and starts again after a pause.
@MainActor @Observable
final class TerminalSession {
    let ref: TerminalRef
    @ObservationIgnored let engine = TerminalEngine()
    /// What the pane shows over the terminal (offline, ended), or nil.
    private(set) var message: String?
    private(set) var ended = false
    /// A short note at the bottom of the pane: a paste being copied to the machine, or why it failed.
    private(set) var note: String?
    /// Images pasted since the last Return, as small previews over the pane. The path is already in the CLI's input,
    /// so the red × only hides a preview; the app never edits text in the terminal.
    private(set) var pasted: [PastedPreview] = []

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var wanted: Bool
    @ObservationIgnored private var generation = 0

    init(ref: TerminalRef, model: AppModel, active: Bool) {
        self.ref = ref
        self.model = model
        self.wanted = active
        engine.onBell = { [weak self] in if let self { self.model?.bell(self.ref) } }
        engine.onExit = { [weak self] in
            guard let self else { return }
            let generation = generation
            Task { await self.exited(generation: generation) }
        }
        engine.onFiles = { [weak self] files in self?.upload(files) }
        engine.onReturn = { [weak self] in self?.clearPreviews() }
        engine.onInput = { [weak self] in if let self { self.model?.noteInput(self.ref) } }
        connect()
    }

    /// `brain-attach --hub <url> [--hub <url>…] <id>`, from the app bundle (Contents/MacOS), else from PATH
    /// (`swift run`). Every address of the hub: brain-attach dials the fastest, on each reconnect too.
    static func command(_ ref: TerminalRef) -> String {
        let bundled = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("brain-attach").path
        let exe = bundled.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "brain-attach"
        let hubs = HubRoutes.shared.addresses(ref.hub).flatMap { ["--hub", $0] }
        return (["env", "BRAIN_APP_CLIENT=" + HubClient.clientID, exe] + hubs + [String(ref.id)]).map(shellQuote).joined(separator: " ")
    }

    func connect() {
        retry?.cancel()
        guard wanted else { return }
        generation += 1
        message = nil
        startedAt = Date()
        engine.start(command: Self.command(ref))
    }

    private func exited(generation: Int) async {
        guard wanted, generation == self.generation else { return }
        if Date().timeIntervalSince(startedAt) > 10 { tries = 0 } // it ran: start the backoff again
        let host = model?.terminal(ref)?.host ?? "The machine"
        let status = try? await HubClient(base: ref.hub).get(Paths.status(ref.id), as: TerminalStatus.self, timeout: 5)
        guard wanted, generation == self.generation else { return }
        switch Wire.afterClose(code: 1000, reason: "", status: status, host: host, tries: tries) {
        case .ended(let text):
            ended = true
            message = text
        case .retry(let text, let after):
            message = text
            tries += 1
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(after))
                if !Task.isCancelled { self?.connect() }
            }
        }
    }

    /// Reconnect now (the Retry button, Reconnect, or after the Mac wakes): a new brain-attach, and tmux redraws.
    func reconnect() {
        guard !ended else { return }
        tries = 0
        connect()
    }

    /// Inactive sessions retain only metadata. tmux keeps their history and agents on the Hub.
    func setActive(_ active: Bool) {
        guard active != wanted, !ended else { return }
        wanted = active
        if active {
            tries = 0
            connect()
        } else {
            generation += 1
            retry?.cancel()
            retry = nil
            engine.stop()
        }
    }

    func stop() {
        generation += 1
        wanted = false
        retry?.cancel()
        engine.stop()
    }

    /// Put pasted or dropped files on the terminal's machine (the hub's uploads folder for this terminal), then paste
    /// their paths there: Claude Code and Codex attach an image when its path is pasted.
    private func upload(_ files: [PastedFile]) {
        guard let host = model?.terminal(ref)?.host else {
            show("The hub does not say which machine runs this terminal.")
            return
        }
        note = files.count == 1 ? "Copying \(files[0].name) to \(host)…" : "Copying \(files.count) files to \(host)…"
        Task {
            do {
                let client = try HubClient(base: ref.hub)
                var paths: [String] = []
                for f in files { paths.append(try await client.upload(Paths.upload(host: host, terminal: ref.id), name: f.name, data: f.data)) }
                note = nil
                engine.paste(pastedPaths(paths))
                model?.noteInput(ref)
                pasted += files.compactMap { f in NSImage(data: f.data).map { PastedPreview(name: f.name, image: $0) } }
            } catch {
                show("Could not copy to \(host): \(error.localizedDescription)")
            }
        }
    }

    private func show(_ text: String) {
        note = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.note == text { self?.note = nil }
        }
    }

    func hidePreview(_ id: UUID) { pasted.removeAll { $0.id == id } }
    /// The message went to the CLI (Return, or ⌃Return through the key router).
    func clearPreviews() { if !pasted.isEmpty { pasted = [] } }

    /// Bytes as if typed: send-prefix, copy-mode.
    func send(_ d: Data) {
        model?.noteInput(ref)
        engine.send(d)
    }
}

/// A pasted image's preview.
struct PastedPreview: Identifiable {
    let id = UUID()
    let name: String
    let image: NSImage
}

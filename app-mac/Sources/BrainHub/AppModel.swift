import AppKit
import BrainHubCore
import Observation
import UserNotifications

/// The app's shared state: the saved hubs, what the cluster runs, and the open terminal connections.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var config: HubConfig
    let configPath = HubConfig.defaultPath

    private(set) var nodes: ClusterNodes?
    private(set) var terminals: [(hub: String, terminal: Terminal)] = []
    private(set) var live: [LiveSession] = []
    private(set) var endingElsewhere: Set<String> = []
    private(set) var closingTerminals: Set<TerminalRef> = []
    /// The hub's inbox says these wait for you.
    private(set) var inboxWaiting: Set<TerminalRef> = []
    /// Rang the bell since you last looked. Only for a hub that does not send a terminal's state.
    private(set) var rang: Set<TerminalRef> = []
    /// Terminals whose finished turn you looked at; a terminal leaves when its state changes.
    private(set) var seen: Set<TerminalRef> = []
    @ObservationIgnored private var lastState: [TerminalRef: String] = [:]
    /// Why the selected hub cannot be reached, or nil.
    private(set) var hubError: String?
    private(set) var loaded = false
    /// A newer version installed over this app (by its updater or the MCP desktop_update tool): the toolbar shows
    /// "Restart to Update" until the app restarts.
    var restartVersion: String?
    /// A newer release that this app did not install (automatic updates are off): the toolbar shows "Update Available".
    var availableVersion: String?

    /// Terminals moving to another machine (or just moved), with the hub's phases.
    private(set) var migrations: [TerminalRef: Migration] = [:]
    /// The CLI logins of each machine, by hub (`GET /api/profiles`), for Move to Account.
    private(set) var accounts: [String: [String: [Profile]]] = [:]
    private var accountsAt: [String: Date] = [:]

    /// Fetch a hub's accounts at most once a minute (they change only when someone logs in).
    func loadAccounts(hub: String) async {
        if let at = accountsAt[hub], Date().timeIntervalSince(at) < 60 { return }
        accountsAt[hub] = Date() // one fetch at a time; a failure clears it, so the next refresh tries again
        guard let c = try? HubClient(base: hub), let ps = try? await c.get(Paths.profiles, as: [String: [Profile]].self) else {
            accountsAt[hub] = nil
            return
        }
        accounts[hub] = ps
    }

    /// Open connections, one per terminal, shared by every window.
    private(set) var sessions: [TerminalRef: TerminalSession] = [:]
    /// The terminal in the key window, when the app is active.
    var focused: TerminalRef? { didSet { if let focused { rang.remove(focused); seen.insert(focused) }; updateBadge() } }
    /// A notification click asks the key window to show this terminal.
    var reveal: TerminalRef?
    /// A hub page for the key window to show, e.g. Settings → Accounts. The window clears it.
    var hubPage: HubPageRequest?

    /// tmux-style keys: tmux's defaults, then the person's tmux config, then the prefix set in Settings.
    private(set) var keys = KeyTable.defaults
    private(set) var keysFile: String?
    /// The prefix was pressed; the next key is a pane command.
    var prefixArmed = false
    /// Every window's panes, for the key handler.
    @ObservationIgnored var windows: [WeakPanes] = []

    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var primed = false

    private var pendingCLIResumes: [CLIResume] = (UserDefaults.standard.data(forKey: "cliResumes")
        .flatMap { try? JSONDecoder().decode([CLIResume].self, from: $0) }) ?? []
    @ObservationIgnored private var resumeReady: [TerminalRef: (activity: String?, since: Date)] = [:]
    var cliResumes: Set<TerminalRef> { Set(pendingCLIResumes.map(\.ref)) }

    var updatingCLIs: Set<TerminalRef> = []
    var changingPause: Set<TerminalRef> = []

    func setPause(_ ref: TerminalRef, paused: Bool) async throws {
        guard changingPause.insert(ref).inserted else { return }
        defer { changingPause.remove(ref) }
        struct Result: Decodable { let paused: Bool }
        let action = paused ? "pause" : "resume"
        do {
            _ = try await HubClient(base: ref.hub).post("/api/terminals/\(ref.id)/\(action)", json: [:], as: Result.self, timeout: 90)
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }

    func updateCLI(_ ref: TerminalRef) async throws {
        guard let t = terminal(ref), CLIResume.canUpdate(t), let started = t.started,
              !cliResumes.contains(ref), updatingCLIs.insert(ref).inserted else { return }
        defer { updatingCLIs.remove(ref) }
        struct Updated: Decodable { let command: Int64 }
        let result = try await HubClient(base: ref.hub).post("/api/terminals/\(ref.id)/update-cli",
            json: ["provider": t.provider, "started": started], as: Updated.self, timeout: 1300)
        pendingCLIResumes.append(CLIResume(ref: ref, started: started, provider: t.provider, update: result.command))
        resumeReady[ref] = nil
        saveCLIResumes()
    }

    func toggleCLIResume(_ ref: TerminalRef) {
        if cliResumes.contains(ref) { pendingCLIResumes.removeAll { $0.ref == ref } }
        else if let t = terminal(ref), CLIResume.supported(t), let started = t.started {
            pendingCLIResumes.append(CLIResume(ref: ref, started: started, provider: t.provider))
        }
        resumeReady[ref] = nil
        saveCLIResumes()
    }

    func cancelCLIResumes() {
        pendingCLIResumes = []
        resumeReady = [:]
        saveCLIResumes()
    }

    private func saveCLIResumes() {
        if let data = try? JSONEncoder().encode(pendingCLIResumes) { UserDefaults.standard.set(data, forKey: "cliResumes") }
    }

    /// Use fresh state from each poll. Leave questions, active children and a new prompt alone.
    private func resumeCompletedCLIs() async {
        for request in pendingCLIResumes {
            guard cliResumes.contains(request.ref) else { continue }
            guard let t = terminal(request.ref) else { continue } // A peer can be offline.
            guard t.isOpen, t.started == request.started, request.provider == nil || request.provider == t.provider else {
                pendingCLIResumes.removeAll { $0 == request }; saveCLIResumes(); continue
            }
            guard request.ready(t, localInput: inputs[request.ref])
            else { resumeReady[request.ref] = nil; continue }
            guard let ready = resumeReady[request.ref], ready.activity == t.lastActivity else {
                resumeReady[request.ref] = (t.lastActivity, Date()); continue
            }
            guard Date().timeIntervalSince(ready.since) >= 8 else { continue }
            // Consume before POST: an uncertain network reply must never cause a second restart.
            pendingCLIResumes.removeAll { $0 == request }; saveCLIResumes()
            resumeReady[request.ref] = nil
            do {
                struct Queued: Decodable { var command: Int64 }
                let client = try HubClient(base: request.ref.hub)
                if let command = request.update {
                    _ = try await client.post("/api/terminals/\(request.ref.id)/resume-cli",
                        json: ["provider": t.provider, "started": request.started, "command": command,
                               "activity": t.lastActivity ?? ""], as: Queued.self, timeout: 30)
                } else {
                    _ = try await client.post(Paths.restart(request.ref.id), json: [:], as: Queued.self, timeout: 30)
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "CLI resume was not confirmed"
                alert.informativeText = "Check the session before you retry. " + error.localizedDescription
                alert.runModal()
            }
        }
    }

    private init() {
        config = HubConfig.load(HubConfig.defaultPath)
        HubRoutes.shared.configure(config.hubs)
        loadKeys()
        poll()
    }

    var hub: String? { config.selected }
    private var nodeByURL: [String: String] = [:]
    private var lastIdentityCheck: [String: Date] = [:]

    /// Hubs of the selected hub's cluster that are not saved here, for settings that go to every hub.
    var unsavedClusterHubs: [(node: String, url: String)] {
        var saved = Set(config.hubs.compactMap { nodeByURL[$0.url] })
        if config.selectedHub != nil, let me = nodes?.me.node { saved.insert(me) } // the peers are the selected hub's
        let urls = Set(config.hubs.flatMap(\.all).compactMap { try? HubURL.validate($0) })
        return MemoryKey.clusterPeers(nodes?.peers ?? [], savedNodes: saved, savedURLs: urls)
    }

    func machineLabel(_ node: String) -> String {
        if nodes?.me.node == node, let saved = config.selectedHub { return saved.name }
        return config.hubs.first { nodeByURL[$0.url] == node }?.name ?? node
    }

    private func rememberNodes(_ cluster: ClusterNodes, base: String) {
        nodeByURL[base] = cluster.me.node
        HubRoutes.shared.learn(base, node: cluster.me.node)
        for peer in cluster.peers where peer.ok {
            if let url = try? HubURL.validate(peer.url) {
                nodeByURL[url] = peer.info.node
                HubRoutes.shared.alias(url, toNode: peer.info.node) // a saved peer hub: use its fastest address
            }
        }
        // A saved loopback or HTTPS address can differ from the peer's advertised address.
        for saved in config.hubs where nodeByURL[saved.url] == nil {
            if let last = lastIdentityCheck[saved.url], Date().timeIntervalSince(last) < 60 { continue }
            lastIdentityCheck[saved.url] = Date()
            Task {
                guard let client = try? HubClient(base: saved.url),
                      let cluster = try? await client.get(Paths.nodes, as: ClusterNodes.self, timeout: 3)
                else { return }
                nodeByURL[saved.url] = cluster.me.node
                HubRoutes.shared.learn(saved.url, node: cluster.me.node)
            }
        }
    }
    var client: HubClient? { hub.flatMap { try? HubClient(base: $0) } }

    private(set) var threadPins = Set(UserDefaults.standard.stringArray(forKey: "threadPins") ?? [])
    var activeFirst = UserDefaults.standard.bool(forKey: "activeThreadsFirst") {
        didSet {
            UserDefaults.standard.set(activeFirst, forKey: "activeThreadsFirst")
            refreshHeldPriority()
        }
    }

    func togglePin(_ key: String) {
        if !threadPins.insert(key).inserted { threadPins.remove(key) }
        UserDefaults.standard.set(Array(threadPins), forKey: "threadPins")
        refreshHeldPriority()
    }

    private func refreshHeldPriority() {
        guard held != nil else { return }
        heldPriority = [:]
        keepHeldKeys()
    }

    var machines: [Machine] {
        BrainHubCore.machines(terminals: terminals, live: live, nodes: nodes?.names ?? [], inputs: inputs, held: held ?? [:], pins: threadPins, activeFirst: activeFirst, heldPriority: heldPriority)
    }

    /// Hold my place: while the pointer is in the sidebar, each row keeps the sort key it had when it came in, so no
    /// row moves (⌘1 to ⌘9 follow the same order). States, counts and pulses stay live. Leaving orders once.
    private var heldPriority: [TerminalRef: Int] = [:]
    private(set) var held: [TerminalRef: Date]?
    /// The sidebars (one per window) that hold the order now: the keys are taken on the first, dropped after the last.
    private var holders: Set<UUID> = []
    func hold(_ on: Bool, by sidebar: UUID) {
        if on { holders.insert(sidebar) } else { holders.remove(sidebar) }
        if holders.isEmpty {
            held = nil
            heldPriority = [:]
        } else if held == nil {
            held = [:]
            keepHeldKeys()
        }
    }
    /// A session that arrives during the hold keeps the key it came with.
    private func keepHeldKeys() {
        guard var h = held else { return }
        for (hub, t) in terminals { let r = TerminalRef(hub: hub, id: t.id); if h[r] == nil { h[r] = recentKey(t, input: inputs[r]) } }
        held = h
        if activeFirst || !threadPins.isEmpty {
            var tiers = heldPriority
            for entry in machines.flatMap(\.terminals) where tiers[entry.ref] == nil {
                tiers[entry.ref] = entry.priority(threadPins, activeFirst: activeFirst)
            }
            heldPriority = tiers
        }
    }

    /// Handoff: the hub compacts the conversation, or starts a successor session as a child. One request per session.
    private(set) var handingOff: Set<TerminalRef> = []
    struct HandoffReply: Decodable { var mode: String; var id: Int64? }
    func handoff(_ ref: TerminalRef) async throws -> HandoffReply? {
        guard handingOff.insert(ref).inserted else { return nil }
        defer { handingOff.remove(ref) }
        let r = try await HubClient(base: ref.hub).post(Paths.handoff(ref.id), json: [:], as: HandoffReply.self, timeout: 60)
        guard r.mode == "compact" || (r.mode == "successor" && r.id != nil) else { throw HubError("Unexpected reply from the hub: \(r.mode)") }
        await refresh()
        if r.mode == "successor", let id = r.id { reveal = TerminalRef(hub: ref.hub, id: id) }
        return r
    }

    /// Needs me: the sessions that wait for the owner, the longest wait first (every hub of the cluster).
    var needsQueue: [TerminalRef] { BrainHubCore.needsQueue(machines.flatMap { $0.terminals.flatMap(\.all) }) }

    var machineNames: [String] { machines.map(\.name) }

    func terminal(_ ref: TerminalRef) -> Terminal? {
        terminals.first { $0.hub == ref.hub && $0.terminal.id == ref.id }?.terminal
    }

    /// Order of the sidebar, for Cmd+1…9.
    /// The top-level rows, in sidebar order: ⌘1…9 and next/previous. Child sessions open from their parent's row.
    var orderedRefs: [TerminalRef] { orderedRefs(in: machines) }
    func orderedRefs(in machines: [Machine]) -> [TerminalRef] { machines.flatMap { $0.terminals.map(\.ref) } }
    /// The same rows in start order, for next/previous: a row that moves up does not change the cycle.
    var cycleRefs: [TerminalRef] { byStart(machines.flatMap(\.terminals)).map(\.ref) }
    /// Every row, child sessions too.
    var allRefs: [TerminalRef] { machines.flatMap { $0.terminals.flatMap(\.all).map(\.ref) } }

    /// The agent's state: the hub's answer. A hub that sends none (an older one) is read from its inbox and the bell.
    func state(_ ref: TerminalRef) -> AgentState {
        let t = terminal(ref)
        if let t, !t.isOpen { return .ended }
        if sessions[ref]?.ended == true { return .ended }
        if let s = t?.state { return s }
        return rang.contains(ref) || (inboxWaiting.contains(ref) && focused != ref) ? .waiting : .working
    }

    /// The row is marked and counted: the agent needs an answer, or it finished a turn you did not look at yet.
    func wantsYou(_ ref: TerminalRef) -> Bool {
        let s = state(ref)
        guard s == .waiting || s == .blocked else { return false }
        guard let t = terminal(ref), t.state != nil else { return true }
        return t.needsAnswer || !seen.contains(ref)
    }
    var waitingCount: Int { allRefs.filter(wantsYou).count }
    /// Ended terminals this app still holds: one "Ended" group, most recent first.
    var ended: [Machine.Entry] { endedSessions(terminals: terminals, keep: Set(sessions.keys), inputs: inputs) }

    /// When the owner last typed, pasted or sent to each terminal from this app. An older hub does not report input,
    /// so the sidebar order uses this too.
    private(set) var inputs: [TerminalRef: Date] = [:]

    /// At most once a second per terminal: every key would redraw the sidebar.
    func noteInput(_ ref: TerminalRef) {
        resumeReady[ref] = nil
        let now = Date()
        if let last = inputs[ref], now.timeIntervalSince(last) < 1 { return }
        inputs[ref] = now
    }

    /// The row's age and order time: the hub's activity and input, and this app's own input.
    func recent(_ ref: TerminalRef) -> Date? {
        terminal(ref).map { recentKey($0, input: inputs[ref]) }.flatMap { $0 == .distantPast ? nil : $0 }
    }

    /// The dot pulses red: the agent waits for you and you have not opened it since.
    func pulses(_ ref: TerminalRef) -> Bool {
        terminal(ref).map { Recency.pulses($0, opened: seen.contains(ref) || focused == ref) } ?? false
    }

    static let prefixOverrideKey = "tmux.prefixOverride"

    func loadKeys() {
        let conf = tmuxConfig()
        var t = KeyTable.load(conf?.text, source: conf?.path ?? "")
        if let text = UserDefaults.standard.string(forKey: Self.prefixOverrideKey), let k = Key(tmux: text) { t.overridePrefix(k) }
        (keys, keysFile) = (t, conf?.path)
    }

    /// The panes of the key window.
    var keyPanes: WindowPanes? {
        windows.removeAll { $0.value == nil }
        return windows.lazy.compactMap(\.value).first { $0.window != nil && $0.window === NSApp.keyWindow }
    }

    /// Opens a main window; set by the menu commands, which have SwiftUI's openWindow.
    @ObservationIgnored var openMain: (() -> Void)?

    /// Bring a terminal window forward from any state: hidden, minimised, or every window closed.
    func showMain() {
        NSApp.unhide(nil)
        NSApp.activate()
        let mains = windows.compactMap { $0.value?.window }
        if let w = mains.first(where: \.isVisible) ?? mains.first(where: \.isMiniaturized) {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        } else {
            openMain?()
        }
    }

    /// Cmd+W: dismiss a sheet, close the focused pane (its window with the last pane), or close the window in front.
    func closeCommand() {
        guard let key = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if key.sheetParent != nil {
            // SwiftUI sheets end through their Cancel button, which answers Escape.
            if let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: key.windowNumber,
                                          context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                key.sendEvent(esc)
            }
            return
        }
        if let panes = windows.compactMap(\.value).first(where: { $0.window === key }) { panes.requestClose() } else { key.performClose(nil) }
    }

    func updateBadge() {
        let n = waitingCount
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
    }

    // MARK: hubs

    func addHub(name: String, url: String) throws {
        var c = config
        try c.add(name: name, url: url)
        try save(c)
    }

    /// A hub's other addresses, separated by spaces, commas or new lines.
    func setAddresses(_ url: String, _ text: String) throws {
        var c = config
        try c.setAddresses(url, text)
        try save(c)
        Task { await HubRoutes.shared.probe(url) }
    }

    /// The address the selected hub is reached at now.
    var hubAddress: String? { hub.map { HubRoutes.shared.resolve($0) } }

    func removeHub(_ url: String) throws {
        var c = config
        c.remove(url)
        try save(c)
    }

    func selectHub(_ url: String) {
        var c = config
        c.select(url)
        try? save(c)
    }

    private func save(_ c: HubConfig) throws {
        try c.save(configPath)
        let switched = c.selected != config.selected
        config = c
        HubRoutes.shared.configure(c.hubs)
        if switched {
            terminals = []; live = []; nodes = nil; inboxWaiting = []; primed = false; loaded = false
            poll()
        }
    }

    // MARK: polling

    /// Refresh now, then every 4 seconds.
    func poll() {
        poller?.cancel()
        poller = Task { [weak self] in
            var probed = Date.distantPast
            while !Task.isCancelled {
                if Date().timeIntervalSince(probed) >= 30 { // which address of each hub is fastest now
                    probed = Date()
                    Updates.refreshRestart()
                    await HubRoutes.shared.probeAll()
                }
                await self?.refresh()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    func refresh() async {
        guard let client else { hubError = nil; loaded = true; return }
        do {
            async let n = client.clusterNodes()
            async let ts = client.get(Paths.terminals, as: [Terminal].self)
            async let ls = client.get(Paths.liveSessions, as: [LiveSession].self)
            let (nodes, mine, live) = try await (n, ts, ls)
            // Peers that run terminals of their own (most only answer search); a peer that fails is skipped.
            var all = mine.map { (hub: client.base, terminal: $0) }
            var waiting = Set<TerminalRef>()
            if mine.contains(where: { $0.state == nil }), let ib = try? await client.get(Paths.inbox, as: Inbox.self) {
                waiting.formUnion(ib.waitingTerminals.map { TerminalRef(hub: client.base, id: $0) })
            }
            guard client.base == hub else { return }
            if let nodes { rememberNodes(nodes, base: client.base) }
            for group in nodes?.terminalPeers ?? [] {
                guard let first = group.first else { continue }
                let base = config.hubs.first { nodeByURL[$0.url] == first.info.node }?.url ?? first.url
                for peer in group {
                    guard let pc = try? HubClient(base: peer.url),
                          let pts = try? await pc.get(Paths.terminals, as: [Terminal].self, timeout: 3) else { continue }
                    all += pts.map { (hub: base, terminal: $0) }
                    if pts.contains(where: { $0.state == nil }), let pib = try? await pc.get(Paths.inbox, as: Inbox.self, timeout: 3) {
                        waiting.formUnion(pib.waitingTerminals.map { TerminalRef(hub: base, id: $0) })
                    }
                    break // An empty list is also a successful answer from this node.
                }
            }
            guard client.base == hub else { return } // switched hubs meanwhile
            for base in Set(all.map(\.hub) + [client.base]) { Task { await self.loadAccounts(hub: base); await self.loadDeskView(hub: base) } } // peers' terminals too
            let fresh = waiting.subtracting(inboxWaiting)
            if !terminals.elementsEqual(all, by: { $0.hub == $1.hub && $0.terminal == $1.terminal }) { terminals = all }
            if self.live != live { self.live = live }
            if inboxWaiting != waiting { inboxWaiting = waiting }
            (self.nodes, hubError, loaded) = (nodes, nil, true)
            keepHeldKeys()
            let inFront = NSApp.isActive ? focused : nil
            for (hub, t) in all {
                let ref = TerminalRef(hub: hub, id: t.id)
                guard let s = t.state else { // an older hub: its inbox says who waits
                    if primed, fresh.contains(ref), sessions[ref] == nil { notify(ref) }
                    continue
                }
                let key = "\(s.rawValue)/\(t.askKind ?? "")/\(t.ask ?? "")" // a new question marks it again
                guard lastState.updateValue(key, forKey: ref) != key else { continue }
                if ref == inFront { seen.insert(ref) } else { seen.remove(ref) }
                if primed, ref != inFront, s == .waiting || s == .blocked { notify(ref) }
            }
            primed = true
            updateBadge()
            await followWorkspace(hubs: Set(all.map(\.hub)).union([client.base]))
            await resumeCompletedCLIs()
        } catch {
            guard client.base == hub else { return }
            hubError = error.localizedDescription
            loaded = true
        }
    }

    // MARK: agents steering the workspace

    /// The last workspace request applied, per hub (-1: not looked yet), and the pane state last reported.
    @ObservationIgnored private var workspaceSeq: [String: Int64] = [:]
    @ObservationIgnored private var reported: [String: String] = [:]

    /// Agents (the Brain MCP) ask a hub to open, focus or zoom its terminals in the open workspaces; this applies the
    /// requests in the key window (open and focus bring it forward) and tells each hub what the windows show.
    /// The terminal id is the asking hub's, so it never picks another hub's terminal with the same number.
    private func followWorkspace(hubs: Set<String>) async {
        for base in hubs {
            guard let c = try? HubClient(base: base),
                  let w = try? await c.get(Paths.workspace(since: max(workspaceSeq[base] ?? -1, 0)), as: WorkspaceUpdate.self, timeout: 3)
            else { continue }
            for i in w.pending(after: workspaceSeq[base] ?? -1, kind: "mac") {
                let panes = keyPanes ?? windows.lazy.compactMap(\.value).first
                switch i.action {
                case "open", "focus":
                    guard let id = i.terminal else { continue }
                    var open = terminal(TerminalRef(hub: base, id: id))?.isOpen
                    if open == nil { // just opened (a sign-in from Accounts): not in this poll's list yet
                        open = (try? await c.get(Paths.terminals, as: [Terminal].self, timeout: 3))?.first { $0.id == id }?.isOpen
                    }
                    guard open == true else { continue }
                    showMain()
                    (keyPanes ?? panes)?.show(TerminalRef(hub: base, id: id))
                case "zoom": if panes?.tree.zoomed == nil { panes?.tree.toggleZoom() }
                case "unzoom": if panes?.tree.zoomed != nil { panes?.tree.toggleZoom() }
                default: break // layouts are the web workspace's; here a window splits as you choose
                }
            }
            workspaceSeq[base] = w.seq
            // What the windows show of this hub's terminals.
            for (n, p) in windows.compactMap(\.value).enumerated() {
                let slots = p.tree.panes.compactMap { p.tree.terminals[$0] }.filter { $0.hub == base }.map(\.id)
                let focus = p.tree.focusedTerminal.flatMap { $0.hub == base ? $0.id : nil } ?? 0
                let state: [String: any Sendable] = ["client": "mac:\(n + 1)", "slots": slots, "focus": focus, "zoom": p.tree.zoomed != nil]
                let key = "\(base) \(n) \(slots) \(focus) \(p.tree.zoomed != nil)"
                guard reported["\(base) \(n)"] != key else { continue }
                reported["\(base) \(n)"] = key
                struct Empty: Decodable {}
                _ = try? await c.post(Paths.workspaceState, json: state, as: Empty.self, timeout: 3)
            }
        }
    }

    // MARK: terminals

    private var visibleTerminalRefs: Set<TerminalRef> {
        Set(windows.compactMap(\.value).filter(\.terminalsVisible).flatMap { $0.tree.visibleTerminals })
    }

    @ObservationIgnored private var visibility = TerminalVisibility()
    @ObservationIgnored private var expiry: Task<Void, Never>?

    func updateTerminalVisibility() {
        windows.removeAll { $0.value == nil }
        let shown = visibleTerminalRefs
        if shown != visibility.shown {
            expiry?.cancel()
            visibility.update(shown)
            if visibility.previous != nil {
                expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.visibility.expire()
                    self?.updateTerminalVisibility()
                }
            }
        }
        for (ref, session) in sessions where ref != visibility.previous {
            session.setActive(shown.contains(ref) && !showsText(ref))
        }
    }

    private(set) var textReloads: [TerminalRef: Int] = [:]

    func reconnect(_ ref: TerminalRef) {
        if showsText(ref) {
            textReloads[ref, default: 0] += 1
        } else {
            session(ref).reconnect()
        }
    }

    /// Text or Terminal, for each session that the person switched here.
    private var textChoice: [TerminalRef: Bool] = [:]
    /// Each hub's setting "On a computer, open as". A hub without Text pages has none.
    private var deskView: [String: String] = [:]
    @ObservationIgnored private var deskAsked: [String: Date] = [:]

    /// The selected hub has Text sessions, kits and instincts.
    var hubHasText: Bool { hub.map { deskView[$0] != nil } ?? false }

    func offersText(_ ref: TerminalRef) -> Bool { deskView[ref.hub] != nil && terminal(ref)?.provider != "shell" }

    func showsText(_ ref: TerminalRef) -> Bool {
        guard offersText(ref) else { return false }
        let d = UserDefaults.standard
        return textChoice[ref] ?? TextView.shows(chosen: d.object(forKey: "openAsText#\(ref.hub)") as? Bool, chosenFor: d.string(forKey: "openAsTextFor#\(ref.hub)"),
                                                 setting: deskView[ref.hub])
    }

    /// This session changes now; sessions that open later follow this choice.
    func toggleText(_ ref: TerminalRef) {
        guard offersText(ref) else { return }
        for open in windows.compactMap(\.value).flatMap({ $0.tree.terminals.values }) where textChoice[open] == nil { textChoice[open] = showsText(open) } // the other panes stay
        let text = !showsText(ref)
        textChoice[ref] = text
        UserDefaults.standard.set(text, forKey: "openAsText#\(ref.hub)")
        UserDefaults.standard.set(deskView[ref.hub], forKey: "openAsTextFor#\(ref.hub)")
        updateTerminalVisibility()
    }

    private func loadDeskView(hub base: String) async {
        if let at = deskAsked[base], Date().timeIntervalSince(at) < 60 { return }
        deskAsked[base] = Date()
        guard let prefs = try? await HubClient(base: base).get("/api/prefs", as: TextView.Prefs.self) else {
            deskAsked[base] = Date(timeIntervalSinceNow: -50) // the hub can be starting: ask again in 10 seconds
            return
        }
        guard prefs.setting != deskView[base] else { return }
        let defaults = UserDefaults.standard
        if let setting = prefs.setting, defaults.string(forKey: "openAsTextFor#\(base)") != setting {
            defaults.removeObject(forKey: "openAsText#\(base)")
            defaults.removeObject(forKey: "openAsTextFor#\(base)")
        }
        deskView[base] = prefs.setting
        textChoice = textChoice.filter { $0.key.hub != base } // a new setting counts for the open sessions too
        updateTerminalVisibility()
    }

    func session(_ ref: TerminalRef) -> TerminalSession {
        if let s = sessions[ref] { return s }
        let s = TerminalSession(ref: ref, model: self, active: false)
        sessions[ref] = s
        return s
    }

    /// The terminal rang the bell: its agent finished and waits for you.
    func bell(_ ref: TerminalRef) {
        let inFront = focused == ref && NSApp.isActive
        if inFront || terminal(ref)?.state != nil { return } // the hub says when this one waits
        rang.insert(ref)
        updateBadge()
        notify(ref)
    }

    func terminalHub(for host: String) throws -> String {
        guard let base = try peerBase(for: host) ?? hub else { throw HubError("Add a hub first (Settings).") }
        return base
    }

    func create(host: String, cli: CLI, path: String, title: String, account: String = "", category: String = "") async throws -> TerminalRef {
        guard let client else { throw HubError("Add a hub first (Settings).") }
        struct Created: Decodable { var id: Int64 }
        // A hub starts sessions only on its own machine: send a peer's machine to that peer.
        let target = try HubClient(base: terminalHub(for: host))
        AppDiagnostics.record("terminal_create_requested cli=\(cli.rawValue) account=\(account.isEmpty ? "default" : account) host=\(host) path=\(path)")
        let r = try await target.post(Paths.newTerminal, form: [("host", host), ("cli", cli.rawValue), ("path", path),
                                                                ("profile", account), ("category", category), ("format", "json")], as: Created.self)
        let ref = TerminalRef(hub: target.base, id: r.id)
        // The hub answers only the id: its terminal list tells which CLI it started.
        var shown: [Terminal] = []
        do { shown = try await target.get(Paths.terminals, as: [Terminal].self, timeout: 10) } catch {
            AppDiagnostics.record("terminal_create_unconfirmed id=\(r.id) error=\(error.localizedDescription)")
        }
        if let wrong = cli.mismatch(started: r.id, in: shown) {
            let got = shown.first { $0.id == r.id }?.provider ?? "unknown"
            AppDiagnostics.record("terminal_create_mismatch id=\(r.id) chose=\(cli.rawValue) started=\(got)")
            let outcome: String
            do {
                try await close(ref)
                outcome = "The app closed that terminal."
            } catch {
                AppDiagnostics.record("terminal_create_close_failed id=\(r.id) error=\(error.localizedDescription)")
                await refresh()
                outcome = "The app could not close it (\(error.localizedDescription)). Close terminal \(r.id)."
            }
            throw HubError(wrong + " " + outcome)
        }
        AppDiagnostics.record("terminal_created id=\(r.id) cli=\(cli.rawValue) host=\(host)")
        if !title.trimmingCharacters(in: .whitespaces).isEmpty { try? await postTitle(ref, to: title) }
        // The pane can open before the cluster refresh. File paste needs the host immediately.
        if client.base == hub, terminal(ref) == nil, let created = shown.first(where: { $0.id == ref.id }) {
            terminals.append((ref.hub, created))
        }
        Task { await refresh() }
        return ref
    }

    func rename(_ ref: TerminalRef, to title: String) async throws {
        try await postTitle(ref, to: title)
        await refresh()
    }

    private func postTitle(_ ref: TerminalRef, to title: String) async throws {
        struct Renamed: Decodable { var title: String }
        _ = try await HubClient(base: ref.hub).post(Paths.rename(ref.id), form: [("title", title)], as: Renamed.self)
    }

    func endElsewhere(_ session: LiveSession) async throws {
        guard let client else { throw HubError("Select a hub first.") }
        let key = "\(client.base)#\(session.id)"
        guard endingElsewhere.insert(key).inserted else { return }
        defer { endingElsewhere.remove(key) }
        struct Closed: Decodable {}
        AppDiagnostics.record("elsewhere_close_requested session=\(session.id)")
        do {
            _ = try await client.post("/api/sessions/\(session.id)/close", json: [:], as: Closed.self, timeout: 30)
            for _ in 0..<30 {
                let running = try await client.get(Paths.liveSessions, as: [LiveSession].self, timeout: 5)
                if !running.contains(where: { $0.id == session.id }) {
                    AppDiagnostics.record("elsewhere_close_confirmed session=\(session.id)")
                    await refresh()
                    return
                }
                try await Task.sleep(for: .seconds(1))
            }
            throw HubError("The stop was requested, but this session is still reported as running. Check its machine agent.")
        } catch {
            AppDiagnostics.record("elsewhere_close_failed session=\(session.id)")
            throw error
        }
    }

    /// `children: "end"` ends the whole subtree; the hub refuses a parent with live children without it.
    func close(_ ref: TerminalRef, children: String? = nil) async throws {
        // Claim before the first suspension, shared by every window and close entry point.
        guard closingTerminals.insert(ref).inserted else { return }
        // With children "end" the hub ends the whole subtree: those rows show "Closing…" and their panes go too.
        let ending = [ref] + (children == "end" ? descendants(of: ref, in: machines) : [])
        let claimed = [ref] + ending.dropFirst().filter { closingTerminals.insert($0).inserted } // another close may own some
        defer { claimed.forEach { closingTerminals.remove($0) } }
        AppDiagnostics.record("terminal_close_requested id=\(ref.id)")
        struct Ignored: Decodable {}
        _ = try await HubClient(base: ref.hub).post(Paths.close(ref.id), json: children.map { ["children": $0] } ?? [:], as: Ignored.self, timeout: 30)
        AppDiagnostics.record("terminal_close_confirmed id=\(ref.id)")
        for r in ending {
            for panes in windows.compactMap(\.value) { panes.tree.forget(r) }
            sessions[r]?.stop()
            sessions[r] = nil
        }
        await refresh()
    }

    /// The live sessions under ref, at every depth (on every hub of the cluster).
    func liveDescendants(_ ref: TerminalRef) -> Int { descendants(of: ref, in: machines).count }

    /// The session leaves its parent's tree: from now on ending the parent does not end it.
    func makeStandalone(_ ref: TerminalRef) async throws {
        struct Ignored: Decodable {}
        _ = try await HubClient(base: ref.hub).post(Paths.parent(ref.id), json: ["clear": true], as: Ignored.self, timeout: 30)
        await refresh()
    }

    /// Restart a live terminal's CLI in the same terminal; it continues its conversation.
    func restart(_ ref: TerminalRef) async throws {
        struct Ignored: Decodable {}
        _ = try await HubClient(base: ref.hub).post(Paths.restart(ref.id), json: [:], as: Ignored.self, timeout: 30)
        await refresh()
    }

    /// Continue a conversation in a new terminal (the hub forks it when it can).
    func continueSession(_ hit: SessionHit) async throws -> TerminalRef {
        guard let client else { throw HubError("Add a hub first (Settings).") }
        let reply = try await client.post(hit.continueURL, json: ["mode": "auto"], as: OpenedTerminal.self)
        return try await opened(reply, hub: client.base)
    }

    func startThread(_ ref: TerminalRef, source: Terminal, provider: String, title: String, fork: Bool, worktree: String) async throws -> TerminalRef {
        guard let started = source.started else { throw HubError("Refresh the parent session first.") }
        let reply = try await HubClient(base: ref.hub).post("/api/terminals/\(ref.id)/thread",
            json: ["started": started, "provider": provider, "title": title,
                   "fork": fork, "worktree": worktree, "session": source.sessionId ?? 0], as: OpenedTerminal.self, timeout: 30)
        return try await opened(reply, hub: ref.hub)
    }

    func continueLive(_ s: LiveSession) async throws -> TerminalRef {
        guard let client else { throw HubError("Add a hub first (Settings).") }
        let reply = try await client.post(Paths.continueSession(s.id), json: ["mode": "auto"], as: OpenedTerminal.self)
        return try await opened(reply, hub: client.base)
    }

    /// The peer hub that runs `node`, or nil for this hub's own machine (see `ClusterNodes.peerURL`).
    /// Show a page of the hub at `base` (a peer hub too) in the key window.
    func showHubPage(_ path: String, hub base: String) {
        let base = HubRoutes.shared.resolve(base)
        if let url = try? HubURL.join(base, path) { hubPage = HubPageRequest(base: base, url: url) }
    }

    /// Show a page of the hub that holds `machine`: a peer's machine is a peer hub's.
    func showHubPage(_ path: String, machine: String) {
        guard let base = (try? peerBase(for: machine)) ?? client?.base else { return }
        showHubPage(path, hub: base)
    }

    func peerBase(for node: String) throws -> String? { try nodes?.peerURL(for: node).map(HubURL.validate) }

    /// Move a conversation to another machine. A peer's session is moved by the peer that holds its copy.
    func move(_ hit: SessionHit, to machine: String, closeSource: Bool) async throws -> TerminalRef {
        guard let client else { throw HubError("Add a hub first (Settings).") }
        let base = try peerBase(for: hit.node) ?? client.base
        let reply = try await HubClient(base: base).post(Paths.move(hit.id), json: ["to": machine, "close_source": closeSource],
                                                         as: OpenedTerminal.self)
        return try await opened(reply, hub: base)
    }

    /// Move a terminal's conversation to another machine. Its hub runs the move as a job (it goes on if the app
    /// quits); this follows the phases. Returns the new terminal; on a failure the old one still runs. A clone forks
    /// the conversation there and keeps the source.
    func migrate(_ ref: TerminalRef, to machine: String, clone: Bool = false, destinationPath: String = "", pinPath: Bool = false, withoutFolder: Bool = false, account: String? = nil) async throws -> TerminalRef? {
        struct Started: Decodable { var job: String }
        let c = try HubClient(base: ref.hub)
        let started: Started
        do {
            var body: [String: any Sendable] = clone ? ["to": machine, "clone": true] : ["to": machine, "close_source": true]
            if !destinationPath.isEmpty { body["destination_path"] = destinationPath; body["pin_path"] = pinPath }
            if withoutFolder { body["without_folder"] = true }
            if let account { body["account"] = account } // another login on the same machine takes it over
            started = try await c.post(Paths.migrate(ref.id), json: body, as: Started.self, timeout: 30)
        } catch let e as HubError where e.message.contains("404") || e.message.contains("405") {
            throw HubError("This hub can't move terminals yet: update the hub.")
        }
        defer { Task { try? await Task.sleep(for: .seconds(20)); self.migrations[ref] = nil } }
        var misses = 0
        while true {
            do {
                let m = try await c.get(Paths.migration(started.job), as: Migration.self)
                migrations[ref] = m
                misses = 0
                if m.done {
                    await refresh()
                    if let e = m.error { throw HubError("\(clone ? "Clone" : "Move") failed: \(e). The terminal still runs where it was.") }
                    guard let dest = m.dest else { return nil }
                    guard let node = m.destHub else { return TerminalRef(hub: ref.hub, id: dest) }
                    return terminalRef(node: node, id: dest, home: client?.base, nodes: nodes)
                }
            } catch let e as HubError where e.message.hasPrefix("Move failed") || e.message.hasPrefix("Clone failed") {
                throw e
            } catch {
                misses += 1 // the hub restarting or the network blinking: the job goes on there
                if misses > 30 { throw HubError("Lost track of the move: check the hub's terminals.") }
            }
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func opened(_ reply: OpenedTerminal, hub: String) async throws -> TerminalRef {
        guard let ref = openedTerminalRef(reply, hub: hub, home: client?.base, nodes: nodes) else { throw HubError("The hub did not say which terminal it opened.") }
        await refresh()
        return ref
    }

    // MARK: notifications

    nonisolated static var canNotify: Bool { Bundle.main.bundleIdentifier != nil }

    func requestNotifications() {
        guard Self.canNotify else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = NotificationDelegate.shared
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [], textInputButtonTitle: "Send",
                                                  textInputPlaceholder: "Type an answer for the agent")
        c.setNotificationCategories([UNNotificationCategory(identifier: "ask", actions: [reply], intentIdentifiers: [])])
        c.requestAuthorization(options: [.alert, .sound, .badge]) { granted, err in
            if !granted { NSLog("Brain Hub: notifications are not allowed (%@)", err?.localizedDescription ?? "turned off in System Settings") }
        }
    }

    private func notify(_ ref: TerminalRef) {
        guard Self.canNotify else { return }
        NSApp.requestUserAttention(.informationalRequest)
        let t = terminal(ref)
        let content = UNMutableNotificationContent()
        content.title = (t?.title.isEmpty == false ? t!.title : t?.cli) ?? "Terminal \(ref.id)"
        content.subtitle = Self.headline(t) + (t.map { " · \($0.host)" } ?? "")
        content.body = t?.ask ?? t?.fix ?? ""
        content.categoryIdentifier = "ask"
        content.sound = .default
        content.userInfo = ["hub": ref.hub, "id": ref.id]
        let req = UNNotificationRequest(identifier: "\(ref.hub)#\(ref.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in if let err { NSLog("Brain Hub: notification failed: %@", err.localizedDescription) } }
    }
}

extension AppModel {
    /// Why a terminal wants you, in two or three words.
    static func headline(_ t: Terminal?) -> String {
        switch (t?.state, t?.askKind) {
        case (.blocked, _): t?.quotaMark() == nil ? "Blocked" : "Out of quota"
        case (_, "question"): "Needs an answer"
        case (_, "error"): "Stopped on an error"
        case (_, "done"): "Finished its turn"
        default: "Waiting for you"
        }
    }

    /// Type text into a terminal and press Enter (the reply to a notification).
    func send(_ text: String, to ref: TerminalRef) async {
        struct OK: Decodable {}
        do {
            _ = try await HubClient(base: ref.hub).post(Paths.send(ref.id), json: ["text": text, "keys": ["Enter"], "user_reply": true], as: OK.self)
            noteInput(ref) // only input the hub took moves the row
            await refresh()
        } catch { NSLog("Brain Hub: reply failed: %@", error.localizedDescription) }
    }
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let hub = info["hub"] as? String, let id = (info["id"] as? NSNumber)?.int64Value else { return }
        let ref = TerminalRef(hub: hub, id: id)
        if let typed = response as? UNTextInputNotificationResponse {
            await AppModel.shared.send(typed.userText, to: ref)
            return
        }
        await MainActor.run {
            NSApp.activate()
            AppModel.shared.reveal = ref
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }
}

/// A hub page to show in a window, and the hub it belongs to. Each request is new, so a repeat one is seen too.
struct HubPageRequest: Equatable {
    var base: String
    var url: URL
    var id = UUID()
}

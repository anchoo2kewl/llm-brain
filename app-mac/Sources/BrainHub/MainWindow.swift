import AppKit
import BrainHubCore
import SwiftUI
import WebKit

/// What the menu commands act on: the key window.
struct WindowActions {
    var newTerminal: () -> Void
    var search: () -> Void
    var needsMe: () -> Void
    var select: (Int) -> Void
    var selected: TerminalRef?
    var rename: () -> Void
    var close: () -> Void
    var reconnect: () -> Void
    var pane: (PaneAction) -> Void
    var paneCount: Int
}

struct WindowActionsKey: FocusedValueKey { typealias Value = WindowActions }

extension FocusedValues {
    var windowActions: WindowActions? {
        get { self[WindowActionsKey.self] }
        set { self[WindowActionsKey.self] = newValue }
    }
}

/// SwiftUI's `State` property wrapper. In the macOS 27 SDK, `@State` resolves to a macro whose plugin ships only with
/// Xcode; this name reaches the wrapper, so the app also builds with the Command Line Tools alone.
typealias ViewState<Value> = SwiftUI.State<Value>

/// One window: machines and their terminals on the left, the window's panes on the right (one pane until you split).
struct MainWindow: View {
    /// The window's value: the terminal in the focused pane, so a reopened window shows it again.
    @Binding var selection: TerminalRef?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var active
    private var model: AppModel { AppModel.shared }
    @ViewState private var panes = WindowPanes()
    @ViewState private var renaming: TerminalRef?
    @ViewState private var newTitle = ""
    /// The terminal the end question is about, and the child count it showed: the action ends only what the owner
    /// confirmed. One value, so the question and the count never disagree.
    @ViewState private var closing: (ref: TerminalRef, children: Int)?
    @ViewState private var failure: String?
    @SceneStorage("layout") private var layout = WindowLayout.terminal
    @ViewState private var web = WKWebView()
    /// The hub whose page the window shows, when a menu opened a peer hub's page; nil: the selected hub.
    @ViewState private var pageHub: String?
    @ViewState private var pageRequest: HubPageRequest?
    @ViewState private var pageLoads = PageLoads()

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: Binding(get: { panes.tree.focusedTerminal }, set: { if let r = $0 { panes.show(r) } }),
                    rename: startRename, close: ask, end: end, openInWindow: { openWindow(value: $0) }, failure: $failure)
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 400)
        } detail: {
            switch (layout, (pageHub ?? model.hubAddress).flatMap(URL.init(string:))) {
            case (.hub, let url?): HubPage(web: web, url: url, request: pageRequest, loads: pageLoads)
            case (.both, let url?): HSplitView { HubPage(web: web, url: url, request: pageRequest, loads: pageLoads); PaneTreeView(panes: panes) }
            default: PaneTreeView(panes: panes)
            }
        }
        .background(WindowReader { w in panes.window = w })
        .font(.appBody)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Show", selection: $layout) {
                    ForEach(WindowLayout.allCases, id: \.self) { l in
                        Label(l.title, systemImage: l.icon).help("Show \(l == .both ? "the hub and the terminal" : "the " + l.title.lowercased())")
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .disabled(model.hub == nil)
            }
            if let v = model.restartVersion {
                ToolbarItem {
                    Button { Updates.restart() } label: { UpdateSign(title: "Restart to Update", icon: "arrow.clockwise.circle.fill", color: .green) }
                        .help("Restart to Update. Version \(v) is installed. \(Updates.restartNote)")
                }
            } else if let v = model.availableVersion {
                ToolbarItem {
                    Button { Updates.check(manual: true) } label: { UpdateSign(title: "Update Available", icon: "arrow.down.circle.fill", color: .accentColor) }
                        .help("Version \(v) is available. Click to download and install it. \(Updates.restartNote)")
                }
            }
            ToolbarItemGroup {
                if model.config.hubs.count > 1 {
                    Menu {
                        ForEach(model.config.hubs) { h in
                            Button { model.selectHub(h.url); panes.tree = PaneTree() } label: {
                                if h.url == model.hub { Label(h.name, systemImage: "checkmark") } else { Text(h.name) }
                            }
                        }
                    } label: { Label(model.config.selectedHub?.name ?? "Hub", systemImage: "server.rack") }
                        .help("Switch hub")
                }
                Menu {
                    if let base = model.hub {
                        Button("Hub Settings…") { model.showHubPage("/settings", hub: base) }
                        Button("Conversation…") { model.showHubPage("/settings#conversation", hub: base) }.disabled(!model.hubHasText)
                        Button("ECC and Token Use…") { model.showHubPage("/kits", hub: base) }.disabled(!model.hubHasText)
                        Button("Instincts…") { model.showHubPage("/instincts", hub: base) }.disabled(!model.hubHasText)
                        Button("Clients and Updates…") { model.showHubPage("/clients", hub: base) }
                        Divider()
                    }
                    SettingsLink { Text("Mac Settings…") }
                } label: { Label("Settings", systemImage: "gearshape") }
                .menuIndicator(.hidden)
                .help("Hub and Mac settings")
                Button { panes.perform(.split(.horizontal)) } label: { Label("Split", systemImage: "rectangle.split.2x1") }
                    .help("Split the pane (⌘D, or \(model.keys.prefix.description) then a split key)")
                Button { panes.showSearch = true } label: { Label("Search", systemImage: "magnifyingglass") }
                    .help("Search conversations across the cluster (⌘K)")
                Button { panes.showNew = true } label: { Label("New Terminal", systemImage: "plus") }
                    .help("New terminal (⌘T)")
                    .disabled(model.hub == nil)
            }
        }
        .sheet(isPresented: Binding(get: { panes.showNew }, set: { panes.showNew = $0 })) { NewTerminalSheet { panes.show($0) } }
        .sheet(isPresented: Binding(get: { panes.showSearch }, set: { panes.showSearch = $0 })) { SearchPalette { panes.show($0) } }
        .alert("Rename terminal", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Rename") {
                guard let ref = renaming else { return }
                let title = newTitle
                Task { do { try await model.rename(ref, to: title) } catch { failure = error.localizedDescription } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(endQuestion, isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button((closing?.children ?? 0) > 0 ? "End All" : "End Terminal", role: .destructive) {
                if let c = closing { endNow(c.ref, children: c.children > 0 ? "end" : nil) }
            }
        } message: { Text((closing?.children ?? 0) > 0 ? "Their processes stop on their machines." : "The process in it stops on its machine.") }
        .confirmationDialog("Close this pane?", isPresented: Binding(get: { panes.confirmClose }, set: { panes.confirmClose = $0 })) {
            Button("Close Pane") { panes.closeNow() }.keyboardShortcut(.defaultAction)
        } message: { Text("Its agent is still working. The terminal keeps running on its machine; open it again from the sidebar.") }
        .alert("Something went wrong", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
        .focusedSceneValue(\.windowActions, actions)
        .onAppear {
            model.windows.removeAll { $0.value == nil || $0.value === panes }
            model.windows.append(WeakPanes(value: panes))
            panes.terminalsVisible = layout != .hub
            if let s = selection, panes.tree.focusedTerminal == nil { panes.show(s) }
            model.updateTerminalVisibility()
        }
        .onDisappear {
            model.windows.removeAll { $0.value == nil || $0.value === panes }
            model.updateTerminalVisibility()
        }
        .onChange(of: panes.tree.visibleTerminals) { model.updateTerminalVisibility() }
        .onChange(of: layout) {
            panes.terminalsVisible = layout != .hub
            model.updateTerminalVisibility()
        }
        .onChange(of: panes.tree.focusedTerminal) {
            selection = panes.tree.focusedTerminal
            if layout == .hub, panes.tree.focusedTerminal != nil { layout = .terminal } // a chosen terminal comes into view
            focus()
        }
        .onChange(of: active, initial: true) { focus() }
        .onChange(of: model.hubPage) {
            guard let page = model.hubPage, active == .key else { return }
            model.hubPage = nil
            (pageHub, pageRequest) = (page.base, page)
            if layout == .terminal { layout = .hub } // Both already shows the page
        }
        .onChange(of: model.hub) { pageHub = nil }
        .onChange(of: model.reveal) {
            guard let ref = model.reveal, active == .key else { return }
            panes.show(ref)
            model.reveal = nil
        }
    }

    private var actions: WindowActions {
        let current = panes.tree.focusedTerminal
        return WindowActions(
            newTerminal: { if model.hub != nil { panes.showNew = true } },
            search: { panes.showSearch = true },
            needsMe: { if let r = nextNeeds(model.needsQueue, current: current) { panes.show(r) } },
            select: { i in let refs = model.orderedRefs; if i < refs.count { panes.show(refs[i]) } },
            selected: current,
            rename: { if let s = current { startRename(s) } },
            close: { if let s = current { ask(s) } },
            reconnect: { if let s = current { model.reconnect(s) } },
            pane: { panes.perform($0) },
            paneCount: panes.tree.panes.count)
    }

    /// End a terminal: its pane closes here and its CLI stops on its machine. A parent ends with its whole subtree,
    /// after one question.
    private func end(_ ref: TerminalRef) {
        if model.liveDescendants(ref) > 0 { ask(ref) } else { endNow(ref) }
    }

    /// Ask before ending: the question names the child sessions that end too.
    private func ask(_ ref: TerminalRef) { closing = (ref, model.liveDescendants(ref)) }

    private func endNow(_ ref: TerminalRef, children: String? = nil) {
        Task { do { try await model.close(ref, children: children) } catch { failure = error.localizedDescription } }
    }

    private var endQuestion: String {
        guard let c = closing, c.children > 0 else { return "End this terminal?" }
        let (ref, n) = (c.ref, c.children)
        let name = model.terminal(ref).map(TerminalRow.name) ?? "this terminal"
        return "End \(name) and its \(n) child session\(n == 1 ? "" : "s")?"
    }

    private func startRename(_ ref: TerminalRef) {
        newTitle = model.terminal(ref)?.title ?? ""
        renaming = ref
    }

    private func focus() {
        if active == .key { model.focused = panes.tree.focusedTerminal }
    }

    private var title: String {
        guard let ref = panes.tree.focusedTerminal else { return "Brain Hub" }
        guard let t = model.terminal(ref) else { return "Terminal \(ref.id)" }
        return t.title.isEmpty ? t.cli : t.title
    }

    private var subtitle: String {
        guard let ref = panes.tree.focusedTerminal, let t = model.terminal(ref) else { return "" }
        // The session's summary lives here, not in its sidebar row.
        let state = model.state(ref)
        if state == .waiting || state == .blocked, let ask = [t.ask, t.fix].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            return "\(AppModel.headline(t)): \(ask)"
        }
        return [SessionLabel(t).meta, t.host, t.cwd].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct Sidebar: View {
    @Binding var selection: TerminalRef?
    var rename: (TerminalRef) -> Void
    var close: (TerminalRef) -> Void
    var end: (TerminalRef) -> Void
    var openInWindow: (TerminalRef) -> Void
    @Binding var failure: String?
    @ViewState private var expanded: Set<TerminalRef> = []
    /// Parents whose child sessions show. Collapsed by default; kept across restarts.
    @AppStorage("sidebar.treeOpen") private var treeOpenStore = ""
    @AppStorage("sidebar.endedOpen") private var endedOpen = false
    private var treeOpen: Set<TerminalRef> {
        get { Set((try? JSONDecoder().decode([TerminalRef].self, from: Data(treeOpenStore.utf8))) ?? []) }
        nonmutating set { treeOpenStore = String(decoding: (try? JSONEncoder().encode(Array(newValue))) ?? Data(), as: UTF8.self) }
    }
    @ViewState private var draggingOverSidebar = false
    @ViewState private var sidebarID = UUID()
    private var model: AppModel { AppModel.shared }

    /// The rows to show: each top-level session, then its open children (and theirs), one level deeper each.
    private func visible(_ entries: [Machine.Entry], open: Set<TerminalRef>, depth: Int = 0, parent: TerminalRef? = nil, parentHub: String? = nil) -> [TreeRow] {
        entries.flatMap { e -> [TreeRow] in
            let other = depth > 0 && e.terminal.hubNode != parentHub ? e.terminal.hubNode : nil
            let row = TreeRow(entry: e, depth: depth, parent: parent, otherHub: other)
            return [row] + (open.contains(e.ref) ? visible(e.children, open: open, depth: depth + 1, parent: e.ref, parentHub: e.terminal.hubNode) : [])
        }
    }

    /// The parents above a session in the tree.
    private func ancestors(of ref: TerminalRef) -> Set<TerminalRef> {
        func walk(_ e: Machine.Entry, _ path: [TerminalRef]) -> [TerminalRef]? {
            if e.ref == ref { return path }
            for c in e.children { if let p = walk(c, path + [e.ref]) { return p } }
            return nil
        }
        for e in model.machines.flatMap(\.terminals) { if let p = walk(e, []) { return Set(p) } }
        return []
    }

    /// Forget open parents that are gone, only after a good refresh: an outage must not clear the saved state.
    private func forgetGoneParents() {
        guard model.loaded, model.hubError == nil else { return }
        let kept = treeOpen.intersection(model.allRefs)
        if kept != treeOpen { treeOpen = kept }
    }

    private func toggleTree(_ ref: TerminalRef) {
        var open = treeOpen
        if open.contains(ref) { open.remove(ref) } else { open.insert(ref) }
        treeOpen = open
    }

    private func setTree(_ ref: TerminalRef?, open: Bool) -> KeyPress.Result {
        guard let ref, let e = model.machines.flatMap({ $0.terminals.flatMap(\.all) }).first(where: { $0.ref == ref }),
              !e.children.isEmpty, treeOpen.contains(ref) != open else { return .ignored }
        toggleTree(ref)
        return .handled
    }

    var body: some View {
        let machines = model.machines
        let ended = model.ended
        let treeOpen = self.treeOpen // decoded once per render
        ScrollViewReader { proxy in
        List(selection: $selection) {
            if let err = model.hubError {
                Label { Text("Hub offline: \(err)").font(.callout) } icon: { Image(systemName: "wifi.exclamationmark").foregroundStyle(.red) }
            }
            let index = Dictionary(uniqueKeysWithValues: model.orderedRefs(in: machines).enumerated().map { ($1, $0) })
            ForEach(machines) { m in
                Section {
                    if m.terminals.isEmpty && m.elsewhere.isEmpty {
                        Text("No open terminals").foregroundStyle(.secondary).font(.callout)
                            .onDrop(of: [.utf8PlainText, .plainText], isTargeted: nil) { dropped($0, on: m.name) }
                    }
                    ForEach(visible(m.terminals, open: treeOpen), id: \.entry.ref) { row in
                        let e = row.entry
                        TerminalRow(ref: e.ref, terminal: e.terminal, number: index[e.ref], selected: selection == e.ref, expanded: $expanded,
                                    pinned: row.depth == 0 && e.pinKey.map(model.threadPins.contains) == true,
                                    tree: .init(depth: row.depth, children: e.children.count, open: treeOpen.contains(e.ref),
                                                hub: row.otherHub, toggle: { toggleTree(e.ref) }, roll: e.children.isEmpty ? nil : Rollup(e)),
                                    end: { end(e.ref) })
                            .tag(e.ref)
                            .id(e.ref)
                            .itemProvider { NSItemProvider(object: e.ref.dragText as NSString) }
                            .contextMenu {
                                if selection != e.ref { // the selected row always shows its details
                                    Button(expanded.contains(e.ref) ? "Hide Details" : "Show Details") {
                                        if expanded.contains(e.ref) { expanded.remove(e.ref) } else { expanded.insert(e.ref) }
                                    }
                                }
                                MoveMenus(ref: e.ref, go: { n, clone in migrate(e.ref, to: n, clone: clone) }, account: { moveToAccount(e.ref, $0) })
                                if row.depth == 0, let pinKey = e.pinKey {
                                    Button(model.threadPins.contains(pinKey) ? "Unpin Thread" : "Pin Thread") { model.togglePin(pinKey) }
                                }
                                Toggle("Active Threads First", isOn: Binding(get: { model.activeFirst }, set: { model.activeFirst = $0 }))
                                if e.terminal.canStartThread {
                                    Menu("New Thread") {
                                        ForEach([CLI.codex, .claude, .antigravity]) { cli in
                                            Button(cli.label + "…") { startThread(e, provider: cli.rawValue, fork: false) }
                                        }
                                    }
                                    if e.terminal.canForkThread {
                                        Button("Fork Conversation…") { startThread(e, provider: e.terminal.provider, fork: true) }
                                    }
                                }
                                if let parent = row.parent {
                                    Button("Go to Parent") {
                                        selection = parent
                                        proxy.scrollTo(parent)
                                    }
                                }
                                Button("Open in New Window") { openInWindow(e.ref) }
                                Button("Rename…") { rename(e.ref) }
                                if let link = HubURL.sessionLink(e.ref.id, addresses: HubRoutes.shared.addresses(e.ref.hub)) {
                                    Button("Copy Private Session Link") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(link.absoluteString, forType: .string)
                                    }
                                    .help("Only for people who already have access to this entire Hub.")
                                }
                                Button("Copy Reference") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(e.terminal.reference, forType: .string)
                                }
                                if e.terminal.isOpen, (e.terminal.parentId ?? 0) > 0 { Button("Make Standalone") { standalone(e.ref) } }
                                if e.terminal.status == "live" {
                                    let paused = e.terminal.paused == true
                                    if paused && e.terminal.pauseUnconfirmed == true && e.terminal.parentPaused != true {
                                        Button("Retry Pause") {
                                            Task { do { try await model.setPause(e.ref, paused: true) } catch { failure = error.localizedDescription } }
                                        }.disabled(model.changingPause.contains(e.ref))
                                    }
                                    Button(paused ? "Resume Session and Children" : "Pause Session and Children") {
                                        Task { do { try await model.setPause(e.ref, paused: !paused) } catch { failure = error.localizedDescription } }
                                    }
                                    .disabled(e.terminal.parentPaused == true || model.changingPause.contains(e.ref))
                                }
                                if e.terminal.canRestart && e.terminal.paused != true && e.terminal.pauseUnconfirmed != true {
                                    if CLIResume.canUpdate(e.terminal) {
                                        let cli = e.terminal.provider == "antigravity" ? "agy" : e.terminal.cli
                                        Button("Update \(cli) and Resume After Turn") {
                                            Task { do { try await model.updateCLI(e.ref) } catch { failure = error.localizedDescription } }
                                        }
                                        .disabled(model.updatingCLIs.contains(e.ref) || model.cliResumes.contains(e.ref))
                                    }
                                    Button("CLI Updates…") { model.showHubPage("/settings/updates", hub: e.ref.hub) }
                                    if !model.updatingCLIs.contains(e.ref) && (CLIResume.supported(e.terminal) || model.cliResumes.contains(e.ref)) {
                                        Button(model.cliResumes.contains(e.ref) ? "Cancel Resume After Turn" : "Resume Latest CLI After Turn") {
                                            model.toggleCLIResume(e.ref)
                                        }
                                    }
                                    Button("Restart CLI…") { restart(e.ref) }
                                }
                                Divider()
                                Button(model.closingTerminals.contains(e.ref) ? "Closing…" : "End Terminal…", role: .destructive) { close(e.ref) }
                                    .disabled(model.closingTerminals.contains(e.ref))
                            }
                    }
                    // A row dragged here from another machine's section moves (⌥: clones) the terminal here.
                    .onInsert(of: [.utf8PlainText, .plainText]) { _, providers in _ = dropped(providers, on: m.name) }
                    if !m.elsewhere.isEmpty {
                        DisclosureGroup("Running elsewhere (\(m.elsewhere.count))") {
                            Button(model.endingElsewhere.isEmpty ? "End All Running Elsewhere" : "Closing sessions…", role: .destructive) { endElsewhere(m.elsewhere) }
                                .buttonStyle(.bordered).tint(.red).controlSize(.large)
                                .disabled(!model.endingElsewhere.isEmpty)
                            ForEach(m.elsewhere) { s in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(s.title.split(separator: "\n").first.map(String.init) ?? s.cli).lineLimit(1)
                                        Text("\(s.cli) · \(s.cwd)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    SessionCloseButton(closing: model.endingElsewhere.contains("\(model.hub ?? "")#\(s.id)")) { endElsewhere([s]) }
                                    .help("End this session on its machine")
                                    .accessibilityLabel("End session")
                                    .disabled(model.endingElsewhere.contains("\(model.hub ?? "")#\(s.id)"))
                                }
                                .contextMenu {
                                    Button("Continue in a Terminal") { continueLive(s) }
                                    Button("End Session", role: .destructive) { endElsewhere([s]) }
                                        .disabled(model.endingElsewhere.contains("\(model.hub ?? "")#\(s.id)"))
                                }
                                .onTapGesture(count: 2) { continueLive(s) }
                                .help("Double-click to continue this conversation in a hub terminal")
                            }
                        }
                    }
                } header: {
                    Text(model.machineLabel(m.name).uppercased()).font(.appCaption2).tracking(0.5).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .help("Drop a terminal here to move its conversation to \(model.machineLabel(m.name))")
                        .onDrop(of: [.utf8PlainText, .plainText], isTargeted: nil) { dropped($0, on: m.name) }
                }
            }
            // Ended and failed sessions leave the live list: one collapsed section at the bottom.
            if !ended.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $endedOpen) {
                        ForEach(ended) { e in
                            TerminalRow(ref: e.ref, terminal: e.terminal, number: nil, selected: selection == e.ref, expanded: $expanded, end: nil)
                                .tag(e.ref)
                                .id(e.ref)
                                .contextMenu {
                                    if selection != e.ref {
                                        Button(expanded.contains(e.ref) ? "Hide Details" : "Show Details") {
                                            if expanded.contains(e.ref) { expanded.remove(e.ref) } else { expanded.insert(e.ref) }
                                        }
                                    }
                                    Button("Continue") { continueEnded(e.ref) }.disabled(model.continuing.contains(e.ref))
                                    // The Continue page of the terminal's own hub picks the agent.
                                    Button("Continue with a Message or Another Agent…") { model.showHubPage(Paths.continueTerminal(e.ref.id), hub: e.ref.hub) }
                                }
                        }
                    } label: {
                        Text("Ended (\(ended.count))").font(.appCaption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        // The order follows activity at once; the selected row stays selected and in view.
        .onChange(of: model.allRefs) {
            if let s = selection { proxy.scrollTo(s) }
            forgetGoneParents()
        }
        // A row that moves glides to its new place (no motion with Reduce Motion).
        .animation(SessionStyle.move, value: model.allRefs)
        // A child picked elsewhere (⌘K, a notification): open its parents so its row shows, then show it.
        .onChange(of: selection) {
            guard let s = selection else { return }
            let path = ancestors(of: s)
            if !path.isSubset(of: self.treeOpen) { self.treeOpen = self.treeOpen.union(path) }
            proxy.scrollTo(s)
        }
        .overlay {
            if !model.loaded { ProgressView("Connecting to the hub…").font(.appCaption) }
        }
        }
        // Right opens a parent's child sessions, Left closes them.
        .onKeyPress(.rightArrow) { setTree(selection, open: true) }
        .onKeyPress(.leftArrow) { setTree(selection, open: false) }
        .onDrop(of: [.utf8PlainText, .plainText], isTargeted: $draggingOverSidebar) { _ in false }
        .onHover { model.hold($0, by: sidebarID) } // Hold my place
        .onDisappear { model.hold(false, by: sidebarID) }
        .safeAreaInset(edge: .top) { NeedsBar { if let r = nextNeeds(model.needsQueue, current: selection) { selection = r } } }
        .safeAreaInset(edge: .bottom) {
            if draggingOverSidebar {
                MachineDropPanel { ref, n, clone in migrate(ref, to: n, clone: clone) }
            }
        }
    }

    /// A row dropped on another machine moves there; a child dropped on its own machine goes to the top level.
    private func dropped(_ providers: [NSItemProvider], on machine: String) -> Bool {
        AppModel.droppedRef(providers) { ref in
            guard let t = model.terminal(ref) else { return }
            if t.host != machine { migrate(ref, to: machine, clone: AppModel.cloneModifier) } else if t.isOpen, (t.parentId ?? 0) > 0 { standalone(ref) }
        }
    }

    /// Restart a frozen (or out-of-quota) CLI. It stops a running turn, so ask first.
    private func restart(_ ref: TerminalRef) {
        let alert = NSAlert()
        alert.messageText = "Restart \(model.terminal(ref).map(TerminalRow.name) ?? "the CLI")?"
        alert.informativeText = "The CLI stops and starts again in the same terminal, and continues its conversation. A running turn stops."
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { do { try await model.restart(ref) } catch { failure = error.localizedDescription } }
    }

    private func startThread(_ entry: Machine.Entry, provider: String, fork: Bool) {
        let alert = NSAlert()
        alert.messageText = fork ? "Fork conversation" : "New thread with " + (CLI(rawValue: provider)?.label ?? provider)
        let context = fork ? "Copy the conversation into an independent thread." : "Start with an empty conversation."
        alert.informativeText = context + "\nShared folder: " + entry.terminal.cwd
        if !fork { alert.informativeText += "\nA new worktree starts from the last commit. It excludes uncommitted edits." }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 25))
        field.placeholderString = "Thread name"
        field.setAccessibilityLabel("Thread name")
        let background = NSButton(checkboxWithTitle: "Open in background", target: nil, action: nil)
        let separate = NSButton(checkboxWithTitle: "Use a new Git worktree and branch", target: nil, action: nil)
        let stack = NSStackView(views: [field, background])
        if !fork { stack.addArrangedSubview(separate) }
        stack.orientation = .vertical
        stack.alignment = .leading
        field.widthAnchor.constraint(equalToConstant: 320).isActive = true
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: fork ? "Fork" : "Start")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty ? (fork ? "Fork" : "Thread") + " · " + String(TerminalRow.name(entry.terminal).prefix(90)) : name
        let worktree = separate.state == .on ? "thread-" + String(UUID().uuidString.prefix(12)).lowercased() : ""
        Task {
            do {
                let child = try await model.startThread(entry.ref, source: entry.terminal, provider: provider, title: title, fork: fork, worktree: worktree)
                treeOpen.insert(entry.ref)
                if background.state != .on { selection = child }
            } catch { failure = error.localizedDescription }
        }
    }

    private func standalone(_ ref: TerminalRef) {
        Task { do { try await model.makeStandalone(ref) } catch { failure = error.localizedDescription } }
    }

    /// Move (or clone) a terminal to another machine; the new terminal is selected when it is live.
    private func migrate(_ ref: TerminalRef, to machine: String, clone: Bool = false) {
        model.startMigration(ref, to: machine, clone: clone, done: { selection = $0 }, failed: { failure = $0 })
    }

    /// Move a terminal to another account on its machine; the new terminal is selected when it is live.
    private func moveToAccount(_ ref: TerminalRef, _ account: Profile) {
        model.startAccountMove(ref, to: account, done: { selection = $0 }, failed: { failure = $0 })
    }

    private func endElsewhere(_ sessions: [LiveSession]) {
        Task {
            var errors: [String] = []
            for session in sessions {
                do { try await model.endElsewhere(session) }
                catch { errors.append(error.localizedDescription) }
            }
            if !errors.isEmpty { failure = errors.joined(separator: "\n") }
        }
    }

    private func continueEnded(_ ref: TerminalRef) {
        guard model.continuing.insert(ref).inserted else { return }
        Task {
            defer { model.continuing.remove(ref) }
            do { if let next = try await model.continueEnded(ref) { selection = next } } catch { failure = error.localizedDescription }
        }
    }

    private func continueLive(_ s: LiveSession) {
        Task {
            do { selection = try await model.continueLive(s) } catch { failure = error.localizedDescription }
        }
    }
}

/// One visible sidebar row of the session tree.
struct TreeRow {
    var entry: Machine.Entry
    var depth: Int
    var parent: TerminalRef?
    /// The child's hub, when it is not its parent's.
    var otherHub: String?
}

/// Keep the label for VoiceOver. Show only the icon in the toolbar.
private struct UpdateSign: View {
    let title: String, icon: String, color: Color
    var body: some View {
        Label(title, systemImage: icon)
            .labelStyle(.iconOnly)
            .foregroundStyle(color)
    }
}

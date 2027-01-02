import BrainHubCore
import SwiftUI

/// Cmd+T: machine, agent CLI, account, folder.
struct NewTerminalSheet: View {
    var opened: (TerminalRef) -> Void
    @Environment(\.dismiss) private var dismiss
    private var model: AppModel { AppModel.shared }
    /// No CLI is chosen when the sheet opens: a remembered choice started the wrong CLI twice.
    @ViewState private var cli: CLI?
    @AppStorage("newTerminal.machine") private var machine = ""
    @AppStorage("newTerminal.account") private var account = ""
    @AppStorage("newTerminal.piModel") private var piModel = ""
    @ViewState private var profiles: [String: [Profile]] = [:]
    @ViewState private var category = ""
    @ViewState private var loadedBase: String?
    @ViewState private var categoryFailure: String?
    @ViewState private var categories: [HubCategory] = []
    @ViewState private var path = ""
    @ViewState private var title = ""
    @ViewState private var busy = false
    @ViewState private var failure: String?

    /// The logins of the chosen machine. A shell has no login of its own to pick.
    private var accounts: [Profile] { cli.map { c in (profiles[machine] ?? []).filter { $0.offered(for: c) } } ?? [] }
    /// The account to start with: the last choice, when this machine has it.
    private var chosen: String {
        let last = cli == .pi ? piModel : account
        return accounts.contains { $0.name == last } ? last : cli == .pi ? accounts.first?.name ?? "" : ""
    }

    private var canStart: Bool {
        guard !busy, cli != nil, cli != .pi || !chosen.isEmpty, !machine.isEmpty, let targetBase else { return false }
        if loadedBase != targetBase { return chosen.isEmpty && category.isEmpty }
        return HubCategory.permits(chosen, category: category, in: categories)
    }

    private var locks: [HubCategory] { categories.filter { $0.locks(chosen) } }
    private var targetBase: String? { try? model.terminalHub(for: machine) }

    var body: some View {
        Form {
            Picker("Machine", selection: $machine) {
                ForEach(model.machineNames, id: \.self) { Text($0).tag($0) }
            }
            Picker("Run", selection: $cli) {
                ForEach(CLI.allCases) { Text($0.label).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            .onChange(of: cli) { _, picked in AppDiagnostics.record("new_terminal_cli_picked cli=\(picked?.rawValue ?? "none")") }
            if cli == .pi && accounts.isEmpty {
                Text(profiles[machine] == nil ? "The app does not have the model list of this machine." : "This machine has no Pi model.").font(.callout)
            } else if accounts.count > 1 || cli == .pi {
                Picker(cli == .pi ? "Model" : "Account", selection: Binding(get: { chosen }, set: { if cli == .pi { piModel = $0 } else { account = $0 } })) {
                    ForEach(accounts, id: \.name) { Text($0.label(for: cli ?? .shell)).tag($0.name) }
                }
            }
            Picker("Category", selection: $category) {
                Text("Unlocked").tag("")
                ForEach(categories, id: \.name) { Text($0.name).tag($0.name) }
            }
            if let categoryFailure {
                Text(categoryFailure).foregroundStyle(.red).font(.callout)
            } else if locks.count > 1 {
                Text("This profile has conflicting locks. Check the category settings.").foregroundStyle(.red)
            } else if let requiredCategory = locks.first?.name, category != requiredCategory {
                Text("Select \(requiredCategory) to use this profile.").font(.callout)
            }
            if let base = targetBase, let url = URL(string: base + "/settings#categories") {
                Link("Manage categories", destination: url).font(.callout)
            }
            HStack {
                TextField("Folder", text: $path, prompt: Text("~ (home)"))
                if !recentFolders.isEmpty {
                    Menu {
                        ForEach(recentFolders, id: \.self) { f in Button(f) { path = f } }
                    } label: { Image(systemName: "clock") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("Recent folders on this machine")
                }
            }
            TextField("Title", text: $title, prompt: Text("optional"))
            if let failure { Text(failure).foregroundStyle(.red).font(.callout) }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(busy ? "Starting…" : cli.map { "Start \($0.label)" } ?? "Choose a CLI") { start() }
                    .disabled(!canStart)
            }
        }
        .onAppear {
            if !model.machineNames.contains(machine) { machine = model.nodes?.me.node ?? model.machineNames.first ?? "" }
        }
        .task(id: targetBase) {
            category = ""
            categories = []
            loadedBase = nil
            categoryFailure = nil
            guard let targetBase, let target = try? HubClient(base: targetBase) else { categoryFailure = "Cannot find this Hub."; return }
            do {
                let list = try await target.get("/api/categories", as: [HubCategory].self)
                guard !Task.isCancelled else { return }
                categories = list
                loadedBase = targetBase
            } catch {
                if !Task.isCancelled { categoryFailure = "Cannot load categories. Only the default account can start unlocked." }
            }
        }
        .task { profiles = (try? await model.client?.get(Paths.profiles, as: [String: [Profile]].self)) ?? [:] }
    }

    private var recentFolders: [String] {
        var seen: [String] = []
        for (_, t) in model.terminals where t.host == machine && !t.cwd.isEmpty && !seen.contains(t.cwd) { seen.append(t.cwd) }
        return Array(seen.prefix(10))
    }

    private func start() {
        guard canStart, let cli else { return }
        busy = true
        failure = nil
        // Read every choice at the press, not later inside the task.
        let (machine, path, title, account, category) = (machine, path.trimmingCharacters(in: .whitespaces), title, chosen, category)
        Task {
            do {
                let ref = try await model.create(host: machine, cli: cli, path: path, title: title, account: account, category: category)
                opened(ref)
                dismiss()
            } catch {
                failure = error.localizedDescription
                busy = false
            }
        }
    }
}

/// Cmd+K: conversations across the cluster, with Continue and Move.
struct SearchPalette: View {
    var opened: (TerminalRef) -> Void
    @Environment(\.dismiss) private var dismiss
    private var model: AppModel { AppModel.shared }
    @ViewState private var query = ""
    @ViewState private var hits: [SessionHit] = []
    @ViewState private var partial: [String] = []
    @ViewState private var highlighted = 0
    @ViewState private var searching = false
    @ViewState private var busy: String?
    @ViewState private var failure: String?
    @AppStorage("move.closeSource") private var closeSource = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Go to a session, or search conversations on every machine", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($fieldFocused)
                    .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                    .onSubmit { submit() }
                if searching { ProgressView().controlSize(.small) }
            }
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                let open = self.open
                List {
                    if !open.isEmpty {
                        Section("Open sessions") {
                            ForEach(Array(open.enumerated()), id: \.element) { i, ref in
                                sessionRow(ref, selected: i == highlighted)
                                    .id(i)
                                    .contentShape(Rectangle())
                                    .onTapGesture { highlighted = i }
                                    .onTapGesture(count: 2) { show(ref) }
                            }
                        }
                    }
                    if !hits.isEmpty { Section("Conversations") {
                        ForEach(Array(hits.enumerated()), id: \.element.id) { i, hit in
                            row(hit, selected: open.count + i == highlighted)
                                .id(open.count + i)
                                .contentShape(Rectangle())
                                .onTapGesture { highlighted = open.count + i }
                                .onTapGesture(count: 2) { continueHit(hit) }
                        }
                    } }
                }
                .listStyle(.plain)
                .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
            }
            .overlay {
                if count == 0 && !query.isEmpty && !searching && failure == nil {
                    Text("No session or conversation matches.").foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                if let busy { ProgressView().controlSize(.small); Text(busy) }
                else if let failure { Text(failure).foregroundStyle(.red).lineLimit(2) }
                else if !partial.isEmpty { Text("Not answering: \(partial.joined(separator: ", "))").foregroundStyle(.secondary) }
                else { Text("↩ Open the session or continue the conversation").foregroundStyle(.secondary) }
                Spacer()
                Toggle("End the old terminal on a move", isOn: $closeSource).toggleStyle(.checkbox)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .font(.callout)
            .padding(10)
        }
        .frame(width: 680, height: 460)
        .onAppear { fieldFocused = true }
        .onChange(of: count) { highlighted = min(highlighted, max(count - 1, 0)) } // sessions closed meanwhile
        .task(id: query) { await search() }
    }

    /// Open sessions whose name or folder matches, in sidebar order (most recent first).
    private var open: [TerminalRef] {
        let refs = model.allRefs
        let names = refs.map { r in model.terminal(r).map { TerminalRow.name($0) + " " + TerminalRow.folder($0) } ?? "" }
        return switcherMatches(names, query: query).map { refs[$0] }
    }

    private var count: Int { open.count + hits.count }

    private func submit() {
        let o = open
        if o.indices.contains(highlighted) { show(o[highlighted]) }
        else if hits.indices.contains(highlighted - o.count) { continueHit(hits[highlighted - o.count]) }
    }

    private func show(_ ref: TerminalRef) {
        opened(ref)
        dismiss()
    }

    private func sessionRow(_ ref: TerminalRef, selected: Bool) -> some View {
        let t = model.terminal(ref)
        return HStack(spacing: 8) {
            StateDot(state: model.state(ref), wants: model.wantsYou(ref), pulse: model.pulses(ref), age: model.recent(ref))
            Text(t.map(TerminalRow.name) ?? "Terminal \(ref.id)").lineLimit(1)
            Text(t.map(TerminalRow.folder) ?? "").font(.appCaption).foregroundStyle(.tertiary).lineLimit(1)
            Spacer()
            Text(Recency.short(model.recent(ref))).font(.appCaption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .listRowBackground(selected ? Color.accentColor.opacity(0.15) : Color.clear)
    }

    private func row(_ hit: SessionHit, selected: Bool) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.title.isEmpty ? "(untitled)" : hit.title).lineLimit(1).font(.headline)
                Text("\(hit.host) · \(hit.provider) · \(hit.cwd)\(hit.branch.isEmpty ? "" : " · \(hit.branch)") · \(ago(hit.lastAt))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if !hit.snippet.isEmpty { Text(hit.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer()
            if selected {
                Button("Continue") { continueHit(hit) }
                Menu("Move") {
                    ForEach(model.machineNames.filter { $0 != hit.host }, id: \.self) { m in
                        Button("Move to \(model.machineLabel(m))") { move(hit, to: m) }
                    }
                }
                .fixedSize()
                .disabled(hit.provider != "claude" && hit.provider != "codex")
                .help("Move this conversation, with all its context, to another machine")
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(selected ? Color.accentColor.opacity(0.15) : Color.clear)
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        highlighted = 0
        guard !q.isEmpty, let client = model.client else { hits = []; partial = []; return }
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        searching = true
        defer { searching = false }
        do {
            let r = try await client.get(Paths.search(q), as: SearchReply.self)
            if Task.isCancelled { return }
            (hits, partial, failure) = (r.sessions, r.partial, nil)
            highlighted = min(highlighted, max(count - 1, 0)) // fewer results than before: keep a row highlighted
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func continueHit(_ hit: SessionHit) {
        run("Opening a terminal that continues it…") { try await model.continueSession(hit) }
    }

    private func move(_ hit: SessionHit, to machine: String) {
        run("Moving to \(machine)…") { try await model.move(hit, to: machine, closeSource: closeSource) }
    }

    private func run(_ what: String, _ op: @escaping () async throws -> TerminalRef) {
        guard busy == nil else { return }
        busy = what
        failure = nil
        Task {
            do {
                opened(try await op())
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            busy = nil
        }
    }
}

func ago(_ iso: String) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let d = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return iso }
    return RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
}

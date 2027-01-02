import SwiftUI

/// The first screen: the sessions of all hubs, the ones that need you first.
struct SessionsView: View {
    @ObservedObject var store: SessionStore
    let selected: TerminalRef?
    let open: (TerminalRef) -> Void
    let showHubs: () -> Void
    @State private var machine: String?
    @State private var expanded: Set<TerminalRef> = []
    @State private var adding = false
    @StateObject private var actions = SessionActionModel()

    var body: some View {
        let board = SessionBoard(terminals: store.terminals, machine: filter)
        VStack(spacing: 0) {
            header
            if let failure = actions.failure {
                HStack {
                    Text(failure).font(.hub(.footnote)).foregroundStyle(Look.bad)
                    Spacer()
                    Button("Dismiss") { actions.failure = nil }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .accessibilityElement(children: .contain)
            }
            List {
                problems
                if !board.needsYou.isEmpty {
                    Section {
                        ForEach(board.needsYou) { row($0, asks: true) }
                    } header: {
                        heading("Needs you (\(board.needsYou.count))", Look.waiting)
                    }
                }
                tree("Working", board.working)
                tree("Quiet", board.quiet)
                if board.isEmpty {
                    Text(store.hubs.contains { $0.node == nil && $0.problem == nil } ? "Connecting…" : "No open sessions.")
                        .foregroundStyle(Look.muted)
                        .listRowBackground(Look.card)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable { await store.refresh() }
        }
        .alert(actions.request?.kind.rawValue ?? "Session", isPresented: Binding(get: { actions.request != nil }, set: { if !$0 { actions.request = nil } }), presenting: actions.request) { chosen in
            if chosen.kind == .rename { TextField("Name", text: $actions.name) }
            Button("Cancel", role: .cancel) {}
            Button(chosen.kind == .rename ? "Save" : chosen.kind.rawValue, role: chosen.kind == .end ? .destructive : nil) {
                actions.run(chosen, store: store)
            }
            .disabled(chosen.kind == .rename && actions.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { chosen in
            if chosen.kind == .restart { Text("The current turn stops. The CLI restarts and resumes the same conversation.") }
            if chosen.kind == .end { Text("This stops the CLI. A parent with live child sessions must be ended from the Hub controls.") }
        }
        .sheet(isPresented: $adding) {
            NewSessionView(store: store) { ref in
                adding = false
                open(ref)
            }
            .font(.hub(.body))
            .preferredColorScheme(.dark)
        }
    }

    private func heading(_ title: String, _ colour: Color) -> some View {
        Text(title).font(.hub(.footnote, bold: true)).foregroundStyle(colour).textCase(nil)
    }

    private var macs: [String] { Set(store.hubs.compactMap(\.node)).sorted() }
    /// A Mac that is gone must not keep hiding the others.
    private var filter: String? { machine.flatMap { macs.contains($0) ? $0 : nil } }

    private var header: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Sessions").font(.hub(.largeTitle, bold: true)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: showHubs) {
                    Image(systemName: "server.rack").font(.title2).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Hubs and their web pages")
                Button { adding = true } label: {
                    Image(systemName: "plus.circle.fill").font(.title).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("New session")
            }
            let atHome = store.hubs.filter { hub in hub.address.map { LanPins.shared.pin(for: $0) != nil } ?? false }
            if !atHome.isEmpty {
                // The gateway opens less than Tailscale does, so the person must know which one is in use.
                Label("\(atHome.map(\.name).joined(separator: ", ")): home network, sessions only", systemImage: "house")
                    .font(.hub(.footnote)).foregroundStyle(Look.waiting)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if macs.count > 1 {
                // Full machine names do not fit a segmented control, so these scroll.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All", nil)
                        ForEach(macs, id: \.self) { chip($0, $0) }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func chip(_ label: String, _ value: String?) -> some View {
        Button { machine = value } label: {
            Text(label).font(.hub(.subheadline, bold: filter == value))
                .padding(.horizontal, 14).frame(minHeight: 44)
                .foregroundStyle(filter == value ? Look.onAccent : Look.text)
                .background(filter == value ? Look.accent : Look.card, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(filter == value ? .isSelected : [])
    }

    @ViewBuilder private var problems: some View {
        let down = store.hubs.filter { $0.problem != nil }
        if !down.isEmpty {
            Section {
                ForEach(down) { hub in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(hub.name, systemImage: "wifi.slash").font(.hub(.headline))
                        Text(hub.problem ?? "").font(.hub(.footnote)).foregroundStyle(Look.muted)
                    }
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Look.card)
                }
                Button("Try again") { Task { await store.refresh() } }.listRowBackground(Look.card)
            } header: {
                heading("Not connected", Look.bad)
            }
        }
    }

    /// Top-level sessions. Child sessions stay folded until asked for.
    @ViewBuilder private func tree(_ title: String, _ entries: [Machine.Entry]) -> some View {
        if !entries.isEmpty {
            Section {
                ForEach(entries) { entry in
                    row(entry)
                    if !entry.children.isEmpty {
                        let isOpen = expanded.contains(entry.ref)
                        let count = entry.all.count - 1
                        Button {
                            if isOpen { expanded.remove(entry.ref) } else { expanded.insert(entry.ref) }
                        } label: {
                            Label("\(isOpen ? "Hide" : "Show") \(count) child \(count == 1 ? "session" : "sessions")",
                                  systemImage: isOpen ? "chevron.down" : "chevron.right")
                                .font(.hub(.footnote)).frame(minHeight: 44)
                        }
                        .listRowBackground(Look.card)
                        if isOpen {
                            ForEach(Array(entry.all.dropFirst())) { child in row(child, indent: 20) }
                        }
                    }
                }
            } header: {
                heading("\(title) (\(entries.count))", Look.muted)
            }
        }
    }

    private func row(_ entry: Machine.Entry, asks: Bool = false, indent: CGFloat = 0) -> some View {
        Button { open(entry.ref) } label: { SessionRow(entry: entry, asks: asks).padding(.leading, indent) }
            .contextMenu { SessionActions(model: actions, store: store, entry: entry, open: { open(entry.ref) }) }
            .disabled(actions.busy.contains(entry.ref))
            .buttonStyle(.plain)
            .listRowBackground(entry.ref == selected ? Look.accent.opacity(0.28) : Look.card)
    }
}

struct SessionRow: View {
    let entry: Machine.Entry
    let asks: Bool

    var body: some View {
        let session = entry.terminal
        let label = SessionLabel(session)
        let percent = RowMeta(session).percent
        HStack(alignment: .top, spacing: 12) {
            // The shape tells the state too, not only the colour.
            Image(systemName: symbol).foregroundStyle(colour).font(.title3).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(label.title.isEmpty ? label.tool : label.title).font(.hub(.headline)).lineLimit(2)
                        .foregroundStyle(Look.text)
                    Spacer(minLength: 0)
                    if let percent {
                        Text("\(percent)%").font(.hub(.footnote)).monospacedDigit()
                            .foregroundStyle(Self.context(percent)).accessibilityLabel("\(percent) percent of context used")
                    }
                }
                if let category = session.category, !category.isEmpty {
                    Label(category, systemImage: "lock.fill").font(.hub(.footnote, bold: true))
                        .foregroundStyle(Look.text).accessibilityLabel("Locked to \(category)")
                }
                Text(session.statusLine(entry.children.isEmpty ? nil : Rollup(entry))).font(.hub(.subheadline))
                    .foregroundStyle(colour)
                // The hub's session label after the name: account · CLI (as its mark) · model.
                HStack(spacing: 6) {
                    CLIMark(mark: label.mark, tool: label.tool)
                    Text([label.profile.isEmpty ? "" : "Login: " + label.profile, label.model].filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(1).truncationMode(.tail)
                }
                .font(.hub(.footnote)).foregroundStyle(Look.text.opacity(0.85))
                Text("\(session.host) · \(Self.folder(session))").font(.hub(.footnote)).foregroundStyle(Look.muted)
                    .lineLimit(1).truncationMode(.middle)
                if asks, let ask = session.ask, !ask.isEmpty {
                    Text(plainAsk(ask)).font(.hub(.callout)).lineLimit(3).foregroundStyle(Look.text)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Look.waiting.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// The last folder of the working directory, and the branch when it is not the default (as the Mac app shows).
    static func folder(_ t: Terminal) -> String {
        let last = (t.cwd as NSString).lastPathComponent
        let dir = t.cwd == "~" || last.isEmpty ? "~" : last
        guard let b = t.branch, !b.isEmpty, b != "HEAD", b != "main", b != "master" else { return dir }
        return "\(dir) · \(b)"
    }

    static func context(_ percent: Int) -> Color {
        switch ContextLevel(percent: percent) {
        case .normal: return Look.muted
        case .warn: return Look.waiting
        case .high: return Look.bad
        }
    }

    private var symbol: String {
        if Recency.pulses(entry.terminal, opened: false) { return "exclamationmark.bubble.fill" }
        switch entry.terminal.state {
        case .working: return "bolt.circle.fill"
        case .waiting: return entry.terminal.askKind == "error" ? "xmark.octagon.fill" : "checkmark.circle"
        case .blocked: return "hand.raised.fill"
        case .idle: return "moon.circle"
        case .ended: return "stop.circle"
        case nil: return "questionmark.circle"
        }
    }

    private var colour: Color {
        if Recency.pulses(entry.terminal, opened: false) { return Look.waiting }
        switch entry.terminal.state {
        case .working: return Look.working
        case .waiting: return entry.terminal.askKind == "error" ? Look.bad : Look.good
        case .blocked: return Look.blocked
        case .idle, .ended, nil: return Look.muted
        }
    }
}

/// The CLI as a small mark (CC, CX, AG, >_), the same as the Mac app's rows. VoiceOver reads the CLI's name.
struct CLIMark: View {
    let mark: String
    let tool: String

    var body: some View {
        Text(mark).font(.hub(.caption, bold: true)).foregroundStyle(Look.accent)
            .padding(.horizontal, 5).frame(minWidth: 26, minHeight: 18)
            .background(Look.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel(tool)
    }
}

struct NewSessionView: View {
    @ObservedObject var store: SessionStore
    let started: (TerminalRef) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var new = NewSession()
    @State private var problem = ""
    @State private var busy = false

    @State private var categories: [HubCategory] = []
    @State private var loadedAddress: String?
    @State private var categoryError = ""
    @State private var categoryAttempt = 0

    private var canStart: Bool {
        !busy && address != nil && loadedAddress == address &&
            HubCategory.permits("", category: new.category, in: categories)
    }

    private var address: String? { connected.first { $0.name == new.machine }?.address }
    private var connected: [HubState] { store.hubs.filter { $0.address != nil && $0.node != nil } }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Mac", selection: $new.machine) {
                    ForEach(connected) { Text($0.name).tag($0.name) }
                    if !new.machine.isEmpty && !connected.contains(where: { $0.name == new.machine }) {
                        Text("\(new.machine) (not connected)").tag(new.machine)
                    }
                }
                Picker("Agent", selection: $new.cli) {
                    ForEach(CLI.allCases.filter { $0 != .pi }) { // Pi needs a model, and this form has no model choice
                        Text($0.label).tag($0) }
                }
                Section("Category") {
                    Picker("Lock session", selection: $new.category) {
                        Text("Unlocked").tag("")
                        ForEach(categories, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .disabled(loadedAddress != address || categories.isEmpty)
                    if !categoryError.isEmpty {
                        Text(categoryError).foregroundStyle(Look.bad)
                        Button("Retry") { categoryAttempt += 1 }
                    }
                }
                Section("Folder on that Mac") {
                    TextField("~/projects/my-app", text: $new.folder)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("First message (optional)") {
                    TextField("What should it do?", text: $new.prompt, axis: .vertical).lineLimit(3...8)
                }
                if !problem.isEmpty { Text(problem).foregroundStyle(Look.bad) }
                Button(busy ? "Starting…" : "Start session", action: start)
                    .disabled(!canStart)
            }
            .scrollContentBackground(.hidden)
            .background(Look.background)
            .navigationTitle("New session")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task(id: "\(address ?? "")#\(categoryAttempt)") { await loadCategories() }
        .onAppear(perform: chooseMachine)
        // A hub can connect while the form is open.
        .onChange(of: connected.map(\.name)) { _ in chooseMachine() }
    }

    /// Only while none is chosen. A chosen Mac that drops stays chosen, so the session cannot start on another one.
    private func chooseMachine() {
        if new.machine.isEmpty { new.machine = connected.first?.name ?? "" }
    }

    private func loadCategories() async {
        loadedAddress = nil
        new.category = ""
        categories = []
        categoryError = ""
        guard let target = address else { return }
        do {
            let list = try await HubClient(base: target).get("/api/categories", as: [HubCategory].self, timeout: 5)
            guard !Task.isCancelled, target == address else { return }
            categories = list
        } catch {
            guard !Task.isCancelled, target == address else { return }
            categoryError = "Cannot load categories. Only unlocked sessions are available."
        }
        loadedAddress = target
    }

    private func start() {
        guard let hub = connected.first(where: { $0.name == new.machine }) else { return }
        guard canStart else { return }
        let request = new
        busy = true
        problem = ""
        Task {
            do {
                let id = try await store.start(request, on: hub)
                started(TerminalRef(hub: hub.id, id: id))
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }
}

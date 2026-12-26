import SwiftUI

@main
struct BrainHubMobileApp: App {
    /// The hubs.txt of a local build. The first read also gives the app its home network pins, which the saved
    /// addresses need, so it happens before any screen. The text holds no key.
    static let bundledHubs: String? = Bundle.main.url(forResource: "hubs", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        .map(LanPins.shared.take)

    init() { _ = Self.bundledHubs }

    var body: some Scene {
        WindowGroup {
            RootView()
                .font(.hub(.body))
                .tint(Look.accent)
                .preferredColorScheme(.dark)
        }
    }
}

/// What the second pane, or the whole screen of a phone, shows.
enum Destination: Hashable {
    case session(TerminalRef)
    /// A hub's own web pages: inbox, search and the rest.
    case pages(String, path: String = "/workspace")
}

/// The sessions of all hubs, and the one that is open. A wide screen shows both side by side.
struct RootView: View {
    @AppStorage("hubs") private var hubs = ""
    @AppStorage("appliedPreset") private var appliedPreset = ""
    @StateObject private var store = SessionStore()
    @StateObject private var network = NetworkWatch()
    @State private var open: Destination?
    @State private var drafts: [TerminalRef: String] = [:]
    @State private var showsHubs = false
    @State private var seenNetworkChanges = 0
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if HubList.decode(hubs).isEmpty {
                HubPicker(hubs: $hubs) { open = .pages($0) }
            } else if width == .regular {
                HStack(spacing: 0) {
                    sessions.frame(width: 360)
                    Divider()
                    if let open {
                        screen(open)
                    } else {
                        Text("Choose a session.").foregroundStyle(Look.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                // The list stays under the open session, so it keeps its place.
                ZStack {
                    sessions.accessibilityHidden(open != nil)
                    if let open { screen(open).background(Look.background) }
                }
            }
        }
        .background(Look.background.ignoresSafeArea())
        // One edge swipe for the whole app, on every width, also over the terminal and with the keyboard up. A
        // sheet (the hub list) stops it: EdgeBack does not begin while a view is presented.
        .background(EdgeBack(allowed: { !HubList.decode(hubs).isEmpty }, back: {
            switch PhonePage.back(sessionOpen: open != nil) {
            case .closeSession: open = nil
            case .showHubs: showsHubs = true
            }
        }))
        .sheet(isPresented: $showsHubs) {
            // A sheet does not take these from the screen below it.
            HubPicker(hubs: $hubs) { first in
                showsHubs = false
                open = .pages(first)
            }
            .font(.hub(.body))
            .preferredColorScheme(.dark)
        }
        .onAppear {
            applyPreset()
            // The simulator job (screenshots.sh) opens a session with a launch argument: -openTerminal ID.
            if let id = Int64(UserDefaults.standard.string(forKey: "openTerminal") ?? ""), let hub = HubList.decode(hubs).first {
                open = .session(TerminalRef(hub: hub[0], id: id))
            }
        }
        .onChange(of: hubs) { saved in
            let names = HubList.decode(saved).map { $0[0] }
            if let open, !names.contains(target(open).hub) { self.open = nil }
            if names.isEmpty { showsHubs = false }
        }
        // A change of the hubs or of the network starts again at once.
        .task(id: "\(phase == .active)\n\(network.changes)\n\(hubs)") {
            store.use(HubList.decode(hubs))
            if network.changes != seenNetworkChanges {
                seenNetworkChanges = network.changes
                store.leaveHomeAddresses()
            }
            if phase == .active { await store.watch() }
        }
    }

    private var sessions: some View {
        var selected: TerminalRef?
        if case .session(let ref) = open { selected = ref }
        return SessionsView(store: store, selected: selected, open: { open = .session($0) }, showHubs: { showsHubs = true })
    }

    @ViewBuilder private func screen(_ destination: Destination) -> some View {
        let target = target(destination)
        if let hub = store.hubs.first(where: { $0.id == target.hub }) {
            HubScreen(addresses: hub.addresses, start: hub.address, node: hub.node, path: target.path, hub: target.hub, current: target.session, drafts: $drafts,
                      board: SessionBoard(terminals: store.terminals), networkChanges: network.changes,
                      open: { open = .session($0) }, openPage: { open = .pages(target.hub, path: $0) }, close: { open = nil })
                .id(destination)
        }
    }

    private func target(_ destination: Destination) -> (hub: String, path: String, session: TerminalRef?) {
        switch destination {
        // Always the terminal view. The hub would else open the view used last, which can be the chat.
        case .session(let ref): return (ref.hub, "/terminals/\(ref.id)?view=term", ref)
        // The CLI view of the hub, not its home page. Its menu reaches the other pages.
        case .pages(let hub, let path): return (hub, path, nil)
        }
    }

    /// Applied once for each new content of the file, so a hub that a person removes stays removed.
    private func applyPreset() {
        guard let file = BrainHubMobileApp.bundledHubs, file != appliedPreset,
              let preset = HubList.preset(file, to: hubs) else { return }
        hubs = preset.hubs
        appliedPreset = file
    }
}

struct HubPicker: View {
    @Binding var hubs: String
    let open: (String) -> Void
    @State private var address = ""
    @State private var problem = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://your-mac.your-tailnet.ts.net:8787", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button("Open hub", action: add)
                    if !problem.isEmpty { Text(problem).foregroundStyle(Look.bad) }
                } header: {
                    Text("Hub address")
                } footer: {
                    Text("Connect Tailscale first. The app opens only tailnet and loopback addresses. "
                         + "For one hub with several addresses, put a space between them. "
                         + "The app uses another one if one fails.")
                }
                if !HubList.decode(hubs).isEmpty {
                    Section("Saved hubs") {
                        ForEach(HubList.decode(hubs), id: \.self) { hub in
                            Button(hub.count > 1 ? "\(hub[0]) (+\(hub.count - 1) more)" : hub[0]) { open(hub[0]) }
                        }
                        .onDelete { offsets in
                            let all = HubList.decode(hubs)
                            for index in offsets { hubs = HubList.removing(all[index][0], from: hubs) }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Look.background)
            .navigationTitle("Brain Hub")
        }
    }

    private func add() {
        do {
            let hub = try HubList.parse(address)
            hubs = HubList.adding(hub, to: hubs)
            address = ""
            problem = ""
            open(hub[0])
        } catch {
            problem = error.localizedDescription
        }
    }
}

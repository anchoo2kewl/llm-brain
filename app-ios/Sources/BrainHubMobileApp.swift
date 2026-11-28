import SwiftUI

@main
struct BrainHubMobileApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

/// The hub list, or the pages of one hub. The app opens the last hub again.
struct RootView: View {
    @AppStorage("hubs") private var hubs = ""
    @AppStorage("openHub") private var openHub = ""

    var body: some View {
        if let hub = HubList.decode(hubs).first(where: { $0.first == openHub }) {
            HubScreen(addresses: hub) { openHub = "" }.id(hub)
        } else {
            HubPicker(hubs: $hubs) { openHub = $0 }
        }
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
                    if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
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

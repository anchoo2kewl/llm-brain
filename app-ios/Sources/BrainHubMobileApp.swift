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
        if let origin = try? HubURL.validate(openHub) {
            HubScreen(origin: origin) { openHub = "" }.id(origin)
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
                    Text("Connect Tailscale first. The app opens only tailnet and loopback addresses.")
                }
                if !HubList.decode(hubs).isEmpty {
                    Section("Saved hubs") {
                        ForEach(HubList.decode(hubs), id: \.self) { origin in
                            Button(origin) { open(origin) }
                        }
                        .onDelete { offsets in
                            let all = HubList.decode(hubs)
                            for index in offsets { hubs = HubList.removing(all[index], from: hubs) }
                        }
                    }
                }
            }
            .navigationTitle("Brain Hub")
        }
    }

    private func add() {
        do {
            let origin = try HubURL.validate(address)
            hubs = HubList.adding(origin, to: hubs)
            address = ""
            problem = ""
            open(origin)
        } catch {
            problem = error.localizedDescription
        }
    }
}

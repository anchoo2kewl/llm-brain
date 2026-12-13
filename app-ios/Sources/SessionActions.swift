import SwiftUI
import UIKit

/// One row and its touch-and-hold menu. A destructive action always asks first.
struct SessionActions<Label: View>: View {
    @ObservedObject var store: SessionStore
    let entry: Machine.Entry
    let open: () -> Void
    @ViewBuilder let label: () -> Label
    private enum Action: String, Identifiable {
        case rename = "Rename session", restart = "Restart CLI", end = "End terminal"
        var id: String { rawValue }
    }
    @State private var action: Action?
    @State private var name = ""
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        Button(action: open, label: label)
            .contextMenu {
                Button("Open Session", action: open)
                Button("Rename…") { name = entry.terminal.title; action = .rename }
                Button("Copy Reference") { UIPasteboard.general.string = entry.terminal.reference }
                Button("Open in Browser") {
                    guard let address, let url = try? HubURL.join(address, "/terminals/\(entry.ref.id)") else {
                        failure = "That Mac is not connected."
                        return
                    }
                    UIApplication.shared.open(url)
                }
                if entry.terminal.canRestart { Button("Restart CLI…") { action = .restart } }
                Button("End Terminal…", role: .destructive) { action = .end }
            }
            .disabled(busy)
            .alert(action?.rawValue ?? "Session", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }), presenting: action) { chosen in
                if chosen == .rename { TextField("Name", text: $name) }
                Button("Cancel", role: .cancel) {}
                Button(chosen == .rename ? "Save" : chosen.rawValue, role: chosen == .end ? .destructive : nil) { run(chosen) }
            } message: { chosen in
                if chosen == .restart { Text("The current turn stops. The CLI restarts and resumes the same conversation.") }
                if chosen == .end { Text("This stops the CLI. A parent with live child sessions must be ended from the Hub controls.") }
            }
            .alert("Could not change session", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
    }

    private var address: String? { store.hubs.first { $0.id == entry.ref.hub }?.address }

    private func run(_ chosen: Action) {
        guard !busy else { return }
        guard let address else { failure = "That Mac is not connected."; return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let client = try HubClient(base: address)
                switch chosen {
                case .rename:
                    _ = try await client.post(Paths.rename(entry.ref.id), form: [("title", name)], as: SessionActionReply.self)
                case .restart:
                    _ = try await client.post(Paths.restart(entry.ref.id), json: [:], as: SessionActionReply.self, timeout: 30)
                case .end:
                    _ = try await client.post(Paths.close(entry.ref.id), json: [:], as: SessionActionReply.self, timeout: 30)
                }
                await store.refresh(entry.ref.hub)
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct SessionActionReply: Decodable {}

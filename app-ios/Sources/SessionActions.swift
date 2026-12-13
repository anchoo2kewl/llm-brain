import SwiftUI
import UIKit

/// The list owns action state so a row can move between sections while a request runs.
@MainActor
final class SessionActionModel: ObservableObject {
    enum Kind: String { case rename = "Rename session", restart = "Restart CLI", end = "End terminal" }
    struct Request {
        let entry: Machine.Entry
        let kind: Kind
    }
    @Published var request: Request?
    @Published var name = ""
    @Published var busy: Set<TerminalRef> = []
    @Published var failure: String?

    func choose(_ kind: Kind, entry: Machine.Entry) {
        name = entry.terminal.title
        request = Request(entry: entry, kind: kind)
    }

    func browser(_ entry: Machine.Entry, store: SessionStore) {
        guard let address = store.hubs.first(where: { $0.id == entry.ref.hub })?.address,
              let url = try? HubURL.join(address, "/terminals/\(entry.ref.id)") else {
            failure = "That Mac is not connected."
            return
        }
        UIApplication.shared.open(url)
    }

    func run(_ chosen: Request, store: SessionStore) {
        let ref = chosen.entry.ref
        guard !busy.contains(ref) else { return }
        guard let address = store.hubs.first(where: { $0.id == ref.hub })?.address else {
            failure = "That Mac is not connected."
            return
        }
        let title = name
        busy.insert(ref)
        Task {
            defer { busy.remove(ref) }
            do {
                let client = try HubClient(base: address)
                switch chosen.kind {
                case .rename:
                    _ = try await client.post(Paths.rename(ref.id), form: [("title", title)], as: SessionActionReply.self)
                case .restart:
                    _ = try await client.post(Paths.restart(ref.id), json: [:], as: SessionActionReply.self, timeout: 30)
                case .end:
                    _ = try await client.post(Paths.close(ref.id), json: [:], as: SessionActionReply.self, timeout: 30)
                }
                await store.refresh(ref.hub)
            } catch { failure = error.localizedDescription }
        }
    }
}

/// The desktop actions that fit a phone, reached with touch and hold.
struct SessionActions: View {
    @ObservedObject var model: SessionActionModel
    let store: SessionStore
    let entry: Machine.Entry
    let open: () -> Void

    var body: some View {
        Button("Open Session", action: open)
        Button("Rename…") { model.choose(.rename, entry: entry) }
        Button("Copy Reference") { UIPasteboard.general.string = entry.terminal.reference }
        Button("Open in Browser") { model.browser(entry, store: store) }
        if entry.terminal.canRestart { Button("Restart CLI…") { model.choose(.restart, entry: entry) } }
        Button("End Terminal…", role: .destructive) { model.choose(.end, entry: entry) }
    }
}

private struct SessionActionReply: Decodable {}

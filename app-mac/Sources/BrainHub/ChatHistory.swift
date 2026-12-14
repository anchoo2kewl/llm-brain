import BrainHubCore
import SwiftUI

struct ChatHistory: View {
    let hub: String
    let session: Int64
    @Environment(\.dismiss) private var dismiss
    @ViewState private var window = HistoryWindow()
    @ViewState private var request: HistoryWindow.Direction? = .latest
    private struct Target: Equatable {
        let id: Int64
        let anchor: UnitPoint
    }
    @ViewState private var target: Target?
    @ViewState private var failure: String?

    var body: some View {
        VStack {
            HStack {
                Text("Chat history").font(.headline)
                if request != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Latest") { request = .latest }.disabled(request != nil)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            if window.rows.isEmpty && request == nil && failure == nil { Text("No messages yet.") }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if window.older { Button("Older messages") { request = .older } }
                        ForEach(window.rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text([row.role, row.kind, row.tool_name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption.bold()).foregroundStyle(.secondary)
                                Text(verbatim: row.text.isEmpty ? row.tool_input ?? "" : row.text).textSelection(.enabled)
                            }
                        }
                        if window.newer { Button("Newer messages") { request = .newer } }
                    }
                    .disabled(request != nil)
                }
                .defaultScrollAnchor(.bottom)
                .modifier(HistoryEdges { up in
                    guard request == nil, failure == nil else { return }
                    if up && window.older { request = .older }
                    if !up && window.newer { request = .newer }
                })
                .onChange(of: target) { _, next in
                    guard let next else { return }
                    proxy.scrollTo(next.id, anchor: next.anchor)
                    target = nil
                }
                .task(id: request) {
                    guard let direction = request else { return }
                    failure = nil
                    let anchor = direction == .older ? window.rows.first : window.rows.last
                    do {
                        let page = try await HubClient(base: hub).get(window.path(session, direction), as: HistoryWindow.Page.self)
                        try Task.checkCancellation()
                        try window.apply(page, direction)
                        if direction == .latest, let last = window.rows.last {
                            target = Target(id: last.id, anchor: .bottom)
                        } else if let anchor, !page.messages.isEmpty {
                            target = Target(id: anchor.id, anchor: direction == .older ? .top : .bottom)
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        failure = error is HistoryWindow.UnsupportedPaging
                            ? "Update the Hub server to read older messages." : error.localizedDescription
                    }
                    request = nil
                }
            }
        }
        .padding().frame(minWidth: 540, idealWidth: 740, minHeight: 400, idealHeight: 620)
    }
}

private struct HistoryEdges: ViewModifier {
    let load: (Bool) -> Void
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onScrollPhaseChange { old, phase, context in
                guard phase == .idle, old != .animating else { return }
                let g = context.geometry
                guard g.contentSize.height > g.visibleRect.height else { return }
                if g.visibleRect.minY <= 1 { load(true) }
                if g.visibleRect.maxY >= g.contentSize.height - 1 { load(false) }
            }
        } else {
            content
        }
    }
}

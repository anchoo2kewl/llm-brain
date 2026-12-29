import AppKit
import SwiftUI
import WebKit

/// What a window shows on the right: the hub's own pages, the terminal panes, or both side by side.
enum WindowLayout: String, CaseIterable {
    case hub, terminal, both

    var title: String {
        switch self {
        case .hub: "Brain Hub"
        case .terminal: "Terminal"
        case .both: "Both"
        }
    }

    var icon: String {
        switch self {
        case .hub: "house"
        case .terminal: "terminal"
        case .both: "rectangle.righthalf.inset.filled"
        }
    }
}

/// The hub's web pages (Home, sessions, search, settings) in the window. The window keeps one web view, so a change
/// between layouts keeps the page where the user went.
struct HubPage: NSViewRepresentable {
    let web: WKWebView
    let url: URL
    /// A page a menu asked for (Accounts, Clients, Continue), and what this window loaded last.
    var request: HubPageRequest?
    let loads: PageLoads

    final class Coordinator: NSObject, WKUIDelegate {
        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard action.navigationType == .linkActivated, let url = action.request.url,
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.host != nil, url.user == nil, url.password == nil else { return nil }
            NSWorkspace.shared.open(url)
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        sync(web)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) { sync(web) }

    /// Load the asked page once; else another hub was selected: show its pages. Links inside the same hub stay where
    /// the user went. It compares with the last URL it asked for: `web.url` changes only when a navigation starts.
    private func sync(_ web: WKWebView) {
        if let r = request, loads.done != r.id {
            loads.done = r.id
            load(r.url)
        } else if loads.requested?.host != url.host || loads.requested?.port != url.port {
            load(url)
        }
    }

    private func load(_ u: URL) {
        loads.requested = u
        web.load(URLRequest(url: u))
    }
}

/// What a window's web view was asked to load. A class: the view updates it without a new SwiftUI render.
final class PageLoads {
    var requested: URL?
    var done: UUID?
}

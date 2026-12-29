import AppKit
import BrainHubCore
import SwiftUI
import WebKit

/// A session as text in a pane: the hub's Text page. The pane's terminal has no connection while this shows.
struct TextPane: NSViewRepresentable {
    let ref: TerminalRef
    let focused: Bool

    func makeCoordinator() -> Coordinator { Coordinator(ref: ref) }

    func makeNSView(context: Context) -> TextWeb {
        let web = TextWeb(frame: .zero, configuration: WKWebViewConfiguration())
        web.ref = ref
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.load(web)
        return web
    }

    func updateNSView(_ web: TextWeb, context: Context) {
        guard focused != context.coordinator.focused else { return }
        context.coordinator.focused = focused
        if focused { DispatchQueue.main.async { if !web.hasFocus { web.window?.makeFirstResponder(web) } } }
    }

    static func dismantleNSView(_ web: TextWeb, coordinator: Coordinator) {
        web.stopLoading()
        web.load(URLRequest(url: URL(string: "about:blank")!)) // the page stops its requests at once
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let ref: TerminalRef
        var focused = false

        init(ref: TerminalRef) { self.ref = ref }

        func load(_ web: WKWebView) {
            if let url = try? HubURL.join(HubRoutes.shared.resolve(ref.hub), TextView.page(ref.id)) { web.load(HubClient.pageRequest(url)) }
        }

        /// Only the session's own page shows here. Another hub page opens in the window's hub part, the rest in the browser.
        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame == false, let url = action.request.url, HubURL.sessionPreview(url, on: web.url) {
                return decisionHandler(.allow)
            }
            guard let url = action.request.url, action.targetFrame?.isMainFrame != false else { return decisionHandler(.cancel) }
            if url.scheme == "about" || isHub(url) && url.path + "?" + (url.query ?? "") == TextView.page(ref.id) { return decisionHandler(.allow) }
            open(url)
            decisionHandler(.cancel)
        }

        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { open(url) }
            return nil
        }

        private func isHub(_ url: URL) -> Bool {
            guard let origin = try? HubURL.validate(url.absoluteString) else { return false }
            return HubRoutes.shared.addresses(ref.hub).contains(origin)
        }

        private func open(_ url: URL) {
            if isHub(url) {
                AppModel.shared.showHubPage(url.path(percentEncoded: true) + (url.query.map { "?" + $0 } ?? ""), hub: ref.hub)
            } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) {
                NSWorkspace.shared.open(url)
            }
        }

        /// The page asks before a stop when the person's setting says so.
        func webView(_ web: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor (Bool) -> Void) {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            completionHandler(alert.runModal() == .alertFirstButtonReturn)
        }

        /// Attach files.
        func webView(_ web: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor ([URL]?) -> Void) {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            completionHandler(panel.runModal() == .OK ? panel.urls : nil)
        }

        /// The hub starts again, or the network changes: another address of the hub can answer.
        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let cause = error as NSError
            if cause.code == NSURLErrorCancelled || (cause.domain == "WebKitErrorDomain" && cause.code == 102) { return }
            guard TextView.shouldRetry(error) else {
                web.loadHTMLString("<p>Cannot load Text. Use Reconnect to try again.</p>", baseURL: nil)
                Task { [weak web, ref] in
                    let before = HubRoutes.shared.resolve(ref.hub)
                    await HubRoutes.shared.probe(ref.hub)
                    if web?.window != nil, HubRoutes.shared.resolve(ref.hub) != before { AppModel.shared.reconnect(ref) }
                }
                return
            }
            Task { [weak self, weak web] in
                try? await Task.sleep(for: .seconds(3))
                if let self, let web, web.window != nil { self.load(web) }
            }
        }

        func webViewWebContentProcessDidTerminate(_ web: WKWebView) { load(web) }
    }
}

/// The web view of a text pane. A click in it focuses its pane (KeyRouter).
final class TextWeb: WKWebView {
    var ref: TerminalRef?
    var hasFocus: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }
}

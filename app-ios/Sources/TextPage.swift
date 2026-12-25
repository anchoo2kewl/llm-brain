import SwiftUI
import UIKit
import WebKit

/// The hub's Text page of a session: the conversation, the message box, the question and the messages that wait.
struct TextPage: UIViewRepresentable {
    let url: URL
    /// A change loads the page again.
    let reloads: Int
    let failed: (Error) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(failed: failed) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // The dark theme, as on the app's other hub pages.
        configuration.userContentController.addUserScript(
            WKUserScript(source: PhonePage.earlyScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.overrideUserInterfaceStyle = .dark
        web.isOpaque = false // no white screen before the page draws
        web.backgroundColor = UIColor(Look.background)
        web.scrollView.backgroundColor = UIColor(Look.background)
        web.scrollView.keyboardDismissMode = .interactive
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let its = context.coordinator
        its.failed = failed
        guard its.shown?.url != url || its.shown?.reloads != reloads else { return }
        its.shown = (url, reloads)
        web.load(URLRequest(url: url))
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.load(URLRequest(url: URL(string: "about:blank")!)) // the page stops its requests at once
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var shown: (url: URL, reloads: Int)?
        var failed: (Error) -> Void

        init(failed: @escaping (Error) -> Void) { self.failed = failed }

        /// Links go to the browser, except this session's own page: this view has no way back from another page.
        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, let shown, action.targetFrame?.isMainFrame != false else { return decisionHandler(.cancel) }
            let link = link(url, on: shown.url)
            if url.scheme == "about" || link == .inside && url.path == shown.url.path && url.query == shown.url.query {
                return decisionHandler(.allow)
            }
            if link != .block { UIApplication.shared.open(url) }
            decisionHandler(.cancel)
        }

        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, let shown, link(url, on: shown.url) != .block { UIApplication.shared.open(url) }
            return nil
        }

        private func link(_ url: URL, on page: URL) -> LinkPolicy {
            (try? HubURL.validate(page.absoluteString)).map { LinkPolicy.decide(url, hub: $0) } ?? .block
        }

        /// The page asks before a stop when the person's setting says so.
        func webView(_ web: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor (Bool) -> Void) {
            var top = web.window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            guard let top else { return completionHandler(false) }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            top.present(alert, animated: true)
        }

        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failed(error) }
        }

        func webViewWebContentProcessDidTerminate(_ web: WKWebView) { web.reload() }
    }
}

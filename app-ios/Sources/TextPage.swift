import SwiftUI
import UIKit
import WebKit

/// The hub's Text page of a session: the conversation, the message box, the question and the messages that wait.
struct TextPage: UIViewRepresentable {
    let url: URL
    /// A change loads the page again.
    let reloads: Int
    let openPage: (String) -> Void
    let failed: (Error) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(openPage: openPage, failed: failed) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // The dark theme, as on the app's other hub pages.
        configuration.userContentController.addUserScript(
            WKUserScript(source: PhonePage.earlyScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.overrideUserInterfaceStyle = .dark
        web.isOpaque = false // no white screen before the page draws
        web.backgroundColor = UIColor(Look.background)
        web.scrollView.panGestureRecognizer.allowedScrollTypesMask = .all
        web.scrollView.backgroundColor = UIColor(Look.background)
        web.scrollView.keyboardDismissMode = .interactive
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let its = context.coordinator
        its.openPage = openPage
        its.failed = failed
        guard its.shown?.url != url || its.shown?.reloads != reloads else { return }
        its.shown = (url, reloads)
        web.load(HubClient.pageRequest(url))
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.load(URLRequest(url: URL(string: "about:blank")!)) // the page stops its requests at once
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var shown: (url: URL, reloads: Int)?
        var openPage: (String) -> Void
        var failed: (Error) -> Void

        init(openPage: @escaping (String) -> Void, failed: @escaping (Error) -> Void) {
            self.openPage = openPage
            self.failed = failed
        }

        /// Keep this session here. Open other Hub links in the app.
        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame == false, let url = action.request.url, HubURL.sessionPreview(url, on: web.url) {
                return decisionHandler(.allow)
            }
            guard let url = action.request.url, let shown, action.targetFrame?.isMainFrame != false else { return decisionHandler(.cancel) }
            decisionHandler(route(url, on: shown.url))
        }

        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, let shown { _ = route(url, on: shown.url) }
            return nil
        }

        private func route(_ url: URL, on page: URL) -> WKNavigationActionPolicy {
            switch HubRoute.textLink(url, on: page) {
            case .stay: return .allow
            case .page(let path): openPage(path)
            case .browser: UIApplication.shared.open(url)
            case .block: break
            }
            return .cancel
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
            if !LinkPolicy.cancelled(error as NSError) { failed(error) }
        }

        func webViewWebContentProcessDidTerminate(_ web: WKWebView) { web.reload() }
    }
}

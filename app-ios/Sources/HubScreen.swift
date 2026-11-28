import SwiftUI
import UIKit
import WebKit

/// One hub's own web pages, which have a phone layout. The app adds only a small bar.
struct HubScreen: View {
    let close: () -> Void
    @StateObject private var model: HubWeb
    @Environment(\.scenePhase) private var phase

    init(addresses: [String], close: @escaping () -> Void) {
        self.close = close
        _model = StateObject(wrappedValue: HubWeb(addresses: addresses))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: close) { Label("Hubs", systemImage: "list.bullet") }
                Spacer()
                Text(URL(string: model.origin)?.host ?? model.origin).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button(action: model.reload) { Label("Reload", systemImage: "arrow.clockwise") }
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            if let failure = model.failure {
                VStack(spacing: 12) {
                    Text("Cannot reach the hub.").font(.headline)
                    Text(failure).font(.footnote).multilineTextAlignment(.center)
                    Text("Check that Tailscale is connected on this device.").font(.footnote)
                    Button("Try again", action: model.reload)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WebContainer(web: model.web)
            }
        }
        // The network can change while the app is not on the screen.
        .onChange(of: phase) { now in
            if now == .active { model.resume() }
        }
    }
}

private struct WebContainer: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
final class HubWeb: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    @Published var failure: String?
    /// The address in use. The link rules apply to it.
    @Published private(set) var origin: String
    let web: WKWebView
    private let addresses: [String]
    private var node: String?
    private var checking = false
    private var downloadTargets: [ObjectIdentifier: URL] = [:]

    private enum Reason { case open, reload, resume, failed(String) }

    init(addresses: [String]) {
        self.addresses = addresses
        origin = addresses[0]
        web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        if addresses.count > 1 { check(.open) } else { load() }
    }

    private func load(_ url: URL? = nil) {
        if let url = url ?? URL(string: origin + "/") { web.load(URLRequest(url: url)) }
    }

    func reload() {
        if addresses.count > 1 { check(.reload) } else { reloadHere() }
    }

    func resume() {
        if addresses.count > 1 { check(.resume) }
    }

    private func reloadHere() {
        let failed = failure != nil
        failure = nil
        if failed || web.url == nil { load() } else { web.reload() }
    }

    /// Ask each address, then move to another one only if the address in use does not answer.
    private func check(_ reason: Reason) {
        if checking {
            // The check that runs can still move the page. Until then, show why it did not load.
            if case .failed(let message) = reason { failure = message }
            return
        }
        checking = true
        Task {
            let answers = await HubProbe.ask(addresses)
            checking = false
            var current: String? = origin
            if case .open = reason { current = nil }
            let best = HubRoute.choose(answers, first: addresses[0], expected: node, current: current)
            if let best { node = best.node }
            if let best, best.address != origin {
                let page = HubRoute.moved(web.url, from: origin, to: best.address)
                origin = best.address
                failure = nil
                load(page)
                return
            }
            switch reason {
            case .open: load()
            case .reload: reloadHere()
            case .resume: if best != nil && failure != nil { reloadHere() }
            case .failed(let message): failure = message
            }
        }
    }

    // MARK: links

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        switch LinkPolicy.decide(url, hub: origin) {
        case .inside:
            decisionHandler(action.shouldPerformDownload ? .download : .allow)
        case .external:
            if action.targetFrame?.isMainFrame != false { UIApplication.shared.open(url) }
            decisionHandler(.cancel)
        case .block:
            decisionHandler(.cancel)
        }
    }

    /// A link with target="_blank" opens here. The navigation rules above apply to it first.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        switch LinkPolicy.decide(url, hub: origin) {
        case .inside: webView.load(action.request)
        case .external: UIApplication.shared.open(url)
        case .block: break
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        // A cancelled load, and a load that became a download (WebKit error 102), are not failures.
        if nsError.code == NSURLErrorCancelled || (nsError.domain == "WebKitErrorDomain" && nsError.code == 102) { return }
        if addresses.count > 1 { check(.failed(error.localizedDescription)) } else { failure = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: downloads

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let isFile = disposition.lowercased().hasPrefix("attachment") || !response.canShowMIMEType
        decisionHandler(isFile ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(safeFileName(suggestedFilename))
        downloadTargets[ObjectIdentifier(download)] = target
        completionHandler(target)
    }

    /// A redirect must not take a download off the hub.
    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  decisionHandler: @escaping @MainActor (WKDownload.RedirectPolicy) -> Void) {
        let inside = request.url.map { LinkPolicy.decide($0, hub: origin) == .inside } ?? false
        decisionHandler(inside ? .allow : .cancel)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) { remove(file) }
    }

    /// Each download has its own temporary folder.
    private func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        // An iPad shows this as a popover, which needs a place on the screen.
        share.popoverPresentationController?.sourceView = web
        share.popoverPresentationController?.sourceRect = CGRect(x: web.bounds.midX, y: web.bounds.midY, width: 1, height: 1)
        share.completionWithItemsHandler = { [weak self] _, _, _, _ in
            Task { @MainActor in self?.remove(file) }
        }
        if !present(share) { remove(file) }
    }

    // MARK: JavaScript dialogs

    private func present(_ controller: UIViewController) -> Bool {
        var top = web.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        // UIKit drops a dialog on a screen that opens or closes, and WebKit then gets no answer.
        guard let presenter = top, !presenter.isBeingPresented, !presenter.isBeingDismissed else { return false }
        presenter.present(controller, animated: true)
        return true
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        if !present(alert) { completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        if !present(alert) { completionHandler(false) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text ?? "")
        })
        if !present(alert) { completionHandler(nil) }
    }
}

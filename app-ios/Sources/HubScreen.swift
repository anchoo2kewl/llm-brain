import SwiftUI
import UIKit
import WebKit

/// One hub's own web pages, which have a phone layout. The app adds only a small bar.
struct HubScreen: View {
    let close: () -> Void
    @StateObject private var model: HubWeb
    @Environment(\.scenePhase) private var phase
    @AppStorage("textZoom") private var zoom = PhonePage.defaultZoom
    @State private var console = false
    /// The hub's setting, kept so that no other view shows first. Nil: the hub has no Text pages.
    @AppStorage private var phoneView: String?
    @StateObject private var reader = ReaderModel()
    @State private var leftAt: Date?
    @State private var networkChangedAway = false
    /// Kept when a refresh fails: a change of this would replace the input box and close the keyboard.
    @State private var shell: Bool
    /// Questions answered or hidden, an answer on its way, and why the last one failed.
    @ObservedObject private var answers = AnswerMemory.shared
    @State private var answering: Set<TerminalRef> = []
    @State private var answerProblem: (identity: AnswerAsk.Identity, text: String)?
    /// The question whose answer wants typed text now: the input box sends its text to that session, with Enter.
    @State private var typing: AnswerAsk.Identity?
    @State private var focusInput = 0
    @Binding private var drafts: [TerminalRef: String]

    /// The count of network changes. The connection from before a change is often dead.
    let networkChanges: Int

    /// The session on the screen, if it is one, and all sessions, to move between them.
    let current: TerminalRef?
    /// The hub of the pages, also when no session is open.
    let hub: String
    let board: SessionBoard
    let open: (TerminalRef) -> Void
    let openPage: (String) -> Void

    init(addresses: [String], start: String?, node: String?, path: String, hub: String, current: TerminalRef?, drafts: Binding<[TerminalRef: String]>,
         board: SessionBoard, networkChanges: Int, open: @escaping (TerminalRef) -> Void,
         openPage: @escaping (String) -> Void, close: @escaping () -> Void) {
        (self.current, self.hub, self.board, self.open, self.openPage, self.close) = (current, hub, board, open, openPage, close)
        self.networkChanges = networkChanges
        _drafts = drafts
        _phoneView = AppStorage("phoneView#\(hub)")
        _shell = State(initialValue: board.everything.first { $0.ref == current }?.terminal.provider == "shell")
        // A session is the native terminal. The web view keeps the other pages.
        let native = current.map { ref in
            (id: ref.id, host: board.everything.first { $0.ref == ref }?.terminal.host ?? "",
             zoom: UserDefaults.standard.object(forKey: "textZoom") as? Double ?? PhonePage.defaultZoom)
        }
        _model = StateObject(wrappedValue: HubWeb(addresses: addresses, start: start, node: node, path: path, native: native))
    }

    var body: some View {
        VStack(spacing: 0) {
            // With the keyboard up, the page needs the room.
            if !model.keyboardUp { bar }
            if model.dropped && model.onTerminal && model.failure == nil { droppedBanner }
            if let failure = model.failure {
                VStack(spacing: 12) {
                    Text("Cannot reach the hub.").font(.hub(.headline))
                    Text(failure).font(.hub(.footnote)).multilineTextAlignment(.center)
                    Text("Open Tailscale on this device and make sure that it is connected.").font(.hub(.footnote))
                        .multilineTextAlignment(.center)
                    Button("Try again", action: model.reload).font(.hub(.body, bold: true))
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The terminal stays under the Reader: the input box sends through its connection.
                ZStack {
                    Group {
                        if let page = textPage {
                            TextPage(url: page, reloads: model.reloads, openPage: { path in
                                if let id = PhonePage.terminalID(URL(string: path)) {
                                    if id == current?.id {
                                        console = true
                                    } else {
                                        open(TerminalRef(hub: hub, id: id))
                                    }
                                } else {
                                    openPage(path)
                                }
                            }, failed: model.pageFailed)
                        } else if let term = model.nativeOnScreen {
                            NativeTerminalPane(term: term, link: term.link, zoom: zoom, typesDirectly: directInput,
                                               zoomChanged: { zoom = $0 }, reload: model.reload)
                        } else {
                            VStack(spacing: 0) {
                                WebContainer(web: model.web)
                                if let line = model.meterLine { MeterLine(text: line) }
                            }
                        }
                    }
                    .opacity(drafting ? 0 : 1)
                    .allowsHitTesting(!drafting)
                    .accessibilityHidden(drafting)
                    if (showsReader || drafting) && textPage == nil {
                        ReaderView(model: reader, hasTranscript: transcript != nil, store: EchoStore.shared, echoKey: echoKey,
                                   retry: retry)
                    }
                }
                if model.onTerminal && !model.showsAll && textPage == nil, let ask = question {
                    AnswerPanel(ask: ask, busy: answering.contains(ask.identity.ref),
                                captureKeys: draft(shownRef).wrappedValue.isEmpty && !model.keyboardUp,
                                problem: answerProblem?.identity == ask.identity ? answerProblem?.text ?? "" : "",
                                choose: { choose($0, of: ask) }, hide: {
                                    answers.hide(ask.identity)
                                    answerProblem = nil
                                })
                        .id(ask.identity)
                }
                if model.onTerminal && !model.showsAll && textPage == nil {
                    TerminalInput(model: model, shell: shell, direct: directInput, drafting: drafting,
                                  backToTerminal: {
                                      typing = nil
                                      model.show(all: false, direct: true)
                                  }, echoKey: echoKey,
                                  newest: { reader.newest(terminal: model.terminalID ?? current?.id) },
                                  answer: typing != nil && typing?.ref == shownRef ? { await answerText($0) } : nil,
                                  focusRequest: focusInput, text: draft(shownRef))
                        .id(shownRef)
                }
            }
        }
        .background(Look.background.ignoresSafeArea())
        // The network can change while the app is not on the screen.
        .onChange(of: phase) { now in
            if now == .background { leftAt = Date() }
            if now == .active {
                let longAway = leftAt.map { PhonePage.reconnects(afterAway: -$0.timeIntervalSinceNow) } ?? false
                model.resume(reconnect: longAway || networkChangedAway)
                (leftAt, networkChangedAway) = (nil, false)
            }
        }
        .onChange(of: networkChanges) { _ in
            if phase == .active { model.resume(reconnect: true) } else { networkChangedAway = true }
        }
        // A new question with buttons, the end of the question, or another session: the box is a message box again.
        // An old failure is not shown for a question that comes again later.
        .onChange(of: question?.identity) { identity in
            if identity != nil { typing = nil }
            answerProblem = nil
        }
        // Only a row that is there and asks no more: a missing row is no end of the question.
        .onChange(of: shown.map { $0.askKind == "question" }) { if $0 == false { typing = nil } }
        .onChange(of: shownRef) { _ in typing = nil }
        .onChange(of: session?.provider) { provider in
            if let provider { shell = provider == "shell" }
        }
        .onAppear {
            model.web.pageZoom = zoom
            if textPage == nil { model.startNative() }
        }
        // The Text page needs no terminal connection, which is also a tmux client of this phone's size.
        .onChange(of: textPage == nil) { if !$0 || model.failure == nil { model.terminalShows($0) } }
        .onChange(of: model.failure == nil) { if $0 && textPage == nil { model.startNative() } }
        .task(id: "\(model.origin) \(model.addressKnown) \(phase == .active)") {
            guard phase == .active, model.addressKnown, let prefs = await HubProbe.prefs(model.origin) else { return }
            guard !Task.isCancelled else { return }
            let setting = PhonePage.phoneView(prefs)
            phoneView = setting
        }
        .task(id: readerTarget) {
            if let target = readerTarget {
                reader.start(session: target.session, terminal: target.terminal, origin: target.origin,
                             echoKey: EchoStore.key(hub: hub, terminal: target.terminal))
            } else {
                reader.stop()
            }
        }
        .onDisappear {
            reader.stop()
            model.leave()
        }
        .onChange(of: zoom) { model.web.pageZoom = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = model.web.window ?? model.native?.view.window else { return }
            // The part of this window that the keyboard covers. An iPad window need not fill the screen.
            let covered = window.convert(frame, from: nil).intersection(window.bounds)
            model.keyboard(up: PhonePage.keyboardCovers(height: covered.height, width: covered.width,
                                                        windowWidth: window.bounds.width))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            model.keyboard(up: false)
        }
    }

    private var session: Terminal? { board.everything.first { $0.ref == current }?.terminal }

    /// The terminal that the page shows, which the input box sends to. It can differ from `current`, and a link on
    /// the hub pages can open one with no `current`.
    private var shown: Terminal? {
        guard let id = model.terminalID else { return session }
        return board.everything.first { $0.ref == TerminalRef(hub: hub, id: id) }?.terminal
    }

    /// "All terminal buttons" asks for the page's own controls, so the Reader gives way.
    private var showsReader: Bool { !console && !shell && model.onTerminal && model.failure == nil && !model.showsAll }

    private var drafting: Bool {
        PhonePage.showsDraft(terminal: model.onTerminal && model.failure == nil, all: model.showsAll, reader: showsReader, shell: shell, direct: directInput)
    }

    private var directInput: Bool {
        PhonePage.directInput(enabled: model.typesDirectly, reader: showsReader, shell: shell, answering: typing != nil && typing?.ref == shownRef)
    }


    /// The hub's Text page of the session, in place of the Reader. The page has its own message box, question and
    /// waiting messages. The home network gateway passes only the terminal, so the Reader stays there.
    private var textPage: URL? {
        guard showsReader, !shell, phoneView != nil, model.addressKnown, LanPins.shared.pin(for: model.origin) == nil,
              model.nativeOnScreen != nil, let id = current?.id else { return nil }
        return URL(string: model.origin + PhonePage.textPage(id))
    }

    /// What the Reader reads while it is on the screen and the app is in front. Nil stops it.
    /// The terminal on the page, and its transcript. A terminal that ends leaves the session list, but the Reader
    /// keeps the transcript it read for that terminal.
    private var transcript: (terminal: Int64, session: Int64)? {
        guard let terminal = model.terminalID ?? current?.id else { return nil }
        if let id = shown?.sessionId, id > 0 { return (terminal, id) }
        return reader.session(of: terminal).map { (terminal, $0) }
    }

    /// Where the Reader's bubbles of the shown terminal are kept. Without a transcript (a shell, or a CLI before it
    /// writes one) there are no bubbles: the Reader cannot show them, so a failed text stays in the box.
    private var echoKey: String? {
        guard !shell, transcript != nil, let terminal = model.terminalID ?? current?.id else { return nil }
        return EchoStore.key(hub: hub, terminal: terminal)
    }

    private var shownRef: TerminalRef? { (model.terminalID ?? current?.id).map { TerminalRef(hub: hub, id: $0) } }

    /// The unsent text of one session: it must never go to another one. A send that ends later clears its own.
    private func draft(_ ref: TerminalRef?) -> Binding<String> {
        let ref = ref ?? TerminalRef(hub: hub, id: 0)
        return Binding(get: { drafts[ref] ?? "" }, set: { drafts[ref] = $0 })
    }

    /// The question of the shown session, when it has buttons and the person did not answer or hide it.
    private var question: AnswerAsk? {
        guard let ref = shownRef, let terminal = shown, let ask = Answers.ask(terminal, ref: ref), answers.shows(ask) else { return nil }
        return ask
    }

    /// Sends only the keys of the answer, one answer at a time. An answer that wants text then opens the keyboard.
    private func choose(_ choice: AskChoice, of ask: AnswerAsk) {
        let ref = ask.identity.ref
        guard !answering.contains(ref), let keys = choice.keys else { return }
        // The same rule as the native terminal: no keys to an address that is not known to be this hub.
        guard model.addressKnown else {
            answerProblem = (ask.identity, "Not sent: the app still checks the hub's address. Try again.")
            return
        }
        answering.insert(ref)
        answerProblem = nil
        Task {
            let failure = await Answers.send(origin: model.origin, terminal: ref.id, json: ["keys": keys])
            answering.remove(ref)
            if let failure {
                // Not for a question that the person hid meanwhile.
                if answers.shows(ask) && answers.current(ask.identity) { answerProblem = (ask.identity, failure) }
                return
            }
            answers.answered(ask.identity)
            // A late reply after a switch of session, after another question came, or after the question ended must not
            // open the keyboard. The hub's newest list says it (this view's `board` is the one from the tap).
            if choice.text == true && shownRef == ref && answers.stillAsks(ask.identity) {
                typing = ask.identity
                focusInput += 1
            }
        }
    }

    /// The typed text of an answer and its Enter.
    private func answerText(_ text: String) async -> String? {
        guard let pending = typing else { return "Not sent." }
        let ref = pending.ref
        guard model.addressKnown else { return "Not sent: the app still checks the hub's address. Try again." }
        let failure = await Answers.send(origin: model.origin, terminal: ref.id, json: ["text": text, "keys": ["Enter"]])
        // Only this answer's mode: another question can have asked for text meanwhile.
        if failure == nil && typing == pending { typing = nil }
        return failure
    }

    /// Sends a failed bubble's text again.
    private func retry(_ echo: Echo) {
        guard let key = echoKey else { return }
        EchoStore.shared.retry(echo.id, key: key, after: reader.newest(terminal: model.terminalID ?? current?.id))
        Task { EchoStore.shared.mark(echo.id, key: key, await model.send(echo.text) ? .accepted : .failed) }
    }

    private var readerTarget: ReaderTarget? {
        guard showsReader || drafting, textPage == nil, phase == .active, let transcript else { return nil }
        return ReaderTarget(session: transcript.session, terminal: transcript.terminal, origin: model.origin)
    }

    private var droppedBanner: some View {
        HStack(spacing: 8) {
            ProgressView().tint(Look.waiting)
            Text("Connection lost. Connecting again…").font(.hub(.footnote)).foregroundStyle(Look.waiting)
            Spacer(minLength: 4)
            Button("Reload", action: model.reload).font(.hub(.footnote, bold: true)).frame(minHeight: 44)
        }
        .padding(.horizontal, 12)
        .background(Look.card)
    }

    @State private var links: [URL] = []
    @State private var showLinks = false

    private var sessionLinks: some View {
        barButton("Session links", "link") {
            guard let ref = shownRef else { return }
            let recent = reader.linkText(for: ref.id, at: model.origin)
            links = ReaderLinks.recent(recent + "\n" + (model.nativeOnScreen?.view.linkText() ?? ""))
            showLinks = true
        }
    }

    private var bar: some View {
        sessionBar.sheet(isPresented: $showLinks, onDismiss: { links = [] }) {
            NavigationStack {
                List {
                    if links.isEmpty { Text("No web links found on the terminal screen or in recent messages.") }
                    ForEach(links, id: \.absoluteString) { url in
                        Button {
                            showLinks = false
                            UIApplication.shared.open(url)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(url.host ?? "", systemImage: "safari").bold()
                                Text(url.absoluteString).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("For AWS, use a device link. Check the code before you approve. A desktop localhost callback cannot finish on this device.")
                        .font(.footnote)
                }
                .navigationTitle("Session links")
                .toolbar { Button("Done") { showLinks = false } }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: model.onTerminal ? shownRef : nil) { _ in showLinks = false; links = [] }
        .onChange(of: current) { _ in console = false }
        // The terminal opens at its prompt the next time. The draft's text stays.
        .onChange(of: console) { if !$0 { model.show(all: model.showsAll, direct: true) } }
    }

    private var sessionBar: some View {
        HStack(spacing: 2) {
            barButton("Sessions", "chevron.left", action: close)
            title.frame(maxWidth: .infinity, alignment: .leading)
            waiting
            if model.onTerminal && shownRef != nil && textPage == nil { sessionLinks }
            if model.onTerminal && !shell && !model.showsAll && model.failure == nil {
                barButton(console ? "Back to conversation" : "Show the terminal", console ? "text.bubble" : "terminal") { console.toggle() }
            }
            switcher
            more
        }
        .padding(.horizontal, 4)
    }

    private var more: some View {
        Menu {
            Button { zoom = PhonePage.zoom(zoom, steps: 1) } label: { Label("Larger text", systemImage: "plus.magnifyingglass") }
            Button { zoom = PhonePage.zoom(zoom, steps: -1) } label: { Label("Smaller text", systemImage: "minus.magnifyingglass") }
            if (model.onTerminal || model.showsAll) && model.failure == nil {
                Button {
                    // The hub pages can have moved to another terminal: that one opens, natively.
                    if model.showsAll, let id = model.terminalID, id != current?.id {
                        open(TerminalRef(hub: hub, id: id))
                    } else {
                        model.show(all: !model.showsAll, direct: model.typesDirectly)
                    }
                } label: {
                    Label(model.showsAll ? "Terminal only" : "All terminal buttons (chat, close, files)",
                          systemImage: model.showsAll ? "arrow.up.left.and.arrow.down.right" : "slider.horizontal.3")
                }
            }
            if model.onTerminal && model.failure == nil {
                if !showsReader && !shell && !model.showsAll && typing == nil {
                    Button { model.show(all: false, direct: !model.typesDirectly) } label: {
                        Label(model.typesDirectly ? "Write a draft" : "Back to terminal",
                              systemImage: "character.cursor.ibeam")
                    }
                }
                // The same meter on the native and on the web terminal, to compare the two.
                Button {
                    if let term = model.nativeOnScreen { term.metering.toggle() } else { model.meter(!model.metering) }
                } label: { Label("Scroll speed (on or off)", systemImage: "speedometer") }
            }
            Button(action: model.reload) { Label("Reload", systemImage: "arrow.clockwise") }
            if phoneView != nil {
                Button { openPage("/chats/new") } label: { Label("New text session", systemImage: "square.and.pencil") }
                Button { openPage("/kits") } label: { Label("Kits and modes", systemImage: "shippingbox") }
                Button { openPage("/instincts") } label: { Label("Instincts", systemImage: "lightbulb") }
                Button { openPage("/settings") } label: { Label("Hub settings", systemImage: "gearshape") }
            }
            // Page history would load a page behind the native terminal: one more hidden tmux client.
            if RouteGate.showsPageHistory(nativeOnScreen: model.nativeOnScreen != nil) {
                Button { model.web.goBack() } label: { Label("Back", systemImage: "arrow.uturn.backward") }
            }
        } label: {
            Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("More")
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            let label = session.map(SessionLabel.init)
            Text(label.map { $0.title.isEmpty ? $0.tool : $0.title } ?? "Hub pages").font(.hub(.footnote, bold: true))
                .lineLimit(1)
            Text(session.map { "\($0.lockPrefix)\($0.stateLabel) · \(SessionLabel($0).meta)" } ?? URL(string: model.origin)?.host ?? model.origin)
                .font(.hub(.caption2)).foregroundStyle(Look.muted).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// One tap to the next session that waits for you.
    @ViewBuilder private var waiting: some View {
        let others = board.needsYou.map(\.ref).filter { $0 != current }
        if !others.isEmpty {
            Button {
                if let next = nextNeeds(board.needsYou.map(\.ref), current: current) { open(next) }
            } label: {
                Label("\(others.count)", systemImage: "exclamationmark.bubble.fill")
                    .font(.hub(.subheadline, bold: true)).foregroundStyle(Look.waiting)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Next session that needs you. \(others.count) waiting.")
        }
    }

    private var switcher: some View {
        Menu {
            ForEach(board.everything) { entry in
                Button {
                    open(entry.ref)
                } label: {
                    Label("\(entry.terminal.lockPrefix)\(SessionLabel(entry.terminal).text) · \(entry.terminal.host) · \(entry.terminal.stateLabel)",
                          systemImage: entry.ref == current ? "checkmark" : "terminal")
                }
            }
        } label: {
            Image(systemName: "rectangle.stack").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Switch session")
    }

    private func barButton(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(label)
    }
}

private struct ReaderTarget: Hashable {
    let session: Int64
    let terminal: Int64
    let origin: String
}

private final class LinkReports: NSObject, WKScriptMessageHandler {
    private weak var web: HubWeb?
    init(_ web: HubWeb) { self.web = web }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let state = message.body as? String else { return }
        Task { @MainActor [weak web] in web?.linkReport(state) }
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
    @Published private(set) var keyboardUp = false
    /// True while the page on the screen is a terminal, however the person got there.
    @Published private(set) var onTerminal = false
    /// The terminal on the page. The terminal page's own swipe can open another one.
    @Published private(set) var terminalID: Int64?
    /// What a terminal page shows besides the terminal and its row of keys.
    @Published private(set) var showsAll = false
    @Published private(set) var typesDirectly = true
    /// True from the loss of the terminal's connection until the next one works.
    @Published private(set) var dropped = false
    /// The address in use. The link rules apply to it.
    @Published private(set) var origin: String
    let web: WKWebView
    /// The native terminal of a session. "All terminal buttons" shows the hub's web terminal page in its place:
    /// only one of them is connected, as each connection is one more tmux client.
    private(set) var native: NativeTerm?
    var nativeOnScreen: NativeTerm? { showsAll ? nil : native }
    /// The web terminal's line of More > Scroll speed, nil while it is off.
    @Published private(set) var meterLine: String?
    private var meterTask: Task<Void, Never>?
    var metering: Bool { meterLine != nil }
    private let addresses: [String]
    private var node: String?
    private var probe: Task<Void, Never>?
    @Published private var gate: RouteGate
    /// Counts the reloads of the Text page.
    @Published private(set) var reloads = 0
    /// The address in use is this hub's (RouteGate).
    var addressKnown: Bool { gate.known }
    private var downloadTargets: [ObjectIdentifier: URL] = [:]

    private enum Reason { case open, reload, resume, failed(String) }

    /// The app's copies of the hub's two terminal fonts, as a script. Nil when the build lacks one.
    private static let fontScript: String? = {
        func base64(_ name: String) -> String? {
            Bundle.main.url(forResource: name, withExtension: "ttf")
                .flatMap { try? Data(contentsOf: $0) }?.base64EncodedString()
        }
        guard let regular = base64("JetBrainsMonoNerdFont-Regular"), let bold = base64("JetBrainsMonoNerdFont-Bold")
        else { return nil }
        return PhonePage.fontScript(regular: regular, bold: bold)
    }()

    /// The page to open, and the address that the session list uses, when it knows one.
    private let path: String

    /// `node` is the machine that the session list found. An address that answers as another machine is never used.
    init(addresses: [String], start: String?, node: String?, path: String,
         native terminal: (id: Int64, host: String, zoom: Double)? = nil) {
        self.addresses = addresses
        self.node = node
        self.path = path
        origin = start ?? addresses[0]
        gate = RouteGate(start: start, addresses: addresses.count)
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: PhonePage.earlyScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.addUserScript(
            WKUserScript(source: PhonePage.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        // WebKit keeps its handler for as long as the view lives, so the handler must not keep this object.
        web.configuration.userContentController.add(LinkReports(self), name: "bh")
        web.overrideUserInterfaceStyle = .dark
        // No white screen before a page draws.
        web.isOpaque = false
        web.backgroundColor = UIColor(Look.terminal)
        web.scrollView.panGestureRecognizer.allowedScrollTypesMask = .all
        web.scrollView.backgroundColor = UIColor(Look.terminal)
        web.navigationDelegate = self
        web.uiDelegate = self
        // The app's edge swipe goes back (PhonePage.back). WebKit's own swipe would go back one page, and the
        // terminal page's touch handlers can hold it. More > Back keeps the page history.
        web.allowsBackForwardNavigationGestures = false
        if let terminal {
            let term = NativeTerm(id: terminal.id, host: terminal.host, zoom: terminal.zoom) { [weak self] in
                self?.origin ?? addresses[0]
            }
            // Another address of the hub can answer when this one does not.
            term.link.dropped = { [weak self] in
                if let self, self.addresses.count > 1 { self.check(.resume) }
            }
            native = term
            onTerminal = true
        }
        Task {
            // The page's font download stops only when the view also has the app's copy of the fonts.
            if let fonts = Self.fontScript,
               let rule = try? await WKContentRuleListStore.default()
                .compileContentRuleList(forIdentifier: "hub-fonts", encodedContentRuleList: PhonePage.fontRule) {
                web.configuration.userContentController.add(rule)
                web.configuration.userContentController.addUserScript(
                    WKUserScript(source: fonts, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            // The home network gateway's key must be in the view before the first request.
            for cookie in LanPins.shared.cookies() {
                await web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
            }
            if start == nil && addresses.count > 1 { check(.open) } else { load() }
        }
    }

    /// The page, its files and its terminal socket all ask here about a certificate.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let answer = LanPins.shared.answer(challenge)
        completionHandler(answer.0, answer.1)
    }

    private var firstPage: URL? { URL(string: origin + path) }

    private func load(_ url: URL? = nil) {
        // The native terminal connects to `origin` itself. A page waits for the address check (RouteGate).
        guard gate.webMayLoad(native: native != nil), nativeOnScreen == nil else { return }
        if let url = url ?? firstPage { web.load(URLRequest(url: url)) }
    }

    func reload() {
        if addresses.count > 1 { check(.reload) } else { reloadHere() }
    }

    func resume(reconnect: Bool) {
        if reconnect, let term = nativeOnScreen { term.link.reconnect() }
        if reconnect { web.evaluateJavaScript("window.bhLink && window.bhLink.reconnect()", completionHandler: nil) }
        if addresses.count > 1 { check(.resume) }
    }

    /// The terminal page says when its connection works or ends. A hub with more addresses may need another one.
    fileprivate func linkReport(_ state: String) {
        if state.hasPrefix("terminal:") {
            guard nativeOnScreen == nil, let url = web.url, PhonePage.isTerminal(url),
                  state == "terminal:" + url.absoluteString else { return }
            terminalID = PhonePage.terminalID(url)
            onTerminal = true
            tellPage()
            return
        }
        dropped = state == "down"
        if dropped && addresses.count > 1 { check(.resume) }
    }

    /// Close the keyboard, also when it types into the page.
    func hideKeyboard() {
        web.endEditing(true)
        native?.view.endEditing(true)
    }

    /// The text and Enter. False when the terminal's connection cannot take it.
    func send(_ text: String) async -> Bool {
        if let term = nativeOnScreen { return await term.link.send(text) }
        return await ask("return window.bhLink ? await window.bhLink.send(value) : false", text)
    }

    func press(_ key: String) async -> Bool {
        if let term = nativeOnScreen { return term.link.press(key) }
        return await ask("return !!(window.bhLink && window.bhLink.key(value))", key)
    }

    /// The value goes to the page as data, never as a part of the script.
    private func ask(_ body: String, _ value: String) async -> Bool {
        guard onTerminal, failure == nil else { return false }
        let answer = try? await web.callAsyncJavaScript(body, arguments: ["value": value], in: nil, contentWorld: .page)
        return answer as? Bool == true
    }

    /// The native terminal connects when its address is known (RouteGate).
    func startNative() {
        if gate.want() {
            nativeOnScreen?.link.start()
        } else if gate.needsCheck {
            check(.open)
        }
    }

    /// The person went to the terminal, or to the Text page.
    func terminalShows(_ on: Bool) {
        if on { return startNative() }
        gate.rest()
        native?.link.stop()
    }

    /// The screen closed: no address check that still runs may connect the native terminal.
    func leave() {
        gate.leave()
        probe?.cancel()
        probe = nil
        native?.link.stop()
    }

    /// After an address check: the native terminal that waited for it connects, to `origin`.
    private func startChecked(found: Bool) {
        if gate.checked(found: found), let term = nativeOnScreen { term.link.start() }
    }

    private func reloadHere() {
        let failed = failure != nil
        failure = nil
        reloads += 1
        if let term = nativeOnScreen {
            // No address has answered as this hub yet: say so, and do not connect.
            if !gate.known { failure = "No address of this hub answered." } else if gate.mayConnect { term.link.restart() }
            return
        }
        if failed || web.url == nil { load() } else { web.reload() }
    }

    /// Ask each address, then move to another one only if the address in use does not answer.
    private func check(_ reason: Reason) {
        guard gate.beginCheck() else {
            // The check that runs can still move the page. Until then, show why it did not load.
            if case .failed(let message) = reason { failure = message }
            return
        }
        probe = Task {
            let answers = await HubProbe.ask(addresses, expected: node, current: origin)
            guard !Task.isCancelled else { return }
            gate.endCheck()
            var current: String? = origin
            if case .open = reason { current = nil }
            let best = HubRoute.choose(answers, first: addresses[0], expected: node, current: current)
            if let best { node = best.node }
            if let best, best.address != origin {
                let page = HubRoute.moved(web.url ?? firstPage, from: origin, to: best.address)
                origin = best.address
                failure = nil
                // A new origin needs a new connection.
                nativeOnScreen?.link.reconnect()
                startChecked(found: true)
                load(page)
                return
            }
            startChecked(found: best != nil)
            switch reason {
            // No address answered as this hub: the native terminal must not try one that may be another.
            case .open where native != nil && best == nil: failure = "No address of this hub answered."
            case .open: load()
            case .reload: reloadHere()
            case .resume: if best != nil && failure != nil { reloadHere() }
            case .failed(let message): failure = message
            }
        }
    }

    func keyboard(up: Bool) {
        // iOS reports the keyboard many times. Each report to the page can resize the terminal.
        if up == keyboardUp { return }
        keyboardUp = up
        native?.view.keyboardUp = up
        tellPage()
    }

    /// The web terminal's scroll meter (PhonePage.touchScroll, bhMeter): its samples every half second.
    func meter(_ on: Bool) {
        meterTask?.cancel()
        meterTask = nil
        meterLine = nil
        web.evaluateJavaScript("window.bhMeter && window.bhMeter.on(\(on))", completionHandler: nil)
        guard on else { return }
        let rate = Double(web.window?.screen.maximumFramesPerSecond ?? 60)
        meterLine = ScrollMeter().summary(frameRate: rate)
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                let json = try? await self.web.evaluateJavaScript("window.bhMeter ? window.bhMeter.samples() : ''") as? String
                if let meter = json.flatMap(ScrollMeter.init(page:)) { self.meterLine = meter.summary(frameRate: rate) }
            }
        }
    }

    func show(all: Bool, direct: Bool) {
        if metering { meter(false) }
        let swap = native != nil && all != showsAll
        (showsAll, typesDirectly) = (all, direct)
        if let native, swap {
            if all {
                native.link.stop()
                // Back to the terminal page in the history. A new load after the blank page would put the blank
                // page in the way of More > Back.
                if web.url?.scheme == "about", let page = web.backForwardList.backItem,
                   RouteGate.returnsInHistory(to: page.url, origin: origin) {
                    web.go(to: page)
                } else {
                    load()
                }
            } else {
                // The page's own connection goes before the native one comes back.
                web.load(URLRequest(url: URL(string: "about:blank")!))
                if gate.mayConnect { native.link.restart() }
            }
            onTerminal = true
        }
        tellPage()
    }

    private func tellPage() {
        web.evaluateJavaScript("window.bhPhone && (window.bhPhone.direct(\(typesDirectly)), window.bhPhone.all(\(showsAll)),"
                               + " window.bhPhone.keyboard(\(keyboardUp)))", completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        dropped = false
        let id = PhonePage.terminalID(webView.url)
        // Preserve focus on a reload of the explicit terminal view. Other pages report their controls at DOM ready.
        let reload = id != nil && id == terminalID && webView.url?.query == "view=term"
        onTerminal = nativeOnScreen != nil || (reload && onTerminal)
        terminalID = id
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        terminalID = PhonePage.terminalID(webView.url)
        tellPage()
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
        if LinkPolicy.cancelled(nsError) { return }
        pageFailed(error)
    }

    func pageFailed(_ error: Error) {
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

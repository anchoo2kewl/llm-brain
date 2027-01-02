import SwiftTerm
import SwiftUI
import UIKit

/// A hub terminal drawn natively by SwiftTerm and fed by the hub's terminal websocket (TerminalLink). A session
/// uses it in place of the hub's web terminal page.
@MainActor
final class NativeTerm: ObservableObject {
    let link: TerminalLink
    let view: HubTerminalView
    /// The line of More > Scroll speed, nil while it is off.
    @Published private(set) var meterLine: String?

    init(id: Int64, host: String, zoom: Double, origin: @escaping () -> String) {
        link = TerminalLink(id: id, host: host, origin: origin)
        view = HubTerminalView(zoom: zoom)
        view.link = link
        link.output = { [weak view] bytes in view?.received(bytes) }
        view.meterChanged = { [weak self] line in self?.meterLine = line }
    }

    /// SwiftTerm's display link keeps its view. It stops for good when the session's terminal goes.
    deinit {
        let view = view
        Task { @MainActor in view.updateUiClosed() }
    }

    var metering: Bool {
        get { meterLine != nil }
        set { view.metering = newValue }
    }

    /// For the simulator job (screenshots.sh, launch argument -scrollSelfTest YES): once the terminal is up, three
    /// flicks with the meter on, then the meter line goes to Documents/scroll-speed.txt.
    func selfTestIfAsked() async {
        guard UserDefaults.standard.bool(forKey: "scrollSelfTest") else { return }
        while !link.isUp {
            guard (try? await Task.sleep(nanoseconds: 200_000_000)) != nil else { return }
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        metering = true
        for speed in [3000.0, -3000, 3000] {
            view.flick(speed: speed)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("scroll-speed.txt")
        try? Data((view.meterSummary + "\n").utf8).write(to: file)
    }
}

/// The SwiftTerm view with the app's font, colours and touch rules.
final class HubTerminalView: TerminalView, TerminalViewDelegate {
    weak var link: TerminalLink?
    /// The text size, the same setting as the hub pages' zoom. A pinch changes it.
    var zoomChanged: ((Double) -> Void)?
    fileprivate var meterChanged: ((String?) -> Void)?

    /// The font size at zoom 1. The hub's web terminal uses 13 px.
    static let baseSize = 13.0
    private var zoom: Double
    private var pinchStart = 1.0

    private var wheel = WheelScroll()
    private var glide: Glide?
    private var ticker: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private lazy var wheelPan = UIPanGestureRecognizer(target: self, action: #selector(wheelMoved(_:)))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))

    private var meter = ScrollMeter()
    /// When the last wheel report went, until the hub's answer is on the screen.
    private var wheelSentAt: CFTimeInterval?
    private var answerAt: CFTimeInterval?
    private var meterShownAt: CFTimeInterval = 0
    var metering = false {
        didSet {
            meter = ScrollMeter()
            (wheelSentAt, answerAt) = (nil, nil)
            meterChanged?(metering ? meter.summary(frameRate: frameRate) : nil)
            updateTicker()
        }
    }

    var keyboardUp = false

    /// With this off, a touch on the terminal does not open the keyboard: the app has its own key row and input box.
    var typesDirectly = false {
        didSet {
            guard typesDirectly != oldValue else { return }
            inputView = typesDirectly ? nil : UIView(frame: .zero)
            reloadInputViews()
            if !typesDirectly { _ = resignFirstResponder() }
        }
    }

    init(zoom: Double) {
        self.zoom = zoom
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 480), font: Self.font(zoom: zoom).normal,
                   options: TerminalOptions(scrollback: 3000))
        terminalDelegate = self
        // A phone has no hover: links must activate on a finger tap.
        linkHighlightMode = .always
        let fonts = Self.font(zoom: zoom)
        setFonts(normal: fonts.normal, bold: fonts.bold, italic: fonts.normal, boldItalic: fonts.bold)
        // The hub page's colours (PhonePage.earlyScript).
        nativeBackgroundColor = UIColor(Look.terminal)
        nativeForegroundColor = UIColor(red: 0xe6 / 255, green: 0xed / 255, blue: 0xf3 / 255, alpha: 1)
        caretColor = nativeForegroundColor
        selectedTextBackgroundColor = UIColor(red: 0x33 / 255, green: 0x46 / 255, blue: 0x7c / 255, alpha: 1)
        backgroundColor = nativeBackgroundColor
        contentInsetAdjustmentBehavior = .never
        // A tap or a double tap selects here, in the phone. The mouse of the program gets only the wheel.
        allowMouseReporting = false
        // The app's key row is under the terminal. SwiftTerm's own would be a second one.
        inputAccessoryView = nil
        inputView = UIView(frame: .zero)
        panGestureRecognizer.allowedScrollTypesMask = .all
        wheelPan.allowedScrollTypesMask = .all
        wheelPan.maximumNumberOfTouches = 1
        wheelPan.isEnabled = false
        addGestureRecognizer(wheelPan)
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func font(zoom: Double) -> (normal: UIFont, bold: UIFont) {
        let size = baseSize * zoom
        return (UIFont(name: "JetBrainsMonoNF-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular),
                UIFont(name: "JetBrainsMonoNF-Bold", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .bold))
    }

    private var frameRate: Double { Double(window?.screen.maximumFramesPerSecond ?? 60) }

    /// Off the screen, nothing runs: the display link would keep this view and tick for ever.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        glide = nil
        metering = false
        updateTicker()
    }

    /// SwiftTerm reports only a change of size. The link needs the first size too, to connect.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        let terminal = getTerminal()
        link?.resize(cols: terminal.cols, rows: terminal.rows)
    }

    func linkText() -> String {
        let term = getTerminal()
        var text = ""
        for row in 0..<term.rows {
            guard let line = term.getLine(row: row) else { continue }
            if !line.isWrapped { text += "\n" }
            text += line.translateToString(trimRight: false)
        }
        return text
    }

    func received(_ bytes: ArraySlice<UInt8>) {
        feed(byteArray: bytes)
        if wheelSentAt != nil, answerAt == nil { answerAt = CACurrentMediaTime() }
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { link?.resize(cols: newCols, rows: newRows) }
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if link?.type(data) == true && keyboardUp && data.count == 1 && data.first == 13 {
            _ = resignFirstResponder()
        }
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func bell(source: TerminalView) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }
    func clipboardRead(source: TerminalView) -> Data? { nil }

    /// A link in the terminal opens outside the app, as links on the hub pages do. Only web links.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ReaderLinks.web(url) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: scroll

    /// With the mouse on (the hub's tmux), a swipe sends wheel reports. With it off, the view scrolls its history.
    override func mouseModeChanged(source: SwiftTerm.Terminal) {
        let mouse = source.mouseMode != .off
        isScrollEnabled = !mouse
        wheelPan.isEnabled = mouse
        if !mouse { stopGlide() }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === wheelPan else { return super.gestureRecognizerShouldBegin(recognizer) }
        // A selection drag belongs to SwiftTerm. A sideways swipe is not a scroll.
        let speed = wheelPan.velocity(in: self)
        let direction = speed == .zero ? wheelPan.translation(in: self) : speed
        return !hasActiveSelection && abs(direction.y) > abs(direction.x)
    }

    @objc private func wheelMoved(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            stopGlide()
            if pan.numberOfTouches > 0 { wheel.reset() }
            fallthrough
        case .changed:
            let moved = pan.translation(in: self).y
            pan.setTranslation(.zero, in: self)
            scrollWheel(points: moved)
        case .ended:
            let speed = pan.velocity(in: self).y
            if abs(speed) > Glide.stopSpeed {
                glide = Glide(speed: speed)
                updateTicker()
            }
        default:
            break
        }
    }

    /// A glide as after a flick of the finger, for the self test.
    func flick(speed: Double) {
        wheel.reset()
        glide = Glide(speed: speed)
        updateTicker()
    }

    var meterSummary: String { meter.summary(frameRate: frameRate) }

    private func scrollWheel(points: Double) {
        let terminal = getTerminal()
        let reports = wheel.reports(moved: points, rowHeight: font.lineHeight)
        guard reports != 0 else { return }
        let flags = terminal.encodeButton(button: reports > 0 ? 4 : 5, release: false, shift: false, meta: false, control: false)
        for _ in 0..<abs(reports) { terminal.sendEvent(buttonFlags: flags, x: terminal.cols / 2, y: terminal.rows / 2) }
        if metering, wheelSentAt == nil { (wheelSentAt, answerAt) = (CACurrentMediaTime(), nil) }
    }

    private func stopGlide() {
        glide = nil
        updateTicker()
    }

    /// The display link runs only for a glide and for the meter.
    private func updateTicker() {
        let wanted = glide != nil || metering
        if wanted, ticker == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            }
            link.add(to: .main, forMode: .common)
            (ticker, lastTick) = (link, 0)
        } else if !wanted, let link = ticker {
            link.invalidate()
            ticker = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let interval = lastTick == 0 ? 0 : now - lastTick
        lastTick = now
        if var glide {
            scrollWheel(points: glide.advance(seconds: interval == 0 ? link.duration : interval))
            self.glide = glide.done ? nil : glide
        }
        if metering { measure(interval: interval) }
        if glide == nil && !metering { updateTicker() }
    }

    /// Frame times while the terminal moves, and the time from a wheel report to the hub's answer on the screen
    /// (the display frame after its bytes came).
    private func measure(interval: CFTimeInterval) {
        let moving = glide != nil || wheelPan.state == .changed || isDragging || isDecelerating
        if moving && interval > 0 { meter.frame(interval: interval) }
        let now = CACurrentMediaTime()
        if let sent = wheelSentAt, answerAt != nil {
            meter.latency(now - sent)
            (wheelSentAt, answerAt) = (nil, nil)
        } else if let sent = wheelSentAt, now - sent > 2 {
            wheelSentAt = nil // no answer: tmux had no older text
        }
        if now - meterShownAt > 0.25 {
            meterShownAt = now
            meterChanged?(meter.summary(frameRate: frameRate))
        }
    }

    // MARK: zoom

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            pinchStart = zoom
        case .changed:
            let next = min(max(pinchStart * pinch.scale, PhonePage.zoomRange.lowerBound), PhonePage.zoomRange.upperBound)
            // Steps of half a point: each new font size lays the terminal out again.
            guard abs(next - zoom) * Self.baseSize >= 0.5 else { return }
            apply(zoom: next)
        case .ended, .cancelled:
            zoomChanged?(zoom)
        default:
            break
        }
    }

    /// The saved text size. A pinch that runs keeps its own size until it ends.
    func use(zoom next: Double) {
        if pinch.state != .began && pinch.state != .changed { apply(zoom: next) }
    }

    private func apply(zoom next: Double) {
        guard next != zoom else { return }
        zoom = next
        let fonts = Self.font(zoom: next)
        setFonts(normal: fonts.normal, bold: fonts.bold, italic: fonts.normal, boldItalic: fonts.bold)
    }
}

/// The native terminal on the screen, with its connection state.
struct NativeTerminalPane: View {
    @ObservedObject var term: NativeTerm
    @ObservedObject var link: TerminalLink
    let zoom: Double
    let typesDirectly: Bool
    let zoomChanged: (Double) -> Void
    /// HubWeb.reload: with more addresses it checks them first (RouteGate).
    let reload: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            switch link.state {
            case .up: EmptyView()
            case .connecting(let message): banner(message, busy: true)
            case .ended(let message): banner(message, busy: false)
            }
            TerminalHost(view: term.view, zoom: zoom, typesDirectly: typesDirectly, zoomChanged: zoomChanged)
            if let line = term.meterLine { MeterLine(text: line) }
        }
        .background(Look.terminal)
        .task { await term.selfTestIfAsked() }
    }

    private func banner(_ message: String, busy: Bool) -> some View {
        HStack(spacing: 8) {
            if busy { ProgressView().tint(Look.waiting) }
            Text(message).font(.hub(.footnote)).foregroundStyle(busy ? Look.waiting : Look.text)
            Spacer(minLength: 4)
            Button("Reload", action: reload).font(.hub(.footnote, bold: true)).frame(minHeight: 44)
        }
        .padding(.horizontal, 12)
        .background(Look.card)
    }
}

/// The line of More > Scroll speed, under the native or the web terminal.
struct MeterLine: View {
    let text: String
    var body: some View {
        Text(text).font(.hub(.caption2)).foregroundStyle(Look.muted).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
            .background(Look.terminal)
            .accessibilityLabel("Scroll speed: \(text)")
    }
}

private struct TerminalHost: UIViewRepresentable {
    let view: HubTerminalView
    let zoom: Double
    let typesDirectly: Bool
    let zoomChanged: (Double) -> Void

    func makeUIView(context: Context) -> HubTerminalView { view }

    func updateUIView(_ view: HubTerminalView, context: Context) {
        view.zoomChanged = zoomChanged
        view.typesDirectly = typesDirectly
        view.use(zoom: zoom)
    }
}

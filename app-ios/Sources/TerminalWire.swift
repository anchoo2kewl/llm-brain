import Foundation

/// The phone's side of the terminal websocket (hub/internal/web/terminals.go). The frames are the same as in
/// attach/wire.go. Wire in BrainHubCore decides what to do after a close.
enum TerminalWire {
    static func socketURL(origin: String, id: Int64, cols: Int, rows: Int) -> URL? {
        guard var parts = URLComponents(string: origin), let scheme = ["http": "ws", "https": "wss"][parts.scheme ?? ""]
        else { return nil }
        parts.scheme = scheme
        parts.path = "/terminals/\(id)/ws"
        parts.query = "cols=\(cols)&rows=\(rows)"
        return parts.url
    }

    static func resizeFrame(cols: Int, rows: Int) -> String { #"{"t":"resize","cols":\#(cols),"rows":\#(rows)}"# }

    /// The keys of the key row (TerminalInput).
    static let keys: [String: [UInt8]] = [
        "esc": [0x1b], "tab": [0x09], "stab": Array("\u{1b}[Z".utf8), "up": Array("\u{1b}[A".utf8),
        "down": Array("\u{1b}[B".utf8), "left": Array("\u{1b}[D".utf8), "right": Array("\u{1b}[C".utf8),
        "ctrlc": [0x03], "ctrld": [0x04], "enter": [0x0d],
    ]

    /// The bytes of a text from the input box, without its Enter. Control characters go, so a pasted text cannot
    /// end the paste and run a command. As the hub does, a long or multi-line text goes in as one paste, so a new
    /// line does not send early. The same rule as the terminal page script had (PhonePage.earlyScript).
    static func typed(_ text: String) -> [UInt8] {
        let clean = cleaned(text)
        if clean.isEmpty { return [] }
        guard clean.utf16.count > 200 || clean.contains("\n") else { return Array(clean.utf8) }
        return Array(("\u{1b}[200~" + clean.replacingOccurrences(of: "\n", with: "\r") + "\u{1b}[201~").utf8)
    }

    /// The text that the terminal gets: new lines as "\n", tabs, and no other control characters (C0, DEL and C1).
    /// The Reader's bubbles compare this text with the transcript.
    static func cleaned(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return String(String.UnicodeScalarView(lines.unicodeScalars.filter { scalar in
            let v = scalar.value
            return !(v <= 0x08 || (0x0b...0x1f).contains(v) || (0x7f...0x9f).contains(v))
        }))
    }
}

/// When the native terminal may connect. A hub with more addresses and none known yet waits for the address
/// check: an address can answer as another machine, and the terminal's keys must not go to that one.
struct RouteGate {
    private(set) var known: Bool
    private var wanted = false
    /// An address check runs. Only one at a time.
    private(set) var checking = false

    init(start: String?, addresses: Int) { known = start != nil || addresses == 1 }

    /// The screen wants the terminal. True: connect now.
    mutating func want() -> Bool {
        wanted = true
        return known
    }

    /// The Text page shows: the terminal needs no connection, but an address check goes on.
    mutating func rest() { wanted = false }

    /// The screen closed. A check that ends later must not connect or connect again: a connection without a
    /// screen is a hidden tmux client, which can also make the tmux window smaller.
    mutating func leave() {
        wanted = false
        // The screen cancels its check. A screen that comes back at once must be able to start a new one.
        checking = false
    }

    /// The screen wants the terminal, the address is not known, and no check runs: for example the screen
    /// closed during its first check and came back. A new check must start, or the terminal never connects.
    var needsCheck: Bool { wanted && !known && !checking }

    /// A new address check may start. False while one runs.
    mutating func beginCheck() -> Bool {
        if checking { return false }
        checking = true
        return true
    }

    /// The check ended. A check that `leave` cancelled does not call this: a newer one can run.
    mutating func endCheck() { checking = false }

    /// A return to All terminal buttons goes back in the history only to a page of the address in use. After a
    /// move to another address, the page loads again there.
    static func returnsInHistory(to page: URL?, origin: String) -> Bool {
        guard let page, ["http", "https"].contains(page.scheme?.lowercased() ?? "") else { return false }
        return LinkPolicy.decide(page, hub: origin) == .inside
    }

    /// A Reload or a return from All terminal buttons may connect now.
    var mayConnect: Bool { known && wanted }

    /// The web view of a native session (All terminal buttons) also waits for the address check.
    func webMayLoad(native: Bool) -> Bool { !native || known }

    /// More > Back only for the web view: with the native terminal on the screen, a page from the history
    /// would load behind it.
    static func showsPageHistory(nativeOnScreen: Bool) -> Bool { !nativeOnScreen }

    /// The address check ended. True: connect now (the screen wanted it and the check found the hub).
    mutating func checked(found: Bool) -> Bool {
        let first = found && !known
        if found { known = true }
        return first && wanted
    }
}

/// A one-finger swipe on a terminal whose program has the mouse on (the hub's tmux) becomes mouse wheel reports,
/// as a desktop sends. Without the mouse, the terminal view scrolls its own history.
struct WheelScroll {
    /// tmux moves 5 lines for each wheel report.
    static let linesPerReport = 5.0
    private(set) var rest = 0.0

    /// Adds a move in points, down positive (the finger moves down: older text), and returns the count of wheel
    /// reports: positive is wheel up (older), negative is wheel down. The part of a report that is left waits.
    mutating func reports(moved points: Double, rowHeight: Double) -> Int {
        let step = max(1, rowHeight) * Self.linesPerReport
        rest += points
        let count = (rest / step).rounded(.towardZero)
        rest -= count * step
        return Int(count)
    }

    mutating func reset() { rest = 0 }
}

/// The glide after a flick, with the deceleration of a UIKit scroll view (UIScrollView.DecelerationRate.normal).
struct Glide {
    /// Of the speed, the part that is left after one millisecond.
    static let rate = 0.998
    /// Below this speed, in points per second, the glide stops.
    static let stopSpeed = 20.0
    private(set) var speed: Double

    init(speed: Double) { self.speed = speed }

    /// The distance in points for the time since the last frame. A frame that comes late (the app was away)
    /// counts as 50 ms at most, so the text does not jump.
    mutating func advance(seconds: Double) -> Double {
        let ms = min(max(seconds, 0), 0.05) * 1000
        let left = pow(Self.rate, ms)
        let distance = speed / 1000 * (left - 1) / log(Self.rate)
        speed *= left
        return distance
    }

    var done: Bool { abs(speed) < Self.stopSpeed }
}

/// Frame times and scroll latency, for More > Scroll speed. All times are in seconds.
struct ScrollMeter {
    private(set) var frames: [Double] = []
    private(set) var latencies: [Double] = []
    /// Kept small: the meter runs only while the person looks at it.
    static let limit = 600

    init() {}

    /// The samples of the web terminal's meter (PhonePage.touchScroll, bhMeter.samples), nil for no samples.
    init?(page json: String) {
        struct Samples: Decodable { var frames: [Double]; var latencies: [Double] }
        guard let samples = try? JSONDecoder().decode(Samples.self, from: Data(json.utf8)) else { return nil }
        (frames, latencies) = (samples.frames.suffix(Self.limit), samples.latencies.suffix(Self.limit))
    }

    mutating func frame(interval: Double) { add(interval, to: &frames) }
    mutating func latency(_ seconds: Double) { add(seconds, to: &latencies) }

    private func add(_ value: Double, to list: inout [Double]) {
        list.append(value)
        if list.count > Self.limit { list.removeFirst(list.count - Self.limit) }
    }

    /// The value below which `part` (0...1) of the samples fall, nil without samples.
    static func percentile(_ samples: [Double], _ part: Double) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * part).rounded()))]
    }

    /// Frames that took longer than 1.5 frames of the screen's rate.
    func late(frameRate: Double) -> Int { frames.filter { $0 > 1.5 / frameRate }.count }

    /// One line: "frame p50 8.3 ms p95 9.1 ms, 2 late of 240 · latency p50 41 ms p95 80 ms".
    func summary(frameRate: Double) -> String {
        func ms(_ v: Double?) -> String { v.map { String(format: "%.1f ms", $0 * 1000) } ?? "-" }
        let frame = "frame p50 \(ms(Self.percentile(frames, 0.5))) p95 \(ms(Self.percentile(frames, 0.95))), "
            + "\(late(frameRate: frameRate)) late of \(frames.count)"
        let latency = "latency p50 \(ms(Self.percentile(latencies, 0.5))) p95 \(ms(Self.percentile(latencies, 0.95)))"
        return frame + " · " + latency
    }
}

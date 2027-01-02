import Combine
import Foundation

/// A websocket as TerminalLink uses it. URLSessionWebSocketTask is one. The tests use a fake.
protocol TerminalSocket: AnyObject {
    func resume()
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void)
    func receive() async throws -> URLSessionWebSocketTask.Message
    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void)
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    var closeCode: URLSessionWebSocketTask.CloseCode { get }
    var closeReason: Data? { get }
}

extension URLSessionWebSocketTask: TerminalSocket {}

/// One terminal's websocket to the hub, for the native terminal view. Binary frames are terminal bytes both ways,
/// text frames are JSON control (resize). After a drop it connects again, as brain-attach does (Wire.afterClose):
/// the terminal keeps running on its machine, and tmux draws the screen again on the new connection.
@MainActor
final class TerminalLink: ObservableObject {
    enum State: Equatable {
        case connecting(String)
        case up
        case ended(String)
    }

    @Published private(set) var state: State = .connecting("Connecting…")
    /// The bytes for the terminal view.
    var output: ((ArraySlice<UInt8>) -> Void)?
    /// Called when a connection ends without `stop`. A hub with more addresses can then check them (HubWeb).
    var dropped: (() -> Void)?

    let id: Int64
    private let host: String
    /// The hub address in use. It can change between connections (HubWeb's address check).
    private let origin: () -> String
    private let dial: (URLRequest) -> TerminalSocket
    private let status: (String, Int64) async -> TerminalStatus?
    private let timing: Timing

    private var size: (cols: Int, rows: Int)?
    private var socket: TerminalSocket?
    private var loop: Task<Void, Never>?
    private var resizing: Task<Void, Never>?
    private var running = false
    /// Frames from the hub on this connection. A send that gets no answer means a dead connection.
    private var heard = 0
    /// The Enter that follows a text. One text at a time: two texts must not join.
    private var pendingEnter: UUID?
    private var pings = 0, pongs = 0

    struct Timing {
        /// Enter goes this long after its text, or a CLI can take it as a part of the text.
        var enter: Double = 0.15
        /// Without a frame this long after a send, the connection is dead.
        var reply: Double = 6
        /// A ping keeps the connection and finds a dead one.
        var ping: Double = 15
        /// Many sizes while the keyboard moves or during a pinch become one resize.
        var resize: Double = 0.1
    }

    init(id: Int64, host: String, origin: @escaping () -> String,
         dial: @escaping (URLRequest) -> TerminalSocket = { TerminalLink.session.webSocketTask(with: $0) },
         status: @escaping (String, Int64) async -> TerminalStatus? = TerminalLink.hubStatus,
         timing: Timing = Timing()) {
        (self.id, self.host, self.origin, self.dial, self.status, self.timing) = (id, host, origin, dial, status, timing)
    }

    /// No proxy, no redirects, and the home network gateway's certificate check. The ping keeps an idle
    /// connection inside the timeout.
    nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    nonisolated static func hubStatus(origin: String, id: Int64) async -> TerminalStatus? {
        guard let client = try? HubClient(base: origin) else { return nil }
        return try? await client.get("/terminals/\(id)/status", as: TerminalStatus.self, timeout: 5)
    }

    var isUp: Bool { state == .up }

    /// Connects when the view has a size, and keeps the connection until `stop`.
    func start() {
        if running { return }
        running = true
        state = .connecting("Connecting…")
        if size != nil { run() }
    }

    func stop() {
        running = false
        loop?.cancel()
        loop = nil
        resizing?.cancel()
        pendingEnter = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    /// A stopped or ended link starts again (the Reload button).
    func restart() {
        stop()
        start()
    }

    /// A dead connection can still look open. This drops it, and the link connects again. While the link waits
    /// to retry, it connects at once.
    func reconnect() {
        if let socket {
            socket.cancel(with: .goingAway, reason: nil)
        } else if running, size != nil {
            run()
        }
    }

    /// The view's size in cells. The first one starts the connection; later ones go to the hub.
    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0, size?.cols != cols || size?.rows != rows else { return }
        let first = size == nil
        size = (cols, rows)
        if first {
            if running { run() }
            return
        }
        resizing?.cancel()
        resizing = Task { [weak self, timing] in
            try? await Task.sleep(nanoseconds: UInt64(timing.resize * 1e9))
            guard let self, !Task.isCancelled, let socket = self.socket, let size = self.size else { return }
            socket.send(.string(TerminalWire.resizeFrame(cols: size.cols, rows: size.rows))) { _ in }
        }
    }

    // MARK: sending

    /// Bytes from the terminal view: the keyboard, a paste, a mouse report. Escape or an interrupt typed there
    /// cancels the Enter of a send too.
    @discardableResult func type(_ bytes: ArraySlice<UInt8>) -> Bool {
        if Array(bytes) == [0x1b] || bytes.contains(0x03) { pendingEnter = nil }
        return write(Array(bytes))
    }

    /// A key of the key row. False when the connection cannot take it.
    func press(_ key: String) -> Bool {
        guard let bytes = TerminalWire.keys[key] else { return false }
        // An interrupt or Escape cancels a send: its Enter must not follow.
        if key == "ctrlc" || key == "esc" { pendingEnter = nil }
        guard write(bytes) else { return false }
        if key == "enter" { expectReply() }
        return true
    }

    /// The text, then Enter. True only after Enter went.
    func send(_ text: String) async -> Bool {
        guard pendingEnter == nil, let socket else { return false }
        let bytes = TerminalWire.typed(text)
        if bytes.isEmpty {
            guard state == .up else { return false }
            expectReply()
            return await sent([0x0d], on: socket)
        }
        guard state == .up else { return false }
        let ticket = UUID()
        pendingEnter = ticket
        expectReply()
        guard await sent(bytes, on: socket) else {
            if pendingEnter == ticket { pendingEnter = nil }
            return false
        }
        try? await Task.sleep(nanoseconds: UInt64(timing.enter * 1e9))
        guard pendingEnter == ticket else { return false }
        pendingEnter = nil
        guard self.socket === socket, state == .up else { return false }
        // The text went before this Enter on the same socket. A failed send of either fails this one.
        expectReply()
        return await sent([0x0d], on: socket)
    }

    /// Sends and waits until the socket took the bytes.
    private func sent(_ bytes: [UInt8], on socket: TerminalSocket) async -> Bool {
        await withCheckedContinuation { done in
            socket.send(.data(Data(bytes))) { error in done.resume(returning: error == nil) }
        }
    }

    private func write(_ bytes: [UInt8]) -> Bool {
        guard state == .up, let socket else { return false }
        // Sends go out in the order of these calls. A failed send also ends `receive`, which reconnects.
        socket.send(.data(Data(bytes))) { _ in }
        return true
    }

    private func expectReply() {
        let before = heard
        let socket = socket
        Task { [weak self, timing] in
            try? await Task.sleep(nanoseconds: UInt64(timing.reply * 1e9))
            guard let self, self.socket === socket, self.heard == before else { return }
            self.reconnect()
        }
    }

    // MARK: the connection

    private func run() {
        loop?.cancel()
        loop = Task { [weak self] in await self?.connections() }
    }

    private func connections() async {
        var tries = 0
        while running && !Task.isCancelled {
            guard let size, let url = TerminalWire.socketURL(origin: origin(), id: id, cols: size.cols, rows: size.rows) else {
                state = .ended("The hub address is not valid.")
                running = false
                return
            }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue(HubClient.clientID, forHTTPHeaderField: "X-Brain-Client")
            LanPins.shared.authorize(&request)
            let socket = dial(request)
            self.socket = socket
            heard = 0
            socket.resume()
            let pinger = keepAlive(socket)
            let got = await read(socket)
            pinger.cancel()
            let code = socket.closeCode.rawValue
            let reason = socket.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            guard running, !Task.isCancelled, self.socket === socket else { return }
            self.socket = nil
            pendingEnter = nil
            dropped?()
            if got { tries = 0 }
            if state == .up { state = .connecting("Reconnecting…") }
            let answer = await status(origin(), id)
            guard running, !Task.isCancelled else { return }
            switch Wire.afterClose(code: code, reason: reason, status: answer, host: host, tries: tries) {
            case .ended(let message):
                state = .ended(message)
                running = false
                return
            case .retry(let message, let after):
                state = .connecting(message)
                tries += 1
                try? await Task.sleep(nanoseconds: UInt64(after * 1e9))
            }
        }
    }

    /// Reads until the socket closes. True when a frame came.
    private func read(_ socket: TerminalSocket) async -> Bool {
        var got = false
        while let message = try? await socket.receive() {
            guard self.socket === socket else { break }
            heard += 1
            if !got {
                got = true
                state = .up
                // The size can have changed while the socket opened.
                if let size { socket.send(.string(TerminalWire.resizeFrame(cols: size.cols, rows: size.rows))) { _ in } }
            }
            if case .data(let data) = message { output?(ArraySlice(data)) }
        }
        return got
    }

    /// A ping at each interval. One that is not answered by the next one drops the connection.
    private func keepAlive(_ socket: TerminalSocket) -> Task<Void, Never> {
        (pings, pongs) = (0, 0)
        return Task { [weak self, timing] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(timing.ping * 1e9))
                guard let self, !Task.isCancelled, self.socket === socket else { return }
                if self.pings > self.pongs {
                    self.reconnect()
                    return
                }
                self.pings += 1
                socket.sendPing { error in
                    guard error == nil else { return }
                    Task { @MainActor in if self.socket === socket { self.pongs += 1 } }
                }
            }
        }
    }
}

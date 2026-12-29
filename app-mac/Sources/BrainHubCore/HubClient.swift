import Foundation

/// HTTP to one hub. No redirects, no Origin or Sec-Fetch-Site header (the hub accepts a native client's POST
/// without them), and every URL passes the allow-list first.
public struct HubClient: Sendable {
    public let base: String

    public init(base: String) throws { self.base = try HubURL.validate(base) }

    public static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    public func get<T: Decodable>(_ path: String, as: T.Type = T.self, timeout: TimeInterval = 8) async throws -> T {
        try decode(try await send(path, method: "GET", body: nil, contentType: nil, timeout: timeout))
    }

    /// POST a JSON body. Continue and move can take minutes (a move copies the conversation first).
    public func post<T: Decodable>(_ path: String, json: [String: any Sendable], as: T.Type = T.self,
                                   timeout: TimeInterval = 300) async throws -> T {
        let body = try JSONSerialization.data(withJSONObject: json)
        return try decode(try await send(path, method: "POST", body: body, contentType: "application/json", timeout: timeout))
    }

    /// DELETE a resource (`/api/memory/key`).
    public func delete<T: Decodable>(_ path: String, as: T.Type = T.self, timeout: TimeInterval = 30) async throws -> T {
        try decode(try await send(path, method: "DELETE", body: nil, contentType: nil, timeout: timeout))
    }

    /// POST a form (`/terminals/new`, `/terminals/{id}/rename`).
    public func post<T: Decodable>(_ path: String, form: [(String, String)], as: T.Type = T.self,
                                   timeout: TimeInterval = 60) async throws -> T {
        let body = Data(formEncode(form).utf8)
        return try decode(try await send(path, method: "POST", body: body,
                                         contentType: "application/x-www-form-urlencoded", timeout: timeout))
    }

    /// Upload one file (`POST /hosts/{host}/upload`, multipart field "file"). Returns the path on that machine.
    public func upload(_ path: String, name: String, data: Data, timeout: TimeInterval = 300) async throws -> String {
        struct Put: Decodable { var path: String }
        let boundary = "brainhub-" + UUID().uuidString
        let safe = name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\n".utf8)
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let reply: Put = try decode(try await send(path, method: "POST", body: body,
                                                   contentType: "multipart/form-data; boundary=\(boundary)", timeout: timeout))
        return reply.path
    }

    public func clusterNodes() async throws -> ClusterNodes? {
        let (data, response) = try await page(Paths.nodes, timeout: 8)
        return try decodeNodes(data, status: response.statusCode)
    }

    func decodeNodes(_ data: Data, status: Int) throws -> ClusterNodes? {
        // Older standalone servers support terminals without cluster discovery.
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw HubError(Self.failure(status: status, body: data)) }
        return try decode(data) as ClusterNodes
    }

    /// GET a page with its reply, for its headers (`X-Last-Id` on `/sessions/{id}/more`) and its status: it does not
    /// throw for an error status, so the caller can try another route on a 404.
    public func page(_ path: String, timeout: TimeInterval = 15) async throws -> (Data, HTTPURLResponse) {
        try await exchange(path, method: "GET", body: nil, contentType: nil, timeout: timeout, anyStatus: true)
    }

    func send(_ path: String, method: String, body: Data?, contentType: String?, timeout: TimeInterval) async throws -> Data {
        try await exchange(path, method: method, body: body, contentType: contentType, timeout: timeout).0
    }

    func exchange(_ path: String, method: String, body: Data?, contentType: String?,
                  timeout: TimeInterval, anyStatus: Bool = false) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: try HubURL.join(HubRoutes.shared.resolve(base), path), timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        LanPins.shared.authorize(&req)
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.setValue(Self.clientID + Self.latestPart(Self.knownLatest) + Self.installedPart, forHTTPHeaderField: "X-Brain-Client")
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await Self.session.data(for: req)
        } catch let e as URLError {
            let base = base
            Task.detached { await HubRoutes.shared.probe(base) } // another address may still answer
            throw e.code == .timedOut ? HubError.timedOut : HubError("Hub unreachable: \(e.localizedDescription)")
        }
        guard let http = resp as? HTTPURLResponse, anyStatus || (200..<300).contains(http.statusCode) else {
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw HubError(Self.failure(status: status, body: data), status: status)
        }
        #if os(macOS)
        if path == Paths.terminals, http.value(forHTTPHeaderField: "X-Brain-Update") == "check" {
            NotificationCenter.default.post(name: Self.updateRequested, object: nil)
        }
        #endif
        return (data, http)
    }

    public static let updateRequested = Notification.Name("BrainHubClientUpdateRequested")

    public static func pageRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(clientID, forHTTPHeaderField: "X-Brain-Client")
        return request
    }

    /// The installation ID is a routing label. It does not grant access.
    public static let clientID: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let defaults = UserDefaults.standard
        let key = "hubInstallation"
        let id = defaults.string(forKey: key) ?? UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        defaults.set(id, forKey: key)
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = (bundle.object(forInfoDictionaryKey: "BrainHubBuild") ?? bundle.object(forInfoDictionaryKey: "CFBundleVersion")) as? String ?? ""
        let suffix = "; id=\(clean(id)); build=\(clean(build))"
        #if os(iOS)
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "kind=ios; version=\(clean(version)); os=iOS \(v.majorVersion).\(v.minorVersion); machine=\(clean(model))" + suffix
        #else
        var name = [CChar](repeating: 0, count: 256)
        let host = gethostname(&name, name.count) == 0
            ? String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : "" // no DNS lookup, unlike hostName
        return clientValue(version: version,
                           os: "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                           machine: host.hasSuffix(".local") ? String(host.dropLast(6)) : host) + suffix
        #endif
    }()

    public static func clientValue(version: String, os: String, machine: String) -> String {
        "kind=mac; version=\(clean(version)); os=\(clean(os)); machine=\(clean(machine))"
    }

    /// The newest release the update check found, so the hub can mark an old app. The app sets it.
    public static var knownLatest: String? {
        get { latestLock.withLock { latest } }
        set { latestLock.withLock { latest = newValue } }
    }
    public static func installedHeader(_ version: String?, build: String) -> String {
        guard let v = version.map(clean), !v.isEmpty else { return "" }
        let b = clean(build)
        return "; installed=" + v + (b.isEmpty ? "" : "+" + b)
    }

    public static var installedPart: String {
        get { latestLock.withLock { installed } }
        set { latestLock.withLock { installed = newValue } }
    }
    nonisolated(unsafe) private static var installed = ""
    private static let latestLock = NSLock()
    nonisolated(unsafe) private static var latest: String?

    public static func latestPart(_ v: String?) -> String {
        guard let v = v.map(clean), !v.isEmpty else { return "" }
        return "; latest=\(v)"
    }

    private static func clean(_ s: String) -> String {
        let kept = String(String.UnicodeScalarView(s.unicodeScalars.filter {
            $0.isASCII && $0.value >= 0x20 && $0.value < 0x7f && $0 != ";" && $0 != "="
        })).trimmingCharacters(in: .whitespaces)
        return String(kept.prefix(64)).trimmingCharacters(in: .whitespaces)
    }

    /// "The hub answered 400: <its error>".
    public static func failure(status: Int, body: Data) -> String {
        struct E: Decodable { var error: String }
        var text = "The hub answered \(status)"
        if let e = try? JSONDecoder().decode(E.self, from: body), !e.error.isEmpty {
            text += ": \(e.error)"
        } else if let s = String(data: body.prefix(200), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty, !s.hasPrefix("<") {
            text += ": \(s)"
        }
        return text
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw HubError("Unexpected reply from the hub: \(error)")
        }
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) { LanPins.shared.answer(challenge) }
}

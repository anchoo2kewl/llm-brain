import CryptoKit
import Foundation

/// A hub address on the home network, through lan-gateway. The app opens it only with the certificate and the key
/// that came with it. Only a local build of the iPhone app has such addresses: for all other builds this is empty.
public struct LanPin: Equatable, Sendable {
    /// The SHA-256 of the gateway's certificate, in hex.
    public let certificate: String
    /// The secret that the gateway asks for, in a cookie.
    public let key: String
}

public final class LanPins: @unchecked Sendable {
    public static let shared = LanPins()
    private static let cookie = "bh_lan"
    private let lock = NSLock()
    private var pins: [String: LanPin] = [:] // by origin

    public init() {}

    /// Reads a hubs.txt text. Each `https://host:port#bhpin=…&bhkey=…` word gives its pin and key to this object,
    /// and stays in the returned text as a plain address, so no key goes into the saved settings.
    public func take(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(whereSeparator: \.isWhitespace).compactMap { take(word: String($0)) }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// The word without a pin. Nil when it has a fragment that is not a complete pin for a home address.
    private func take(word: String) -> String? {
        guard word.contains("#") else { return word }
        guard let c = URLComponents(string: word), c.scheme?.lowercased() == "https", let host = c.host,
              let port = c.port, c.user == nil, c.password == nil, c.query == nil, c.path.isEmpty || c.path == "/",
              Self.homeHost(host) else { return nil }
        var values: [String: String] = [:]
        for pair in (c.fragment ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]).lowercased() }
        }
        func hex(_ s: String) -> Bool { s.count == 64 && s.allSatisfy { "0123456789abcdef".contains($0) } }
        guard let certificate = values["bhpin"], hex(certificate), let key = values["bhkey"], hex(key) else { return nil }
        let origin = HubURL.origin(scheme: "https", host: host, port: port)
        lock.withLock { pins[origin] = LanPin(certificate: certificate, key: key) }
        return origin
    }

    /// A name that only the local network answers (`.local`), or a private IPv4 address.
    static func homeHost(_ host: String) -> Bool {
        var name = host.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        if name.hasSuffix(".local") {
            return name.count > ".local".count
                && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { p -> Int? in
            guard p.count <= 3, p.count == 1 || p.first != "0", p.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let n = Int(p), n <= 255 else { return nil }
            return n
        }
        guard parts.count == 4, numbers.count == 4 else { return false }
        return numbers[0] == 10 || (numbers[0] == 172 && (16...31).contains(numbers[1]))
            || (numbers[0] == 192 && numbers[1] == 168)
    }

    public func pin(for origin: String) -> LanPin? { lock.withLock { pins[origin] } }

    private func pin(host: String, port: Int) -> LanPin? { pin(for: HubURL.origin(scheme: "https", host: host, port: port)) }

    /// Add the key to a request for a pinned address. Other requests stay as they are.
    public func authorize(_ request: inout URLRequest) {
        // wss: the iPhone app's native terminal socket goes to the same pinned address.
        guard let url = request.url, url.scheme == "https" || url.scheme == "wss", let host = url.host,
              let pin = pin(host: host, port: url.port ?? 443) else { return }
        request.httpShouldHandleCookies = false
        request.setValue("\(Self.cookie)=\(pin.key)", forHTTPHeaderField: "Cookie")
    }

    /// The cookies for a web view, which sends them with the page, its files and its terminal socket. A script on
    /// the page cannot read them.
    public func cookies() -> [HTTPCookie] {
        lock.withLock { pins }.flatMap { origin, pin -> [HTTPCookie] in
            guard let url = URL(string: origin) else { return [] }
            let header = "\(Self.cookie)=\(pin.key); Path=/; Secure; HttpOnly; SameSite=Strict"
            return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url)
        }
    }

    /// The answer to a connection's question about a certificate. A pinned address must show its own certificate,
    /// also when the system trusts another one. Every other address keeps the system's checks.
    public func answer(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let pin = pin(host: space.host, port: space.port) else { return (.performDefaultHandling, nil) }
        guard let trust = space.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              Self.matches(SecCertificateCopyData(leaf) as Data, pin) else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    static func matches(_ certificate: Data, _ pin: LanPin) -> Bool {
        SHA256.hash(data: certificate).map { String(format: "%02x", $0) }.joined() == pin.certificate
    }
}

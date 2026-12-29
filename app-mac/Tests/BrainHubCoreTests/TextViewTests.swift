import Foundation
import Testing
@testable import BrainHubCore

struct TextViewTests {
    @Test func retryOnlyTemporaryNetworkErrors() {
        #expect(TextView.shouldRetry(URLError(.cannotConnectToHost)))
        let wrapped = NSError(domain: "WebKitErrorDomain", code: 0, userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)])
        #expect(TextView.shouldRetry(wrapped))
        #expect(!TextView.shouldRetry(URLError(.cancelled)))
        #expect(!TextView.shouldRetry(URLError(.serverCertificateUntrusted)))
        #expect(!TextView.shouldRetry(URLError(.secureConnectionFailed)))
        #expect(!TextView.shouldRetry(NSError(domain: "WebKitErrorDomain", code: 102)))
    }

    @Test func whatASessionOpensAs() throws {
        #expect(TextView.Prefs(deskas: "term").setting != nil)
        #expect(TextView.Prefs(deskas: nil).setting == nil)
        #expect(TextView.page(42) == "/terminals/42?view=text&embed=1")
        #expect(TextView.Prefs(deskas: "other").setting == nil)
        #expect(try JSONDecoder().decode(TextView.Prefs.self, from: Data(#"{"deskas":"text","ask":"off"}"#.utf8)).deskas == "text")
    }
}

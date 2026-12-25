import Foundation
import Testing
@testable import BrainHubCore

struct TextViewTests {
    @Test func whatASessionOpensAs() throws {
        #expect(!TextView.shows(chosen: nil, chosenFor: nil, setting: "term"))
        #expect(TextView.shows(chosen: nil, chosenFor: nil, setting: "text"))
        #expect(TextView.shows(chosen: true, chosenFor: "term", setting: "term"))
        #expect(!TextView.shows(chosen: true, chosenFor: "text", setting: "term")) // the setting changed after the choice
        #expect(!TextView.shows(chosen: true, chosenFor: nil, setting: nil)) // an older hub has no Text pages
        #expect(TextView.Prefs(deskas: "other").setting == nil)
        #expect(try JSONDecoder().decode(TextView.Prefs.self, from: Data(#"{"deskas":"text","ask":"off"}"#.utf8)).deskas == "text")
    }
}

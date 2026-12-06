import Foundation
import Testing
import HushCore

@Suite struct DefaultBrowserTests {
    private let hush = URL(fileURLWithPath: "/Applications/Hush.app", isDirectory: true)

    @Test func theSameAppIsSelf() {
        #expect(DefaultBrowser.isSelf(opener: URL(fileURLWithPath: "/Applications/Hush.app"), bundle: hush))
        #expect(DefaultBrowser.isSelf(opener: URL(fileURLWithPath: "/Applications/./Utilities/../Hush.app"), bundle: hush))
    }

    @Test func aTrailingSlashIsTheSameApp() {
        #expect(DefaultBrowser.isSelf(opener: URL(string: "file:///Applications/Hush.app/"), bundle: URL(fileURLWithPath: "/Applications/Hush.app", isDirectory: false)))
        #expect(DefaultBrowser.isSelf(opener: URL(string: "file:///Applications/Hush.app"), bundle: hush))
    }

    @Test func anotherAppOrNoneIsNotSelf() {
        #expect(!DefaultBrowser.isSelf(opener: URL(fileURLWithPath: "/Applications/Hush Beta.app"), bundle: hush))
        #expect(!DefaultBrowser.isSelf(opener: URL(fileURLWithPath: "/Applications/Hush.app.old"), bundle: hush))
        #expect(!DefaultBrowser.isSelf(opener: URL(fileURLWithPath: "/Users/x/Applications/Hush.app"), bundle: hush))
        #expect(!DefaultBrowser.isSelf(opener: nil, bundle: hush))
        #expect(!DefaultBrowser.isSelf(opener: URL(string: "https://example.com/Applications/Hush.app"), bundle: hush))
    }
}

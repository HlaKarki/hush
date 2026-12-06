import Foundation
import Testing
@testable import HushCore

@Suite struct SiteBannerTests {
    private func banner(context: String = "example.com", origin: String? = "https://www.example.com/",
                        buttons: [(title: String, typed: Bool)] = [], replaces: Bool = false, renotify: Bool = false) -> SiteBanner {
        SiteBanner(title: "Title", message: "Body", context: context, origin: origin.flatMap(URL.init(string:)),
                   buttons: buttons, replaces: replaces, renotify: renotify)
    }

    @Test func theSiteComesFromTheEngineOrElseTheOriginsHost() {
        #expect(banner(context: " mail.example.com ").site == "mail.example.com")
        #expect(banner(context: "").site == "example.com")
        #expect(banner(context: "", origin: "http://localhost:8080/a").site == "localhost:8080")
        #expect(banner(context: "", origin: nil).site == "")
    }

    @Test func anAddressFromTheEngineShowsAsItsHostAndPort() {
        #expect(banner(context: "http://localhost:64317/").site == "localhost:64317")
        #expect(banner(context: "https://www.example.com/").site == "example.com")
        #expect(banner(context: "Example News").site == "Example News")
    }

    @Test func aTypedButtonStaysOutAndTheOthersKeepTheSitesOwnIndex() {
        let made = banner(buttons: [("Reply", true), ("Archive", false), ("Mute", false)])
        #expect(made.buttons == [SiteBanner.Button(index: 1, title: "Archive"), SiteBanner.Button(index: 2, title: "Mute")])
    }

    @Test func onlyAQuietReplacementMakesNoSound() {
        #expect(banner().sound)
        #expect(banner(replaces: true, renotify: true).sound)
        #expect(!banner(replaces: true, renotify: false).sound)
        #expect(banner(replaces: false, renotify: false).sound)
    }

    @Test func bannersWithTheSameButtonsShareACategory() {
        let plain = banner(), yes = banner(buttons: [("Yes", false)]), same = banner(buttons: [("Yes", false)])
        let two = banner(buttons: [("Yes", false), ("No", false)]), joined = banner(buttons: [("YesNo", false)])
        #expect(plain.category == "site")
        #expect(yes.category == same.category)
        #expect(Set([plain.category, yes.category, two.category, joined.category]).count == 4)
    }

    @Test func aButtonsActionNamesItsIndex() {
        #expect(SiteBanner.button(of: SiteBanner.action(for: 3)) == 3)
        #expect(SiteBanner.button(of: "button-") == nil)
        #expect(SiteBanner.button(of: "button--1") == nil)
        #expect(SiteBanner.button(of: "com.apple.UNNotificationDefaultActionIdentifier") == nil)
    }
}

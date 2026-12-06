import Testing
import HushCore

@Suite struct TabTitleTests {
    @Test func theSiteNameAtEitherEndGoes() {
        #expect(TabTitle.tidy("Swift (programming language) - Wikipedia", host: "en.wikipedia.org") == "Swift (programming language)")
        #expect(TabTitle.tidy("How to sort an array - Stack Overflow", host: "stackoverflow.com") == "How to sort an array")
        #expect(TabTitle.tidy("GitHub - owner/repo: notes", host: "github.com") == "owner/repo: notes")
    }

    @Test func joinedLabelsAndALabelWithItsSuffixNameTheSite() {
        #expect(TabTitle.tidy("Budget - Google Docs", host: "docs.google.com") == "Budget")
        #expect(TabTitle.tidy("Liked songs - YouTube Music", host: "music.youtube.com") == "Liked songs")
        #expect(TabTitle.tidy("Kindle | Amazon.com", host: "www.amazon.com") == "Kindle")
        #expect(TabTitle.tidy("Weather | BBC", host: "www.bbc.co.uk") == "Weather")
    }

    @Test func anEmailPartGoesFromAnywhere() {
        #expect(TabTitle.tidy("Inbox (3) - sam@example.com - Gmail", host: "mail.google.com") == "Inbox (3) - Gmail")
    }

    @Test func eachSeparatorSplitsAndTheOthersStay() {
        #expect(TabTitle.tidy("Sam on X: \"shipping\" / X", host: "x.com") == "Sam on X: \"shipping\"")
        #expect(TabTitle.tidy("Fix the bar · Pull Request #12 · owner/repo · GitHub", host: "github.com")
                == "Fix the bar · Pull Request #12 · owner/repo")
        #expect(TabTitle.tidy("Array — JavaScript | MDN", host: "developer.mozilla.org") == "Array — JavaScript | MDN")
        #expect(TabTitle.tidy("Amazon.com: Kindle", host: "www.amazon.com") == "Amazon.com: Kindle")
    }

    @Test func aSiteNameInTheMiddleOrAloneStays() {
        #expect(TabTitle.tidy("Notes - Linear - Roadmap", host: "linear.app") == "Notes - Linear - Roadmap")
        #expect(TabTitle.tidy("GitHub", host: "github.com") == "GitHub")
        #expect(TabTitle.tidy("YouTube - YouTube", host: "www.youtube.com") == "YouTube")
        #expect(TabTitle.tidy("sam@example.com", host: "mail.google.com") == "sam@example.com")
    }

    @Test func anAddressOrNoHostLeavesTheTitleWhole() {
        #expect(TabTitle.tidy("Router - 192 - admin@example.com", host: "192.168.1.1") == "Router - 192 - admin@example.com")
        #expect(TabTitle.tidy("Grades - Localhost", host: "[::1]") == "Grades - Localhost")
        #expect(TabTitle.tidy("Grades - Localhost", host: nil) == "Grades - Localhost")
    }

    @Test func aOneLabelHostNamesItself() {
        #expect(TabTitle.tidy("Grades · sam@example.com · Localhost", host: "localhost") == "Grades")
    }
}

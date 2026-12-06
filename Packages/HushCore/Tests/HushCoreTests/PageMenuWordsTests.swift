import Foundation
import Testing
import HushCore

@Suite struct PageMenuWordsTests {
    private static func id(_ name: String) -> String { "WKMenuItemIdentifier" + name }

    @Test(arguments: [
        ("OpenLinkInNewWindow", "Open Link in New Window", PageMenuWords.Word.title("Open Link in New Tab")),
        ("OpenImageInNewWindow", "Open Image in New Window", .title("Open Image in New Tab")),
        ("OpenMediaInNewWindow", "Open Video in New Window", .title("Open Video in New Tab")),
        ("OpenMediaInNewWindow", "Open Audio in New Window", .title("Open Audio in New Tab")),
        ("OpenFrameInNewWindow", "Open Frame in New Window", .title("Open Frame in New Tab")),
        ("DownloadLinkedFile", "Download Linked File", .title("Save Link As…")),
        ("DownloadImage", "Download Image", .title("Save Image As…")),
        ("DownloadMedia", "Download Video", .title("Save Video As…")),
        ("DownloadMedia", "Download Audio", .title("Save Audio As…")),
        ("CopyLink", "Copy Link", .title("Copy Link Address")),
        ("CopyMediaLink", "Copy Video Address", .title("Copy Video Address")),
        ("CopyMediaLink", "Copy Audio Address", .title("Copy Audio Address")),
        ("CopyLinkWithHighlight", "Copy Link with Highlight", .title("Copy Link to Highlight")),
        ("InspectElement", "Inspect Element", .title("Inspect")),
        ("ShowHideMediaControls", "Hide Controls", .check("Show All Controls", on: true)),
        ("ShowHideMediaControls", "Show Controls", .check("Show All Controls", on: false)),
        ("TogglePictureInPicture", "Exit Picture in Picture", .check("Picture in Picture", on: true)),
        ("TogglePictureInPicture", "Enter Picture in Picture", .check("Picture in Picture", on: false)),
        ("ShareMenu", "Share…", .drop),
        ("SearchWeb", "Search with Google", .search),
    ])
    func anItemThatDoesWhatAChromeItemDoesTakesItsWords(name: String, title: String, word: PageMenuWords.Word) {
        #expect(PageMenuWords.word(Self.id(name), title) == word)
    }

    @Test(arguments: [
        ("CopyImage", "Copy Image"), ("CopySubject", "Copy Subject"), ("LookUp", "Look Up “plain”"), ("Translate", "Translate “plain”"),
        ("RevealImage", "Look Up"), ("SpeechMenu", "Speech"), ("Reload", "Reload"), ("ToggleFullScreen", "Enter Full Screen"),
        ("ToggleVideoViewer", "Enter Viewer"), ("Copy", "Copy"),
    ])
    func theMacsOwnItemsAndTheSameWordsStay(name: String, title: String) {
        #expect(PageMenuWords.word(Self.id(name), title) == .keep)
    }

    @Test func anItemWebKitNamesNoneOfStays() {
        #expect(PageMenuWords.word(nil, "Loop") == .keep)
        #expect(PageMenuWords.word("forwardContextMenuAction:", "Play") == .keep)
        #expect(PageMenuWords.word(Self.id("OpenSomethingInNewWindow"), "Open Something in New Window") == .title("Open Something in New Tab"))
    }

    @Test func aMenuOfOnlyThePagesNavigationAndInspectIsBare() {
        #expect(PageMenuWords.bare([(Self.id("Reload"), "Reload"), (nil, ""), (nil, "Inspect")]))
        #expect(PageMenuWords.bare([(Self.id("Reload"), "Reload"), (nil, ""), (nil, ""), ("inspectPicked:", "Inspect")]))
        #expect(PageMenuWords.bare([(Self.id("GoBack"), "Back"), (Self.id("GoForward"), "Forward"), (nil, "Stop"), (nil, ""), (Self.id("InspectElement"), "Inspect")]))
    }

    @Test func aMenuWithAnythingOverALinkAnImageASelectionOrAFieldIsNotBare() {
        #expect(!PageMenuWords.bare([]))
        #expect(!PageMenuWords.bare([(Self.id("Copy"), "Copy"), (nil, ""), (nil, "Inspect")]))
        #expect(!PageMenuWords.bare([(Self.id("OpenLinkInNewWindow"), "Open Link in New Tab"), (Self.id("Reload"), "Reload")]))
        #expect(!PageMenuWords.bare([(nil, "Open Link in Split View"), (nil, "Inspect")]))
        #expect(!PageMenuWords.bare([(Self.id("Paste"), "Paste"), (nil, "Inspect")]))
        #expect(!PageMenuWords.bare([("copyPicked:", "Copy"), (Self.id("Reload"), "Reload")]))
    }
}

@Suite struct SelectionSearchTests {
    @Test func theItemNamesTheEngineAndTheSelectionAndSearchesAllOfIt() {
        let item = SelectionSearch.item("  plain words \n")
        #expect(item?.title == "Search Google for “plain words”")
        #expect(item?.url.absoluteString == "https://www.google.com/search?q=plain%20words")
        #expect([item?.title, item?.url.absoluteString] == ["Search \(AddressInput.engine.name) for “plain words”", AddressInput.engine.address + "?q=plain%20words"])
    }

    // Chrome's Look Up item cuts this sentence the same way, through Chromium's PrintableSelectionText.
    @Test func aLongSelectionEndsAtTheLastWordBreakWithinFiftyUnits() {
        let words = "Hush probes the page menu with a selection that runs well past fifty characters, so the title cuts it"
        let item = SelectionSearch.item(words)
        #expect(item?.title == "Search Google for “Hush probes the page menu with a selection that…”")
        #expect(item?.url == AddressInput.search(words))
    }

    @Test(arguments: [
        (String(repeating: "a", count: 50), String(repeating: "a", count: 50)),
        (String(repeating: "a", count: 51), String(repeating: "a", count: 49) + "…"),
        (String(repeating: "a", count: 47) + ", b", String(repeating: "a", count: 47) + ", b"),
        (String(repeating: "a", count: 47) + ", bcd", String(repeating: "a", count: 47) + ",…"),
        (String(repeating: "a", count: 46) + "   bcdef", String(repeating: "a", count: 46) + "…"),
        ("a\tb\nc\u{2028}d", "a b c d"),
    ])
    func theTitleCutsTheWayChromiumsTruncateStringDoes(selection: String, shown: String) {
        #expect(SelectionSearch.item(selection)?.title == "Search Google for “\(shown)”")
    }

    @Test func aBlankSelectionHasNoItem() {
        #expect(SelectionSearch.item(" \n\t ") == nil)
    }

    @Test func aSelectionThatReadsAsAnAddressGoesThere() {
        let item = SelectionSearch.item(" example.com/a ")
        #expect(item?.title == "Go to example.com/a")
        #expect(item?.url.absoluteString == "https://example.com/a")
    }

    @Test func theLinkTheMenuIsForAndAnAddressThatIsNoWebPageHaveNoItem() {
        #expect(SelectionSearch.item("https://a.test/x", link: URL(string: "https://a.test/x")) == nil)
        #expect(SelectionSearch.item("mailto:me@a.test") == nil)
    }
}

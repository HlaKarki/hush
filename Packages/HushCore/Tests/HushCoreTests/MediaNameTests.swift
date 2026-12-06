import Foundation
import Testing
import HushCore

@Suite struct MediaNameTests {
    @Test(arguments: [
        ("http://a.test/clips/Big%20Clip.webm", "Big Clip.webm"),
        ("https://a.test/song.mp3?at=1#t=30", "song.mp3"),
        ("https://a.test/films/caf%C3%A9.mp4", "café.mp4"),
        ("https://a.test/a%2Fb.mov", "a/b.mov"),
        ("https://a.test/bad%FF.mp4", "bad%FF.mp4"),
        ("file:///Users/me/My%20Movie.mov", "My Movie.mov"),
    ])
    func theLastPathPartNamesTheFilePercentDecoded(url: String, name: String) {
        #expect(MediaName.of(URL(string: url)!) == name)
    }

    @Test(arguments: ["https://a.test/", "https://a.test", "https://a.test/%20", "https://a.test/a/b/", "https://a.test/b/?at=1", "file:///Users/me/",
                      "data:video/webm;base64,GkXfo0", "about:blank"])
    func anAddressWithNoFileNamesNothing(url: String) {
        #expect(MediaName.of(URL(string: url)!) == nil)
    }
}

import Testing
import HushCore

@Suite struct AboutInfoTests {
    @Test func theVersionAndTheCommitShareTheFirstLine() {
        #expect(AboutInfo.message(version: "0.1.0", commit: "d2a404c", engine: "WebKit 22625.2.8") ==
            "Version 0.1.0 (d2a404c)\nWebKit 22625.2.8")
        #expect(AboutInfo.message(version: "0.1.0", commit: "d2a404c+dirty", engine: "WebKit 22625.2.8") ==
            "Version 0.1.0 (d2a404c+dirty)\nWebKit 22625.2.8")
    }

    @Test func aBuildWithNoCommitShowsTheVersionAlone() {
        #expect(AboutInfo.message(version: "0.1.0", commit: nil, engine: "WebKit 22625.2.8") ==
            "Version 0.1.0\nWebKit 22625.2.8")
        #expect(AboutInfo.message(version: "0.1.0", commit: " ", engine: "WebKit 22625.2.8") ==
            "Version 0.1.0\nWebKit 22625.2.8")
    }

    @Test func aBuildWithNoVersionShowsTheCommitAlone() {
        #expect(AboutInfo.message(version: nil, commit: "d2a404c", engine: "WebKit 22625.2.8") ==
            "d2a404c\nWebKit 22625.2.8")
        #expect(AboutInfo.message(version: "", commit: "d2a404c", engine: "WebKit 22625.2.8") ==
            "d2a404c\nWebKit 22625.2.8")
    }

    @Test func aBuildWithNeitherShowsTheEngineAlone() {
        #expect(AboutInfo.message(version: nil, commit: nil, engine: "WebKit 22625.2.8") == "WebKit 22625.2.8")
    }
}

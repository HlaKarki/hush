import Testing
import HushCore

@Suite struct DebugURLTests {
    @Test func addressesChromiumActsOnBeforeACommitMatch() {
        for address in ["chrome://crash/", "chrome://crash", "CHROME://Crash/", "chrome://crash/rust", "chrome://kill/", "chrome://hang",
                        "chrome://shorthang/", "chrome://quit/", "chrome://restart", "chrome://gpucrash/", "chrome://memory-exhaust/",
                        "chrome://inducebrowsercrashforrealz/", "javascript:alert(1)", "JavaScript:void(0)"] {
            #expect(DebugURL.matches(address), "\(address)")
        }
    }

    @Test func pagesThatCommitDoNotMatch() {
        for address in ["chrome://settings/", "chrome://crashes/", "chrome://network-errors/", "chrome://process-internals/",
                        "arc://crashes/", "https://crash.example.com/", "http://localhost/kill", "about:blank", "view-source:chrome://kill/",
                        "not a url", ""] {
            #expect(!DebugURL.matches(address), "\(address)")
        }
    }
}

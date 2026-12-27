import Foundation
import Testing
import HushCore

@Suite struct ChildEnvironmentTests {
    private static let names = ["HOME", "LOGNAME", "PATH", "SHELL", "TMPDIR", "USER"]

    @Test func aChildSeesSixNamesAndTheFixedPath() {
        #expect(ChildEnvironment.make(home: "/h", user: "u", shell: "/s", temp: "/t") == [
            "HOME": "/h", "USER": "u", "LOGNAME": "u", "SHELL": "/s", "TMPDIR": "/t", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ])
    }

    @Test func aReplayAddsHushsThreeNamesAndChangesNoOther() {
        let plain = ChildEnvironment.make(home: "/h", user: "u", shell: "/s", temp: "/t")
        let replay = ChildEnvironment.make(home: "/h", user: "u", shell: "/s", temp: "/t",
                                           extra: [.socket: "/s/control.sock", .run: "ask:1", .script: "/s/one.json"])
        #expect(replay == plain.merging(["HUSH_SOCKET": "/s/control.sock", "HUSH_RUN": "ask:1", "HUSH_SCRIPT": "/s/one.json"]) { $1 })
    }

    @Test func extraHoldsNoNameButHushsOwn() {
        #expect(ChildEnvironment.Extra.allCases.map(\.rawValue) == ["HUSH_SOCKET", "HUSH_RUN", "HUSH_SCRIPT"])
    }

    // setenv changes the whole process, so the planted names go into one of their own.
    @Test func nothingPlantedInHushReachesAChild() async {
        await #expect(processExitsWith: .success) {
            let before = ChildEnvironment.own()
            for name in Self.names + ["CFFIXED_USER_HOME", "BUN_OPTIONS", "BASH_FUNC_ulimit%%", "HUSH_SOCKET"] { setenv(name, "/planted", 1) }
            setenv("DIRHELPER_USER_DIR_SUFFIX", "revprobe", 1)
            ChildEnvironment.dropMovedTemp()
            let own = ChildEnvironment.own()
            #expect(own == before)
            #expect(own.keys.sorted() == Self.names)
            #expect(own["HOME"].map { FileManager.default.fileExists(atPath: $0) } == true)
            #expect(own["TMPDIR"].map { FileManager.default.isWritableFile(atPath: $0) } == true)
            #expect(own["SHELL"].map { FileManager.default.isExecutableFile(atPath: $0) } == true)
        }
    }

    @Test func aTestInstanceKeepsItsOwnHome() {
        let account = ChildEnvironment.own(), test = ChildEnvironment.own(testHome: "/run/home")
        #expect(test == account.merging(["HOME": "/run/home"]) { $1 })
    }
}

import Foundation
import Testing
import HushCore

@Suite struct ProfileHomeTests {
    private let files = FileManager.default
    private let root: URL
    private var old: URL { root.appending(path: "support/Engine") }
    private var guarded: URL { root.appending(path: "box/Engine") }
    private var marker: URL { root.appending(path: "support/Engine.moved") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "profile-home-\(UUID().uuidString)")
        try files.createDirectory(at: root.appending(path: "support"), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: "box"), withIntermediateDirectories: true)
    }

    private func profile(at dir: URL, cookie: String) throws {
        try files.createDirectory(at: dir.appending(path: "Default"), withIntermediateDirectories: true)
        try cookie.write(to: dir.appending(path: "Default/Cookies"), atomically: true, encoding: .utf8)
    }

    private func cookie(in dir: URL) -> String? { try? String(contentsOf: dir.appending(path: "Default/Cookies"), encoding: .utf8) }

    @Test func anOldProfileMovesIntoTheGuardedFolderAndLeavesAMarker() throws {
        try profile(at: old, cookie: "mine")
        let home = try ProfileHome.settle(old: old, guarded: guarded)
        #expect(home == ProfileHome.Home(dir: guarded, guarded: true, moved: true))
        #expect(cookie(in: guarded) == "mine")
        #expect(!files.fileExists(atPath: old.path))
        #expect(files.fileExists(atPath: marker.path))
    }

    @Test func aGuardedProfileWinsOnEveryLaterLaunch() throws {
        try profile(at: old, cookie: "mine")
        _ = try ProfileHome.settle(old: old, guarded: guarded)
        #expect(try ProfileHome.settle(old: old, guarded: guarded) == ProfileHome.Home(dir: guarded, guarded: true, moved: false))
        try profile(at: old, cookie: "stray")
        #expect(try ProfileHome.settle(old: old, guarded: guarded).dir == guarded)
        #expect(cookie(in: guarded) == "mine")
        #expect(cookie(in: old) == "stray")
    }

    @Test func aFirstLaunchStartsItsProfileInTheGuardedFolder() throws {
        #expect(try ProfileHome.settle(old: old, guarded: guarded) == ProfileHome.Home(dir: guarded, guarded: true, moved: false))
        #expect(!files.fileExists(atPath: marker.path))
    }

    @Test func withNoGuardedFolderTheProfileStaysWhereItIs() throws {
        try profile(at: old, cookie: "mine")
        #expect(try ProfileHome.settle(old: old, guarded: nil) == ProfileHome.Home(dir: old, guarded: false, moved: false))
        #expect(cookie(in: old) == "mine")
    }

    @Test func aMovedProfileThatCannotBeReachedStopsTheLaunch() throws {
        try profile(at: old, cookie: "mine")
        _ = try ProfileHome.settle(old: old, guarded: guarded)
        #expect(throws: ProfileHome.Unreachable.self) { try ProfileHome.settle(old: old, guarded: nil) }
        #expect(!files.fileExists(atPath: old.path))
    }

    @Test func aMovedProfileWhoseFolderIsOutOfReachStopsTheLaunch() throws {
        try profile(at: old, cookie: "mine")
        _ = try ProfileHome.settle(old: old, guarded: guarded)
        try files.moveItem(at: root.appending(path: "box"), to: root.appending(path: "box.away"))
        #expect(throws: ProfileHome.Unreachable.self) { try ProfileHome.settle(old: old, guarded: guarded) }
        #expect(!files.fileExists(atPath: root.appending(path: "box").path))
    }

    @Test func aMovedProfileThatWasDeletedStartsAgainInTheGuardedFolder() throws {
        try profile(at: old, cookie: "mine")
        _ = try ProfileHome.settle(old: old, guarded: guarded)
        try files.removeItem(at: guarded)
        #expect(try ProfileHome.settle(old: old, guarded: guarded) == ProfileHome.Home(dir: guarded, guarded: true, moved: false))
    }

    @Test func aMoveThatFailsKeepsTheOldProfileInUse() throws {
        try profile(at: old, cookie: "mine")
        let blocked = root.appending(path: "support/Engine/Default/Cookies/Engine")
        #expect(try ProfileHome.settle(old: old, guarded: blocked) == ProfileHome.Home(dir: old, guarded: false, moved: false))
        #expect(cookie(in: old) == "mine")
        #expect(!files.fileExists(atPath: marker.path))
    }
}

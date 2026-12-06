import Foundation
import Testing
import HushCore

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "hushcore-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite struct SpaceStoreTests {
    @Test func noFileGivesTheFourDefaultSpaces() {
        let loaded = SpaceStore.load(from: tempDir().appending(path: "spaces.json"))
        #expect(loaded.spaces.map(\.name) == ["General", "Campus", "Office", "Personal"])
        #expect(loaded.problem == nil)
    }

    @Test func savedSpacesComeBackWithTheirProfileFoldersAndIcons() throws {
        let file = tempDir().appending(path: "spaces.json")
        var spaces = SpaceStore.load(from: file).spaces
        spaces[1].profile = "Profile 1"
        spaces[1].icon = "🎓"
        try SpaceStore.save(spaces, profiles: [:], to: file)
        #expect(SpaceStore.load(from: file).spaces == spaces)
    }

    @Test func aProfileKeepsItsSearchSeedAndHowFarItsArcHistoryCopied() throws {
        let file = tempDir().appending(path: "spaces.json")
        let spaces = SpaceStore.load(from: file).spaces
        let profiles = ["Default": ProfileState(searchSeed: 2, arcHistory: ["Default": 235_376, "Profile 1": 12])]
        try SpaceStore.save(spaces, profiles: profiles, to: file)
        let loaded = SpaceStore.load(from: file)
        #expect(loaded.spaces == spaces)
        #expect(loaded.profiles == profiles)
    }

    // Spaces could not share a profile in version 1, so each Space's marks move to its own folder.
    @Test func aVersion1FileMovesEachSpacesMarksToItsProfile() throws {
        let file = tempDir().appending(path: "spaces.json")
        let old = #"{"version":1,"spaces":["#
            + #"{"id":"general","name":"General","profile":"Default","searchSeed":2,"arcHistory":{"Default":40},"sites":[]},"#
            + #"{"id":"campus","name":"Campus","profile":"Profile 1","searchSeed":1,"sites":["example.edu"]},"#
            + #"{"id":"personal","name":"Personal","sites":[]}]}"#
        try Data(old.utf8).write(to: file)
        let loaded = SpaceStore.load(from: file)
        #expect(loaded.problem == nil)
        #expect(loaded.spaces.map(\.profile) == ["Default", "Profile 1", nil])
        #expect(loaded.profiles == ["Default": ProfileState(searchSeed: 2, arcHistory: ["Default": 40]),
                                    "Profile 1": ProfileState(searchSeed: 1)])
        try SpaceStore.save(loaded.spaces, profiles: loaded.profiles, to: file)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(saved?["version"] as? Int == 2)
        let keys = (saved?["spaces"] as? [[String: Any]])?.flatMap(\.keys) ?? []
        #expect(!keys.contains("searchSeed") && !keys.contains("arcHistory"))
    }

    @Test func spacesOnOneProfileShareIt() {
        let spaces = [Space(id: "general", name: "General", profile: "Default"), Space(id: "campus", name: "Campus", profile: "Profile 1"),
                      Space(id: "sam", name: "Sam", profile: "Default"), Space(id: "new", name: "New")]
        #expect(SpaceStore.sharing("sam", in: spaces).map(\.id) == ["general"])
        #expect(SpaceStore.sharing("campus", in: spaces).isEmpty)
        #expect(SpaceStore.sharing("new", in: spaces).isEmpty)
    }

    @Test func aBrokenFileFallsBackToDefaultsAndSaysWhy() throws {
        let file = tempDir().appending(path: "spaces.json")
        try Data("{ not json".utf8).write(to: file)
        let loaded = SpaceStore.load(from: file)
        #expect(loaded.spaces.count == 4)
        #expect(loaded.problem?.contains("spaces.json") == true)
    }

    @Test func twoSpacesWithOneIDIsAProblem() throws {
        let file = tempDir().appending(path: "spaces.json")
        try Data(#"{"version":1,"spaces":[{"id":"a","name":"A","sites":[]},{"id":"a","name":"B","sites":[]}]}"#.utf8).write(to: file)
        let loaded = SpaceStore.load(from: file)
        #expect(loaded.problem?.contains("a") == true)
        #expect(loaded.spaces.map(\.name) == ["General", "Campus", "Office", "Personal"])
    }

    @Test func findMatchesIDOrNameInAnyCase() {
        let spaces = SpaceStore.defaults
        #expect(SpaceStore.find("campus", in: spaces)?.name == "Campus")
        #expect(SpaceStore.find("office", in: spaces)?.id == "office")
        #expect(SpaceStore.find("Work", in: spaces) == nil)
    }

    @Test func aRenameTrimsTheNameAndKeepsTheID() throws {
        let spaces = SpaceStore.defaults.map { $0.id == "campus" ? Space(id: $0.id, name: $0.name, sites: ["example.edu"]) : $0 }
        let renamed = try SpaceStore.renamed(spaces, id: "campus", to: "  School \n").get()
        #expect(renamed.map(\.id) == ["general", "campus", "office", "personal"])
        #expect(renamed.map(\.name) == ["General", "School", "Office", "Personal"])
        #expect(renamed[1].sites == ["example.edu"])
    }

    @Test func anEmptyNameIsAProblem() {
        #expect(SpaceStore.renamed(SpaceStore.defaults, id: "campus", to: " \t ") == .failure(.empty))
    }

    @Test func anotherSpacesNameInAnyCaseIsTaken() {
        #expect(SpaceStore.renamed(SpaceStore.defaults, id: "campus", to: "general") == .failure(.taken("General")))
        #expect(SpaceStore.renamed(SpaceStore.defaults, id: "campus", to: "PERSONAL ") == .failure(.taken("Personal")))
    }

    @Test func anotherSpacesIDIsTaken() {
        let spaces = [Space(id: "general", name: "General"), Space(id: "work", name: "Office Co")]
        #expect(SpaceStore.renamed(spaces, id: "general", to: "Work") == .failure(.taken("Office Co")))
    }

    @Test func theSpacesOwnNameInAnotherCaseIsFine() throws {
        #expect(try SpaceStore.renamed(SpaceStore.defaults, id: "campus", to: "CAMPUS").get()[1].name == "CAMPUS")
    }

    @Test func anUnknownIDChangesNothing() {
        #expect(SpaceStore.renamed(SpaceStore.defaults, id: "work", to: "Work") == .success(SpaceStore.defaults))
    }

    @Test func aNewSpaceGoesLastWithAnIDFromItsName() throws {
        let added = try SpaceStore.added(SpaceStore.defaults, name: "  Reading List! \n", color: "#E0609E").get()
        #expect(added.dropLast() == SpaceStore.defaults[...])
        #expect(added.last == Space(id: "reading-list", name: "Reading List!", color: "#E0609E"))
    }

    @Test func aNewSpaceMadeFromAnotherTakesItsProfile() throws {
        let spaces = [Space(id: "general", name: "General", profile: "Default")]
        #expect(try SpaceStore.added(spaces, name: "Sam", color: "#E0609E", profile: "Default").get().last?.profile == "Default")
        #expect(try SpaceStore.added(spaces, name: "Sam", color: "#E0609E").get().last?.profile == nil)
    }

    @Test func aNameWithNoLettersOrDigitsGetsTheIDSpace() throws {
        #expect(try SpaceStore.added(SpaceStore.defaults, name: "📚", color: "#E0609E").get().last?.id == "space")
    }

    @Test func anIDAnotherSpaceAnswersToTakesASuffix() throws {
        let spaces = SpaceStore.defaults + [Space(id: "school-work", name: "Books"), Space(id: "x", name: "School-Work-2")]
        #expect(try SpaceStore.added(spaces, name: "School Work", color: "#E0609E").get().last?.id == "school-work-3")
    }

    @Test func aLongNameCutsItsIDAt32WithNoHyphenAtTheEnd() throws {
        let id = try SpaceStore.added(SpaceStore.defaults, name: "Thirty one letters and a dashes - here", color: "#E0609E").get().last?.id
        #expect(id == "thirty-one-letters-and-a-dashes")
    }

    @Test func aNewSpaceNeedsAFreeName() {
        #expect(SpaceStore.added(SpaceStore.defaults, name: " \t ", color: "#E0609E") == .failure(.empty))
        #expect(SpaceStore.added(SpaceStore.defaults, name: "personal", color: "#E0609E") == .failure(.taken("Personal")))
        let spaces = [Space(id: "general", name: "General"), Space(id: "work", name: "Office Co")]
        #expect(SpaceStore.added(spaces, name: "WORK", color: "#E0609E") == .failure(.taken("Office Co")))
    }

    @Test func aMoveTakesASpaceLaterOrEarlier() {
        #expect(SpaceStore.moved(SpaceStore.defaults, id: "campus", to: 3).map(\.id) == ["general", "office", "personal", "campus"])
        #expect(SpaceStore.moved(SpaceStore.defaults, id: "personal", to: 1).map(\.id) == ["general", "personal", "campus", "office"])
        #expect(SpaceStore.moved(SpaceStore.defaults, id: "office", to: 2) == SpaceStore.defaults)
    }

    @Test func generalStaysFirst() {
        #expect(SpaceStore.moved(SpaceStore.defaults, id: "general", to: 3) == SpaceStore.defaults)
        #expect(SpaceStore.moved(SpaceStore.defaults, id: "personal", to: 0).map(\.id) == ["general", "personal", "campus", "office"])
    }

    @Test func aMovePastTheEndLandsLast() {
        #expect(SpaceStore.moved(SpaceStore.defaults, id: "campus", to: 9).map(\.id) == ["general", "office", "personal", "campus"])
    }

    @Test func anUnknownIDMovesNothing() {
        #expect(SpaceStore.moved(SpaceStore.defaults, id: "work", to: 1) == SpaceStore.defaults)
    }
}

@Suite struct TaskStoreTests {
    @Test func namesAreShortLowercaseSlugs() {
        #expect(TaskStore.nameProblem("campus-grades") == nil)
        #expect(TaskStore.nameProblem("a_1") == nil)
        #expect(TaskStore.nameProblem("") != nil)
        #expect(TaskStore.nameProblem("Campus") != nil)
        #expect(TaskStore.nameProblem("../etc") != nil)
        #expect(TaskStore.nameProblem("-lead") != nil)
        #expect(TaskStore.nameProblem(String(repeating: "a", count: 65)) != nil)
    }

    @Test func aWrittenTaskReadsBack() throws {
        let root = tempDir()
        let record = TaskRecord(name: "grades", space: "campus", allow: ["example.edu"], state: .suspended,
                                pages: ["https://example.edu/"], created: Date(timeIntervalSince1970: 1000))
        try TaskStore.write(record, root: root)
        #expect(try TaskStore.read("grades", root: root) == record)
        #expect(try TaskStore.read("other", root: root) == nil)
    }

    @Test func logLinesAppendInOrder() throws {
        let root = tempDir()
        try TaskStore.appendLog(["event": "started"], task: "grades", root: root)
        try TaskStore.appendLog(["event": "ended"], task: "grades", root: root)
        let text = try String(contentsOf: root.appending(path: "grades/log.jsonl"), encoding: .utf8)
        let events = text.split(separator: "\n").map { try! JSONDecoder().decode(JSON.self, from: Data($0.utf8))["event"]?.string }
        #expect(events == ["started", "ended"])
    }

    @Test func allSkipsFoldersWithoutATaskFile() throws {
        let root = tempDir()
        try TaskStore.write(TaskRecord(name: "a", space: "general", allow: ["*"], state: .ended, pages: [],
                                       created: Date()), root: root)
        try FileManager.default.createDirectory(at: root.appending(path: "stray"), withIntermediateDirectories: true)
        #expect(TaskStore.all(root: root).map(\.name) == ["a"])
    }
}

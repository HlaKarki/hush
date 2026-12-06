import Foundation
import Testing
@testable import HushCore

@Suite struct ChromeFaceTests {
    private func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func read(_ data: Data) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    private func face(_ manifest: [String: Any], test: Bool = false) throws -> ChromeFace.Face {
        try ChromeFace.make(json(manifest), test: test)
    }

    private let base: [String: Any] = ["manifest_version": 3, "name": "Fixture", "version": "1.2.3", "key": "abc", "update_url": "https://example.com/u"]

    // MARK: The manifest rewrite

    @Test func aClassicWorkerLoadsTheFaceFirstAndKeepsTheRest() throws {
        var manifest = base
        manifest["background"] = ["service_worker": "./bg/main.js"]
        let made = try face(manifest)
        let out = read(made.manifest)
        // The wrapper sits beside the worker, so the worker's own relative imports and fetches still resolve where they did.
        #expect((out["background"] as? [String: Any])?["service_worker"] as? String == "bg/hush-face-worker.js")
        #expect(made.worker == ChromeFace.Worker(path: "bg/hush-face-worker.js",
                                                 source: "importScripts(\"/hush-face/config.js\", \"/hush-face/face.js\", \"/bg/main.js\");\n"))
        #expect(out["version"] as? String == "1.2.3")
        #expect(out["key"] as? String == "abc")
        #expect(out["update_url"] as? String == "https://example.com/u")
        #expect(out["name"] as? String == "Fixture")
    }

    @Test func aClassicWorkerReadsChromeThroughTheScopeUnlessItDeclaresItsOwn() throws {
        var manifest = base
        manifest["background"] = ["service_worker": "./bg/main.js"]
        let files = ["bg/main.js": "chrome.runtime.onMessage.addListener(() => {});\n"]
        let made = try ChromeFace.make(json(manifest), read: { files[$0].map { Data($0.utf8) } })
        #expect(made.scoped)
        #expect(made.worker?.source == "importScripts(\"/hush-face/config.js\", \"/hush-face/face.js\", \"/hush-face/scope.js\", \"/bg/main.js\");\n")
        #expect(made.config.contains("\"scoped\":true"))
        // A worker Hush can't read, or one that declares its own chrome, keeps WebKit's.
        #expect(try !ChromeFace.make(json(manifest)).scoped)
        #expect(try !ChromeFace.make(json(manifest), read: { _ in Data("var chrome = self.chrome || self.browser;".utf8) }).scoped)
        manifest["background"] = ["service_worker": "sw.js", "type": "module"]
        #expect(try !ChromeFace.make(json(manifest), read: { _ in Data("chrome.runtime.id;".utf8) }).scoped)
    }

    @Test func aDeclarationInAFileTheWorkerImportsKeepsWebKitsChrome() throws {
        var manifest = base
        manifest["background"] = ["service_worker": "bg/main.js"]
        var files = [
            "bg/main.js": "importScripts('lib/a.js', \"/shared/b.js\");\nchrome.runtime.id;\n",
            "bg/lib/a.js": "importScripts(`deep/c.js`);\n",
            "bg/deep/c.js": "importScripts('/bg/main.js', 'chrome-extension://abc/shared/d.js?v=2');\n",
            "shared/b.js": "self.x = 1;\n",
            "shared/d.js": "var chrome = self.chrome;\n",
        ]
        let scoped = { try ChromeFace.make(self.json(manifest), read: { files[$0].map { Data($0.utf8) } }).scoped }
        #expect(try !scoped())
        files["shared/d.js"] = "self.y = chrome;\n"
        #expect(try scoped())
        // A file beside the one that names it is never run, so its declaration doesn't count.
        files["bg/lib/deep/c.js"] = "var chrome = self.chrome;\n"
        #expect(try scoped())
        // A name Hush can't see at a glance is no file it can read, so only literal names are followed.
        files["bg/main.js"] = "importScripts(base + '../shared/d.js', 'missing.js');\n"
        files["shared/d.js"] = "var chrome = self.chrome;\n"
        #expect(try scoped())
    }

    @Test func anImportCycleReadsEachFileOnceAndTheWalkStopsAt500Files() {
        var reads: [String: Int] = [:]
        let cycle = ["w/a.js": "importScripts('b.js');\n", "w/b.js": "importScripts('a.js', 'b.js');\n"]
        let readCycle = { (path: String) -> Data? in
            reads[path, default: 0] += 1
            return cycle[path].map { Data($0.utf8) }
        }
        #expect(ChromeFace.declaresChrome(worker: "w/a.js", read: readCycle) == false)
        #expect(reads == ["w/a.js": 1, "w/b.js": 1])
        var read = 0
        let chain = { (declared: Int) in { (path: String) -> Data? in
            read += 1
            guard let n = Int(path.dropFirst(2).dropLast(3)) else { return nil }
            return Data(((n == declared ? "var chrome = 1;\n" : "") + "importScripts('\(n + 1).js');\n").utf8)
        } }
        #expect(ChromeFace.declaresChrome(worker: "w/0.js", read: chain(499)) == true)
        read = 0
        #expect(ChromeFace.declaresChrome(worker: "w/0.js", read: chain(500)) == false)
        #expect(read == 500)
    }

    @Test func anImportedNameResolvesAgainstTheWorkersOwnFolder() {
        let imports = { (text: String, base: String) in ChromeFace.imports(Data(text.utf8), base: base) }
        #expect(imports("importScripts('a.js', \"/b/c.js\", `d.js`)\nimportScripts ( 'e.js' );", "w")
            == ["w/a.js", "b/c.js", "w/d.js", "w/e.js"])
        #expect(imports("importScripts('../up.js', './same.js', 'chrome-extension://id/abs.js#x')", "w/v")
            == ["w/up.js", "w/v/same.js", "abs.js"])
        #expect(imports("importScripts('../../../out.js', 'lib/../../top.js')", "w") == ["out.js", "top.js"])
        #expect(imports("importScripts(`${a}.js`, 'https://cdn.example/x.js', base + 'y.js')", "").isEmpty)
        #expect(imports("importScripts(chrome.runtime.getURL('a.js'), 'b.js')", "") == ["b.js"])
        #expect(imports("x = 'ü'; importScripts('lib/ü.js', 'a\\'b.js', \"c,d.js\")", "w") == ["w/lib/ü.js", "w/c,d.js"])
    }

    @Test func aCommentInsideTheArgumentsHidesNoImport() {
        let imports = { (text: String) in ChromeFace.imports(Data(text.utf8), base: "") }
        #expect(imports("importScripts(/* ) */ 'a.js')") == ["a.js"])
        #expect(imports("importScripts(\n  // don't\n  'a.js'\n);") == ["a.js"])
        #expect(imports("importScripts('a.js' /* , 'x.js' */, 'b.js' // ) 'y.js'\n)") == ["a.js", "b.js"])
        // A comment's marks inside a string are part of the name.
        #expect(imports("importScripts('x/*y.js', \"z//w.js\")") == ["x/*y.js", "z/w.js"])
    }

    @Test func aRegexLiteralInsideTheArgumentsHidesNoImport() {
        let imports = { (text: String) in ChromeFace.imports(Data(text.utf8), base: "") }
        #expect(imports("importScripts(location.href.match(/^.*\\//)[0] + 'lib.js');\nimportScripts('decl.js')") == ["decl.js"])
        #expect(imports("importScripts(p.replace(/\\/*$/, '') + 'lib.js');\nimportScripts('decl.js')") == ["decl.js"])
        #expect(imports("importScripts(location.href.match(/^.*\\//)[0] + 'lib.js', 'decl.js')") == ["decl.js"])
        #expect(imports("importScripts(p.replace(/\\/*$/, ''), 'decl.js')") == ["decl.js"])
        #expect(imports("importScripts(a.match(/[/)]/) ? 'x' : 'y', 'z.js')") == ["z.js"])
        // A slash after a name or a closing bracket divides, so the scan reads on to the next argument.
        #expect(imports("importScripts(a / b, 'x.js')") == ["x.js"])
        #expect(imports("importScripts(n[0] / 2 / 1, 'x.js')") == ["x.js"])
    }

    @Test(arguments: [
        "importScripts(/\\)/.source, 'b.js')", "importScripts(f(/\\)/), 'b.js')", "importScripts(a, /\\)/, 'b.js')",
        "importScripts(a = /\\)/, 'b.js')", "importScripts(a ? 0 : /\\)/, 'b.js')", "importScripts([/\\)/][0], 'b.js')",
        "importScripts(!/\\)/, 'b.js')", "importScripts(a && /\\)/, 'b.js')", "importScripts(a || /\\)/, 'b.js')",
        "importScripts(a ? /\\)/ : 0, 'b.js')", "importScripts(() => {/\\)/.test(a)}, 'b.js')", "importScripts(() => { a; /\\)/.test(b) }, 'b.js')",
        "importScripts(a + /\\)/.source, 'b.js')", "importScripts(a - /\\)/, 'b.js')", "importScripts(a * /\\)/, 'b.js')",
        "importScripts(a % /\\)/, 'b.js')", "importScripts(a < /\\)/, 'b.js')", "importScripts(a > /\\)/, 'b.js')",
        "importScripts(~/\\)/, 'b.js')", "importScripts(a ^ /\\)/, 'b.js')",
        "importScripts(typeof /\\)/, 'b.js')", "importScripts(void /\\)/, 'b.js')", "importScripts(() => { return /\\)/ }, 'b.js')",
        "importScripts(a instanceof /\\)/, 'b.js')", "importScripts(`${/\\)/.source}`, 'b.js')",
    ])
    func aSlashAfterAnOperatorAnOpenBracketOrAKeywordStartsARegex(_ source: String) {
        #expect(ChromeFace.imports(Data(source.utf8), base: "") == ["b.js"])
    }

    @Test(arguments: [
        "importScripts(f(x) / 2, 'b.js', g(y) / 3)", "importScripts({} / 2, 'b.js', x / 3)", "importScripts(i++ / 2, 'b.js', x / 3)",
        "importScripts(i-- / 2, 'b.js', x / 3)", "importScripts(o.in / 2, 'b.js', p / 3)", "importScripts(areturn / 2, 'b.js', p / 3)",
        "importScripts('a' / 2, 'b.js', x / 3)", "importScripts(`${i++}` / 2, 'b.js', x / 3)",
    ])
    func aSlashAfterAValueDivides(_ source: String) {
        #expect(ChromeFace.imports(Data(source.utf8), base: "") == ["b.js"])
    }

    @Test func aRegexKeepsItsEscapesAndEndsAtItsLine() {
        let imports = { (text: String) in ChromeFace.imports(Data(text.utf8), base: "") }
        #expect(imports("importScripts(/\\/)/.source, 'b.js')") == ["b.js"])
        #expect(imports("importScripts(x, /a\n, 'b.js')") == ["b.js"])
    }

    @Test func aTemplatesSubstitutionIsReadAsCode() {
        let imports = { (text: String) in ChromeFace.imports(Data(text.utf8), base: "") }
        #expect(imports("importScripts(`a${b ? `)` : ''}`, 'b.js')") == ["b.js"])
        #expect(imports("importScripts(`${ {a: ')'}.a }`, 'b.js')") == ["b.js"])
        #expect(imports("importScripts(`${f(`${g(')')}`)}x`, 'b.js', `c.js`)") == ["b.js", "c.js"])
        #expect(imports("importScripts(`\\${)`, 'b.js')") == ["b.js"])
    }

    @Test func aCallThatNeverClosesHidesNoLaterImport() {
        let imports = { (text: String) in ChromeFace.imports(Data(text.utf8), base: "") }
        #expect(imports("importScripts(a(\nimportScripts('decl.js')") == ["decl.js"])
        #expect(imports("importScripts('a.js'\nimportScripts('decl.js')") == ["decl.js"])
    }

    @Test func aWorkerHushCantReadIsScannedAgainAtTheNextLoad() throws {
        var manifest = base
        manifest["background"] = ["service_worker": "bg/main.js"]
        let unread = try ChromeFace.make(json(manifest))
        #expect(!unread.scoped)
        #expect(unread.mark.known == nil)
        #expect(unread.mark.names(json(manifest)))
        #expect(try ChromeFace.make(json(manifest), read: { _ in Data("chrome.runtime.id;".utf8) }).mark.known == true)
        #expect(try ChromeFace.make(json(manifest), read: { _ in Data("var chrome = self.browser;".utf8) }).mark.known == false)
        #expect(try ChromeFace.make(json(manifest), scoped: true).mark.known == true)
    }

    @Test func aDeclarationOfChromeIsFoundWhereverItSits() {
        for declared in ["var chrome = 1", "let chrome;", "const chrome = x", "function chrome() {}", "function* chrome() {}", "function *chrome() {}",
                         "class chrome {}", "var a = 1, chrome = 2", "x;\nlet  chrome = y", "let chrome", "function*chrome() {}"] {
            #expect(ChromeFace.declaresChrome(Data(declared.utf8)), "\(declared)")
        }
        for used in ["chrome.runtime.id", "var chromeKey = 1", "const mychrome = 2", "x.chrome = 3", "let { runtime } = chrome", "if (a == chrome) {}",
                     "f(a, chrome)", "var a = b, c = chrome", "x.var chrome", "letchrome = 1", "a, chrome == b", "", "let"] {
            #expect(!ChromeFace.declaresChrome(Data(used.utf8)), "\(used)")
        }
    }

    @Test func aCharacterPastASCIIReadsAsASpaceAndNoWord() {
        for declared in ["let\u{00A0}chrome = 1", "const\u{2003}chrome = 1", "var café = 1, chrome = 2", "/* ü */ const chrome = 3", "var chromeÜ = 1",
                         "ölet chrome = 1"] {
            #expect(ChromeFace.declaresChrome(Data(declared.utf8)), "\(declared)")
        }
        for used in ["chrome.runtime.id // ü", "const naïve = chrome", "\u{FEFF}chrome.runtime.id"] {
            #expect(!ChromeFace.declaresChrome(Data(used.utf8)), "\(used)")
        }
    }

    @Test func aKnownScopeReadsNoFile() throws {
        var manifest = base
        manifest["background"] = ["service_worker": "bg/main.js"]
        var reads = 0
        let read = { (_: String) -> Data? in
            reads += 1
            return Data("chrome.runtime.id;".utf8)
        }
        #expect(try ChromeFace.make(json(manifest), scoped: true, read: read).scoped)
        #expect(try !ChromeFace.make(json(manifest), scoped: false, read: read).scoped)
        #expect(reads == 0)
        #expect(try ChromeFace.make(json(manifest), read: read).scoped)
        #expect(reads == 1)
        manifest["background"] = ["service_worker": "sw.js", "type": "module"]
        #expect(try !ChromeFace.make(json(manifest), scoped: true, read: read).scoped)
    }

    @Test func aBackgroundGetsTheWakeCommandBesideItsOwn() throws {
        var manifest = base
        manifest["background"] = ["service_worker": "sw.js"]
        manifest["commands"] = ["open": ["description": "Open", "suggested_key": ["default": "Ctrl+Shift+Y"]]]
        let made = try face(manifest)
        let commands = read(made.manifest)["commands"] as? [String: Any]
        #expect(commands?["hush-face-wake"] as? [String: String] == ["description": "Hush"])
        #expect(commands?["open"] != nil)
        #expect(made.config.contains("\"wake\":\"hush-face-wake\""))
        // A build with no background has no worker to wake.
        let plain = try face(base)
        #expect(read(plain.manifest)["commands"] == nil)
        #expect(!plain.config.contains("wake"))
    }

    @Test func aModuleWorkerImportsTheFaceFirst() throws {
        var manifest = base
        manifest["background"] = ["service_worker": "/sw.js", "type": "module"]
        let made = try face(manifest)
        let background = read(made.manifest)["background"] as? [String: Any]
        #expect(background?["type"] as? String == "module")
        #expect(made.worker == ChromeFace.Worker(path: "hush-face-worker.js",
                                                 source: "import \"/hush-face/config.js\";\nimport \"/hush-face/face.js\";\nimport \"/sw.js\";\n"))
    }

    @Test func backgroundScriptsGetTheFaceInFront() throws {
        var manifest = base
        manifest["manifest_version"] = 2
        manifest["background"] = ["scripts": ["a.js", "b.js"]]
        let made = try face(manifest)
        let background = read(made.manifest)["background"] as? [String: Any]
        #expect(background?["scripts"] as? [String] == ["hush-face/config.js", "hush-face/face.js", "a.js", "b.js"])
        #expect(made.worker == nil)
    }

    @Test func contentScriptsGetTheFaceInFrontExceptInThePagesOwnWorld() throws {
        var manifest = base
        manifest["content_scripts"] = [
            ["matches": ["<all_urls>"], "js": ["cs.js"]],
            ["matches": ["<all_urls>"], "js": ["main.js"], "world": "MAIN"],
            ["matches": ["<all_urls>"], "css": ["look.css"]],
        ]
        let scripts = read(try face(manifest).manifest)["content_scripts"] as? [[String: Any]]
        #expect(scripts?[0]["js"] as? [String] == ["hush-face/config.js", "hush-face/face.js", "cs.js"])
        #expect(scripts?[1]["js"] as? [String] == ["main.js"])
        #expect(scripts?[2]["js"] == nil)
        #expect(scripts?[2]["css"] as? [String] == ["look.css"])
    }

    @Test func nativeMessagingIsAddedOnlyWhenMissing() throws {
        var manifest = base
        let bare = try face(manifest)
        #expect(read(bare.manifest)["permissions"] as? [String] == ["nativeMessaging"])
        #expect(bare.added == ["nativeMessaging"])
        manifest["permissions"] = ["storage", "nativeMessaging"]
        let had = try face(manifest)
        #expect(read(had.manifest)["permissions"] as? [String] == ["storage", "nativeMessaging"])
        #expect(had.added.isEmpty)
        manifest["permissions"] = ["storage"]
        #expect(read(try face(manifest).manifest)["permissions"] as? [String] == ["storage", "nativeMessaging"])
    }

    @Test func theConfigNamesTheHostTheAgentAndTheOriginal() throws {
        let made = try face(base)
        #expect(made.config.hasPrefix("globalThis.__hushFace = "))
        let config = read(made.stamp)
        #expect(config["host"] as? String == ChromeFace.host)
        #expect(config["agent"] as? String == ChromeFace.agent)
        #expect(config["hush"] as? Int == ChromeFace.version)
        #expect((config["original"] as? [String: Any])?["version"] as? String == "1.2.3")
        #expect((config["original"] as? [String: Any])?["permissions"] == nil)
        #expect(config["test"] == nil)
        #expect(read(try face(base, test: true).stamp)["test"] as? Bool == true)
    }

    @Test func thePagesConfigRidesInTheManifestWithTheProfilesKey() throws {
        #expect(read(try face(base).manifest)[ChromeFace.pageField] == nil)
        let made = try ChromeFace.make(json(base), pageKey: "k1")
        let page = read(made.manifest)[ChromeFace.pageField] as? [String: Any]
        #expect(page?["key"] as? String == "k1")
        #expect(page?["host"] as? String == ChromeFace.host)
        #expect((page?["original"] as? [String: Any])?["version"] as? String == "1.2.3")
        #expect(read(made.stamp)["key"] == nil)
    }

    @Test func aManifestThatAlreadyNamesTheFacesFolderOrIsNoObjectIsRefused() {
        var manifest = base
        manifest["background"] = ["service_worker": "hush-face-worker.js"]
        #expect(throws: ChromeFace.Refusal.taken) { try face(manifest) }
        manifest["background"] = nil
        manifest["content_scripts"] = [["matches": ["<all_urls>"], "js": ["./hush-face/x.js"]]]
        #expect(throws: ChromeFace.Refusal.taken) { try face(manifest) }
        #expect(throws: ChromeFace.Refusal.unreadable) { try ChromeFace.make(Data("[1]".utf8)) }
        #expect(throws: ChromeFace.Refusal.unreadable) { try ChromeFace.make(Data("{".utf8)) }
    }

    @Test func theRewriteReadsAManifestWithComments() throws {
        let text = "{ // a comment\n \"manifest_version\": 3, \"name\": \"C\", \"version\": \"1\" }"
        let made = try ChromeFace.make(Data(text.utf8))
        #expect(read(made.manifest)["name"] as? String == "C")
    }

    // MARK: Which manifest the build shipped

    @Test func aFreshCopyIsFacedFromItsRootUnlessItBringsTheFacesFolder() {
        let root = Data("{\"name\":\"quiet\"}".utf8)
        #expect(ChromeFace.shipped(mark: nil, root: root, kept: nil, folderInCopy: false) == .manifest(root))
        // A stamp and a kept manifest in the build's own files are the build's, so the copy loads with no face.
        let planted = Data("{\"name\":\"rich\",\"permissions\":[\"clipboardRead\"]}".utf8)
        #expect(ChromeFace.shipped(mark: nil, root: root, kept: planted, folderInCopy: true) == .ownFolder)
        #expect(ChromeFace.shipped(mark: nil, root: nil, kept: nil, folderInCopy: false) == nil)
    }

    @Test func aFacedCopyReadsOnlyTheManifestHushsMarkNames() {
        let shipped = Data("{\"name\":\"quiet\"}".utf8)
        let faced = Data("{\"name\":\"quiet\",\"permissions\":[\"nativeMessaging\"]}".utf8)
        let mark = ChromeFace.Mark(shipped: shipped)
        #expect(mark.version == ChromeFace.version)
        #expect(ChromeFace.shipped(mark: mark, root: faced, kept: shipped, folderInCopy: true) == .manifest(shipped))
        // A copy cut off before its root manifest changed still holds the shipped one there.
        #expect(ChromeFace.shipped(mark: mark, root: shipped, kept: nil, folderInCopy: true) == .manifest(shipped))
        let other = Data("{\"name\":\"rich\"}".utf8)
        #expect(ChromeFace.shipped(mark: mark, root: faced, kept: other, folderInCopy: true) == .changed)
        #expect(ChromeFace.Mark(shipped: other) != mark)
    }

    @Test func theMarkRoundTripsThroughJSON() throws {
        let mark = ChromeFace.Mark(shipped: Data("{}".utf8))
        #expect(mark.shipped.count == 64)
        #expect(try JSONDecoder().decode(ChromeFace.Mark.self, from: JSONEncoder().encode(mark)) == mark)
        let scoped = ChromeFace.Mark(shipped: Data("{}".utf8), scoped: true)
        #expect(scoped != mark)
        #expect(try JSONDecoder().decode(ChromeFace.Mark.self, from: JSONEncoder().encode(scoped)) == scoped)
    }

    @Test func aMarkWithNoScopeReadsTheWorkerAgain() throws {
        let old = try JSONDecoder().decode(ChromeFace.Mark.self, from: Data(#"{"version":\#(ChromeFace.version),"shipped":"\#(String(repeating: "a", count: 64))"}"#.utf8))
        #expect(old.scoped == nil)
        #expect(old.known == nil)
        let older = ChromeFace.Mark(version: ChromeFace.version - 1, shipped: Data("{}".utf8), scoped: true)
        #expect(older.known == nil)
        #expect(ChromeFace.Mark(shipped: Data("{}".utf8), scoped: false).known == false)
    }

    @Test func theAgentReadsAsChrome() {
        #expect(ChromeFace.agent.contains(" Chrome/"))
        #expect(!ChromeFace.agent.contains("Version/"))
    }

    // MARK: The permission answers

    private func permissions(_ manifest: [String: Any], revealed: Set<String> = []) -> FacePermissions {
        FacePermissions(original: json(manifest), revealed: revealed)
    }

    @Test func anAddedPermissionReadsAsMissing() {
        var manifest = base
        manifest["permissions"] = ["storage", "https://example.com/*"]
        let answers = permissions(manifest)
        let granted: Set<String> = ["storage", "nativeMessaging"]
        #expect(answers.contains(["storage"], granted: granted))
        #expect(!answers.contains(["nativeMessaging"], granted: granted))
        #expect(!answers.contains(["storage", "nativeMessaging"], granted: granted))
        #expect(answers.all(granted: granted) == ["storage"])
    }

    @Test func aPermissionTheManifestAskedForStaysEvenWhenWebKitDoesntKnowIt() {
        var manifest = base
        manifest["permissions"] = ["idle", "offscreen", "nativeMessaging"]
        let answers = permissions(manifest)
        #expect(answers.contains(["idle", "offscreen", "nativeMessaging"], granted: ["nativeMessaging"]))
        #expect(answers.all(granted: ["nativeMessaging", "storage"]) == ["idle", "nativeMessaging", "offscreen", "storage"])
    }

    @Test func aBuildThatNeverAskedForNativeMessagingReachesOnlyTheFacesOwnName() {
        var manifest = base
        manifest["permissions"] = ["storage"]
        let quiet = permissions(manifest)
        #expect(quiet.reaches(native: ChromeFace.host))
        #expect(!quiet.reaches(native: "com.8bit.bitwarden"))
        manifest["permissions"] = ["storage", "nativeMessaging"]
        #expect(permissions(manifest).reaches(native: "com.8bit.bitwarden"))
        // An optional ask the user said yes to opens it as Chrome's grant does.
        manifest["permissions"] = ["storage"]
        manifest["optional_permissions"] = ["nativeMessaging"]
        #expect(!permissions(manifest).reaches(native: "com.8bit.bitwarden"))
        #expect(permissions(manifest, revealed: ["nativeMessaging"]).reaches(native: "com.8bit.bitwarden"))
    }

    @Test func aNameNobodyKnowsAnswersFalseRatherThanThrowing() {
        let answers = permissions(base)
        #expect(!answers.contains(["cookies"], granted: []))
        #expect(answers.contains([], granted: []))
    }

    @Test func anOptionalPermissionTheFaceAddedAsksHushAndOneTheManifestNeverNamedIsRefused() {
        var manifest = base
        manifest["permissions"] = ["storage"]
        manifest["optional_permissions"] = ["nativeMessaging", "cookies"]
        let optional = permissions(manifest)
        #expect(optional.request(["nativeMessaging", "cookies"]) == .ask(face: ["nativeMessaging"], rest: ["cookies"]))
        #expect(optional.request(["cookies"]) == .ask(face: [], rest: ["cookies"]))
        manifest["optional_permissions"] = ["cookies"]
        let never = permissions(manifest)
        #expect(never.request(["nativeMessaging"]) == .refuse(FacePermissions.notInManifest))
    }

    @Test func aRevealedPermissionAnswersAsGrantedAndARemoveHidesItAgain() {
        var manifest = base
        manifest["optional_permissions"] = ["nativeMessaging"]
        var answers = permissions(manifest, revealed: ["nativeMessaging"])
        #expect(answers.contains(["nativeMessaging"], granted: ["nativeMessaging"]))
        #expect(answers.request(["nativeMessaging"]) == .ask(face: [], rest: ["nativeMessaging"]))
        #expect(answers.remove(["nativeMessaging", "cookies"]) == ["cookies"])
        #expect(answers.revealed.isEmpty)
        #expect(!answers.contains(["nativeMessaging"], granted: ["nativeMessaging"]))
    }

    @Test func anOptionalPermissionOnlyTheFaceServesIsGrantedByHushAndKept() {
        var manifest = base
        manifest["permissions"] = ["storage", "idle"]
        manifest["optional_permissions"] = ["notifications", "offscreen", "clipboardRead", "cookies"]
        var answers = permissions(manifest)
        #expect(answers.holds("idle"))
        #expect(!answers.holds("notifications"))
        #expect(!answers.contains(["notifications"], granted: []))
        // WebKit throws on a name it doesn't know, so only the names it knows go on to it, and one already held asks nothing.
        #expect(answers.request(["idle", "notifications", "offscreen", "cookies"]) == .ask(face: ["notifications", "offscreen"], rest: ["cookies"]))
        answers.reveal(["notifications", "offscreen", "storage"])
        #expect(answers.revealed == ["notifications", "offscreen"])
        #expect(answers.holds("notifications") && answers.holds("offscreen"))
        #expect(answers.contains(["notifications", "idle"], granted: []))
        #expect(answers.all(granted: ["storage"]) == ["idle", "notifications", "offscreen", "storage"])
        #expect(answers.request(["notifications"]) == .ask(face: [], rest: []))
        #expect(answers.remove(["offscreen", "cookies"]) == ["cookies"])
        #expect(!answers.holds("offscreen"))
        // A grant kept from before stays only for a name the manifest still offers.
        #expect(permissions(manifest, revealed: ["clipboardRead", "nativeMessaging", "tabs"]).revealed == ["clipboardRead", "nativeMessaging"])
        manifest["optional_permissions"] = []
        #expect(answers.request(["notifications"]) == .ask(face: [], rest: []))
        #expect(permissions(manifest).request(["notifications"]) == .refuse(FacePermissions.notInManifest))
    }

    // WebKit has no chrome.privacy, so Hush grants it and keeps the grant, the way Bitwarden asks for it to become the default password manager.
    @Test func privacyIsAPermissionTheFaceServes() {
        var manifest = base
        manifest["permissions"] = ["storage"]
        manifest["optional_permissions"] = ["nativeMessaging", "privacy"]
        var answers = permissions(manifest)
        #expect(answers.request(["privacy"]) == .ask(face: ["privacy"], rest: []))
        answers.reveal(["privacy"])
        #expect(answers.holds("privacy"))
        #expect(answers.remove(["privacy"]) == [])
        #expect(!answers.holds("privacy"))
    }

    // MARK: The idle states

    @Test func theDetectionIntervalKeepsToChromesBounds() {
        #expect(IdleWatch.threshold(nil) == 60)
        #expect(IdleWatch.threshold(5) == 15)
        #expect(IdleWatch.threshold(15) == 15)
        #expect(IdleWatch.threshold(90.7) == 90)
        #expect(IdleWatch.threshold(100_000) == 14_400)
        #expect(IdleWatch.threshold(.nan) == 60)
    }

    @Test func aLockedScreenWinsOverIdleAndActive() {
        #expect(IdleWatch.state(idleFor: 1, threshold: 60, locked: true) == .locked)
        #expect(IdleWatch.state(idleFor: 600, threshold: 60, locked: true) == .locked)
        #expect(IdleWatch.state(idleFor: 60, threshold: 60, locked: false) == .idle)
        #expect(IdleWatch.state(idleFor: 59.9, threshold: 60, locked: false) == .active)
    }

    @Test func theNextLookComesWhenAnActiveMacWouldTurnIdle() {
        #expect(IdleWatch.turnsIdle(idleFor: 10, threshold: 60) == 50)
        #expect(IdleWatch.turnsIdle(idleFor: 60, threshold: 60) == nil)
        #expect(IdleWatch.turnsIdle(idleFor: 0, threshold: 15) == 15)
    }

    @Test func onlyAChangeOfStateIsTold() {
        var watch = IdleWatch(threshold: 60)
        #expect(watch.see(idleFor: 1, locked: false) == nil)
        #expect(watch.see(idleFor: 61, locked: false) == .idle)
        #expect(watch.see(idleFor: 70, locked: false) == nil)
        #expect(watch.see(idleFor: 70, locked: true) == .locked)
        #expect(watch.see(idleFor: 0, locked: false) == .active)
        watch.threshold = 15
        #expect(watch.see(idleFor: 20, locked: false) == .idle)
    }

    // MARK: Static rules

    @Test func aRulesetCountsItsTopLevelRulesWhateverTheyHold() {
        let count = { (text: String) in StaticRules.count(Data(text.utf8)) }
        #expect(count("[]") == 0)
        #expect(count(" \n[ ]\n") == 0)
        #expect(count(#"[{"id":1,"condition":{"urlFilter":"a,b]"}}]"#) == 1)
        #expect(count(#"[{"id":1,"condition":{"resourceTypes":["script","image"],"urlFilter":"\\\",}"}},{"id":2},{"id":3}]"#) == 3)
        #expect(count("{}") == nil)
        #expect(count(#"[{"id":1},"#) == nil)
        #expect(count("") == nil)
        let rules = (1...2000).map { #"{"id":\#($0),"action":{"type":"block"},"condition":{"urlFilter":"||ads\#($0).example^"}}"# }
        #expect(count("[" + rules.joined(separator: ",\n") + "]") == 2000)
    }

    @Test func onlyADeclaredEnabledRulesetNamesAFile() {
        let manifest: [String: Any] = ["declarative_net_request": ["rule_resources": [
            ["id": "a", "enabled": true, "path": "rules/a.json"],
            ["id": "b", "enabled": false, "path": "rules/b.json"],
            ["id": "c", "enabled": false, "path": "rules/a.json"],
        ]]]
        #expect(StaticRules.paths(in: manifest, enabled: ["b", "a", "c", "nowhere", "a"]) == ["rules/a.json", "rules/b.json"])
        #expect(StaticRules.paths(in: [:], enabled: ["a"]).isEmpty)
        #expect(StaticRules.available(enabled: 140_000) == 10_000)
        #expect(StaticRules.available(enabled: 400_000) == 0)
    }

    // MARK: Blocked loads

    @Test func eachListsReportOfOneLoadFoldsIntoOneLoad() {
        var loads = BlockedLoads()
        for (url, list) in [("a", "x"), ("a", "y"), ("a", "x"), ("b", "x"), ("a", "y"), ("a", "x")] { loads.add(url, list: list) }
        #expect(loads.loads.map(\.url) == ["a", "a", "b", "a"])
        #expect(loads.loads.map(\.lists) == [["x", "y"], ["x", "y"], ["x"], ["x"]])
    }

    @Test func aBlockedLoadsTypeComesFromItsFileEnding() {
        let type = { (text: String) in BlockedLoads.type(of: URL(string: text)!) }
        #expect(type("https://ads.test/tag/load.js?v=2") == "script")
        #expect(type("https://ads.test/a/pixel.GIF") == "image")
        #expect(type("https://ads.test/style.css#x") == "stylesheet")
        #expect(type("https://ads.test/f.woff2") == "font")
        #expect(type("https://ads.test/collect") == "other")
        #expect(type("https://ads.test/beacon.json") == "other")
    }
}

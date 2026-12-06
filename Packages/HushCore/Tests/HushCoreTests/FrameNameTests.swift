import HushCore
import Testing

@Suite struct FrameNameTests {
    @Test(arguments: [
        ("Hush.SessionStore.write(kept: Swift.Bool) -> ()", "SessionStore.write(kept:)"),
        ("Hush.HushProfile.titled(_: Hush.HushPage, url: Foundation.URL, title: Swift.String) -> ()", "HushProfile.titled(_:url:title:)"),
        ("Hush.HushPage.nextSignIn() -> ()", "HushPage.nextSignIn()"),
        ("Hush.HushEngine.boot() -> Swift.Int32", "HushEngine.boot()"),
        ("Hush.HushApplication.init(coder: __C.NSCoder) -> Hush.HushApplication?", "HushApplication.init(coder:)"),
        ("@objc Hush.HushApplication.sendEvent(__C.NSEvent) -> ()", "@objc HushApplication.sendEvent(_:)"),
        ("static Hush.Tracer.debugStall(ms: Swift.Double, wait: Swift.Bool) -> ()", "static Tracer.debugStall(ms:wait:)"),
        ("Hush.HushPage.(changeSoon in _6EDA07D7100F2D894DCA4D4D9A06FCC4)(Hush.HushPage.(Change in _6EDA07D7100F2D894DCA4D4D9A06FCC4)) -> ()",
         "HushPage.changeSoon(_:)"),
        ("Hush.HushPage.title.getter : Swift.String?", "HushPage.title.getter"),
        ("static Hush.HushPage.restoreHold.getter : Swift.Double", "static HushPage.restoreHold.getter"),
        ("Hush.HushPage.icons.modify : Hush.HushPage.IconState with unmangled suffix \".resume.0\"", "HushPage.icons.modify"),
        ("closure #1 @Swift.MainActor @Sendable (Swift.Error?) -> () in closure #2 ((Swift.String?) -> ()) -> () in closure #1 () -> () in "
            + "Hush.HushPage.(restoringStorage in _6EDA07D7100F2D894DCA4D4D9A06FCC4)(_: __C.WKWebView, then: (__C.WKWebView) -> ()) -> ()",
         "closure #1 in closure #2 in closure #1 in HushPage.restoringStorage(_:then:)"),
        ("partial apply forwarder for closure #1 (Swift.Bool) -> () in closure #1 () -> () in Hush.HushPage.checkHang(after: Swift.Double) -> ()",
         "partial apply forwarder for closure #1 in closure #1 in HushPage.checkHang(after:)"),
        ("implicit closure #2 (HushCore.SiteAnswers.Kind) -> Swift.String in Hush.HushPage.askSite(_: [HushCore.SiteAnswers.Kind], decide: (Swift.Bool) -> ()) -> ()",
         "implicit closure #2 in HushPage.askSite(_:decide:)"),
        ("closure #1 (__C.NSImageRep) -> HushCore.TabIcon.Size in static Hush.HushPage.(frames in _B74F9BB7E8404977288CBB0E64211835)(of: __C.NSImage) -> [HushCore.TabIcon.Size]",
         "closure #1 in static HushPage.frames(of:)"),
        ("(1) suspend resume partial function for Hush.HushPage.screenshot() async throws -> __C.CGImageRef",
         "(1) suspend resume partial function for HushPage.screenshot()"),
        ("HushCore.JSON.init(any: Any?, other: (Any) -> HushCore.JSON?) -> HushCore.JSON", "HushCore.JSON.init(any:other:)"),
        ("generic specialization <Swift.Int> of Swift.Array.append(__owned A) -> ()", "Swift.Array.append(_:)"),
        ("Hush.Pick.first<A where A: Swift.Equatable>(A, in: [A], (A) -> Swift.Bool) -> A?", "Pick.first(_:in:_:)"),
        ("(extension in Hush):__C.NSView.hushFlash(for: Swift.Double) -> ()", "NSView.hushFlash(for:)"),
        ("closure #1 () -> Swift.Int32 in closure #26 @Swift.MainActor () -> Swift.Int32 in Hush", "closure #1 in closure #26 in Hush"),
        ("(extension in Hush):Swift.Dictionary< where A == Swift.String, B == HushCore.JSON>.required(Swift.String) throws -> Swift.String",
         "Swift.Dictionary.required(_:)"),
        ("(extension in Hush):Swift.Array<A where A == Hush.AskWaiter>.finish(Swift.Result<HushCore.JSON, Swift.Error>) -> ()", "Swift.Array.finish(_:)"),
        ("(extension in Swift):Swift.Sequence< where A.Element: Swift.Comparable>.sorted() -> [A.Element]", "Swift.Sequence.sorted()"),
        ("(extension in Swift):Swift.Result< where A: ~Swift.Copyable, A: ~Swift.Escapable>.get() throws(B) -> A", "Swift.Result.get()"),
        ("(extension in Swift):Swift.Task< where B == Swift.Never>.value.getter : A", "Swift.Task.value.getter"),
        ("static (extension in Swift):Swift.Task< where A == Swift.Never, B == Swift.Never>.sleep<A where A1: Swift.Clock>(for: A1.Duration, tolerance: A1.Duration?, clock: A1) async throws -> ()",
         "static Swift.Task.sleep(for:tolerance:clock:)"),
    ])
    func shortensTheShapesItKnows(full: String, short: String) {
        #expect(FrameName.short(full) == short)
    }

    @Test(arguments: [
        "protocol witness for Swift.Encodable.encode(to: Swift.Encoder) throws -> () in conformance Hush.HushProfile.(Saved in _CDAF95AA226BD072C86CA27D5179F900) : Swift.Encodable in Hush",
        "partial apply forwarder for reabstraction thunk helper from @escaping @callee_guaranteed (@guaranteed Hush.HushPage) -> () to @escaping @callee_guaranteed (@in_guaranteed Hush.HushPage) -> (@out ())",
        "type metadata accessor for Hush.HushProfile.Download",
        "static Hush.Size.== infix(Hush.Size, Hush.Size) -> Swift.Bool",
        "Hush.HushPage.reload(fromOrigin: Swift.Bool",
        "CA::Transaction::commit()",
        "-[NSApplication run]",
    ])
    func keepsTheFullNameOfAShapeItDoesNotKnow(full: String) {
        #expect(FrameName.short(full) == full)
    }

    static let specialized: [(String, String)] = [
        ("function signature specialization <Arg[0] = Owned To Guaranteed, Arg[1] = Owned To Guaranteed> of Hush.HushPage.init(configuration: __C.WKWebViewConfiguration, profile: Hush.HushProfile) -> Hush.HushPage",
         "HushPage.init(configuration:profile:)"),
        ("function signature specialization <Arg[3] = Dead> of static Hush.ToolbarView.(button in _0D20046239FC0CD571935884FB2146F2)(Swift.String, Swift.String, ObjectiveC.Selector) -> Hush.FirstClickButton",
         "static ToolbarView.button(_:_:_:)"),
    ]

    @Test(arguments: specialized)
    func aSpecializationReadsAsTheFunctionItSpecializes(full: String, short: String) {
        #expect(FrameName.short(full) == short)
    }

    @Test(arguments: [
        "Hush type metadata accessor for HushCore.SessionPage + 12",
        "Hush type metadata completion function for Hush.JSONStore + 80",
        "Hush __swift_instantiateConcreteTypeFromMangledNameV2 + 40",
        "Hush outlined copy of Swift.String? + 8",
        "Hush reabstraction thunk helper from @escaping @callee_guaranteed () -> () to @escaping @callee_unowned @convention(block) () -> () + 20",
        "Hush partial apply forwarder for reabstraction thunk helper from @callee_guaranteed () -> (@out A) to @escaping @callee_guaranteed () -> (@out A) + 16",
        "Hush lazy protocol witness table accessor for type Hush.Size and conformance Hush.Size : Swift.Equatable in Hush + 4",
        "Hush + 11165000",
    ])
    func aFrameTheCompilerMadeIsNoPlace(frame: String) {
        #expect(FrameName.compilerMade(frame))
    }

    @Test(arguments: [
        "Hush SessionStore.write(kept:) + 120",
        "Hush closure #1 in closure #26 in Hush + 44",
        "Hush partial apply forwarder for closure #1 in closure #1 in HushPage.checkHang(after:) + 12",
        "Hush @objc HushApplication.sendEvent(_:) + 60",
        "Hush hush_sample + 200",
        "Hush main + 12",
    ])
    func aFrameSomeoneWroteIsAPlace(frame: String) {
        #expect(!FrameName.compilerMade(frame))
    }

    @Test func anotherModuleKeepsItsName() {
        #expect(FrameName.short("Foundation.JSONEncoder.encode<A where A: Swift.Encodable>(A) throws -> Foundation.Data") == "Foundation.JSONEncoder.encode(_:)")
    }

    @Test(arguments: [
        ("/Applications/Hush.app/Contents/MacOS/Hush", "Hush"),
        ("/x/build/Hush.app/Contents/MacOS/Hush.debug.dylib", "Hush"),
        ("/usr/lib/system/libsystem_kernel.dylib", "libsystem_kernel.dylib"),
        ("/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit", "AppKit"),
    ])
    func anImageIsNamedByItsFileAndADebugBuildByItsApp(path: String, image: String) {
        #expect(FrameName.image(path) == image)
    }

    @Test func aFrameReadsImageSymbolAndOffset() {
        #expect(FrameName.line(image: "Hush", symbol: "SessionStore.write(kept:)", offset: 120) == "Hush SessionStore.write(kept:) + 120")
        #expect(FrameName.line(image: "AppKit", symbol: nil, offset: 4096) == "AppKit + 4096")
    }

    @Test func theLinkRegisterFoldsIntoThePcWhenItNamesTheSameFunction() {
        let stack = ["Hush Tracer.debugStall(ms:wait:) + 120", "Hush Tracer.debugStall(ms:wait:) + 124", "Hush AppController.handle() + 220", "0x10", "0x10"]
        #expect(FrameName.fold(stack) == ["Hush Tracer.debugStall(ms:wait:) + 120", "Hush AppController.handle() + 220", "0x10", "0x10"])
        #expect(FrameName.fold(["Hush Tree.visit(_:) + 40"]) == ["Hush Tree.visit(_:) + 40"])
        #expect(FrameName.fold([]) == [])
    }

    @Test func recursionBelowTheLinkRegisterKeepsItsDepth() {
        let stack = ["Hush Tree.visit(_:) + 40", "Hush Tree.visit(_:) + 88", "Hush Tree.visit(_:) + 88", "Hush Tree.visit(_:) + 88", "Hush AppController.start() + 20"]
        #expect(FrameName.fold(stack) == ["Hush Tree.visit(_:) + 40", "Hush Tree.visit(_:) + 88", "Hush Tree.visit(_:) + 88", "Hush AppController.start() + 20"])
        let deeper = ["AppKit -[NSView layout] + 4", "Hush Tree.layout() + 8", "Hush Tree.layout() + 8"]
        #expect(FrameName.fold(deeper) == deeper)
    }

    @Test func aStallIsDrawingWhenMostOfItsSamplesAreInTheDisplayCycle() {
        let drawing = ["Hush View.layout() + 4", "AppKit NSDisplayCycleFlush + 656", "UpdateCycle UC::DriverCore::continueProcessing() + 136"]
        let committing = ["QuartzCore CA::Transaction::commit() + 332", "CoreFoundation __CFRunLoopDoObservers + 548"]
        let working = ["Hush Tracer.debugStall(ms:wait:) + 120", "CoreFoundation __CFRunLoopDoSources0 + 332"]
        #expect(FrameName.drawing([drawing, committing, working]))
        #expect(!FrameName.drawing([drawing, working]))
        #expect(!FrameName.drawing([working]))
        #expect(!FrameName.drawing([]))
    }
}

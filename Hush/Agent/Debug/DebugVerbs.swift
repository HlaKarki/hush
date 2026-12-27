import AppKit
import HushCore

// hello answers in every mode. Debug verbs answer only in test mode, so hush-verify can read and drive the shell
// without ever activating Hush.
extension AppController {
    func handleControl(_ request: ControlRequest, client: Int) async -> ControlResponse {
        if testing { screenWatch.check(why: "before a control call") }
        // A scenario reads frames and clicks right after a key, so a dock move ends first unless the scenario holds the clock to read it.
        if testing, request.verb != "debug.motion" { for window in windows { window.shell?.landDocks(unlessFrozen: true) } }
        defer { if testing { screenWatch.check(why: "after \(request.verb)") } }
        do {
            if let result = try await agents.handle(request, client: client) { return .ok(id: request.id, result: result) }
            let result: JSON
            if testing, ["debug.key", "debug.click", "debug.type", "debug.drag", "debug.swipe", "debug.wheel",
                         "debug.menu", "debug.menuView", "debug.mainMenu"].contains(request.verb) {
                if request.args["window"]?.string != "pip" {
                    let target = try debugOwnWindow(request.args) ?? main.window as? HushWindow
                    if let target { standInKey(target) }
                }
            }
            if request.verb.hasPrefix("debug."), !testing {
                throw ControlFailure("unknown_verb", "no verb \(request.verb) outside test mode")
            }
            switch request.verb {
            case "run.step":
                let at = request.args["at"]?.number.flatMap { Int(exactly: $0) }
                try runs.step(try request.args.required("run"), request.args["step"] ?? .null, at: at,
                              title: request.args["title"]?.string, shot: request.args["shot"]?.string)
                result = [:]
            case "run.broke":
                guard let step = request.args["step"]?.number, step >= 0, step == step.rounded() else {
                    throw ControlFailure("bad_args", "args.step must be a whole number")
                }
                guard case .object(let given)? = request.args["names"] else { throw ControlFailure("bad_args", "args.names must be an object") }
                let names = given.compactMapValues(\.string)
                try runs.broke(try request.args.required("run"), step: Int(step), names: names, error: request.args["error"]?.string,
                               url: request.args["url"]?.string, title: request.args["title"]?.string, shot: request.args["shot"]?.string)
                result = [:]
            case "tabs.list":
                result = try tabsReply(request.args)
            case "history.search":
                result = try await historyReply(request.args)
            case "space.create":
                result = try await spaceCreate(request.args)
            case "space.update":
                result = try spaceUpdate(request.args)
            case "space.delete":
                result = try await spaceDelete(request.args)
            case "sidebar.add":
                result = try sidebarAdd(request.args)
            case "sidebar.update":
                result = try sidebarUpdate(request.args)
            case "sidebar.remove":
                result = try await sidebarRemove(request.args)
            case "hello":
                let offered = request.args["versions"]?.array?.compactMap { $0.number.map(Int.init) } ?? []
                guard let version = ControlProtocol.negotiate(offered) else {
                    throw ControlFailure("protocol_mismatch", "Hush speaks protocol \(ControlProtocol.versions), the client offered \(offered)")
                }
                // A hush-agent from before Dec 2026 takes anything but a null cdp for a DevTools socket, so hello keeps naming one.
                result = ["protocol": JSON(version), "version": JSON(engine.version), "cdp": .null,
                          "pid": JSON(Int(getpid()))]
            case "debug.state":
                result = debugState()
            case "debug.trace":
                let span = request.args["window"]?.number ?? TraceLimits.window
                if request.args["forget"]?.bool == true { Tracer.forgetSaves() }
                if request.args["save"]?.bool == true {
                    let (report, file) = await Tracer.saved(reason: "debug", window: span)
                    result = ["report": report, "path": JSON(file?.path)]
                } else {
                    result = ["report": await Tracer.report(reason: "debug", window: span)]
                }
            case "debug.stall":
                guard let ms = request.args["ms"]?.number, (0...10_000).contains(ms) else { throw ControlFailure("bad_args", "args.ms must be 0 to 10000") }
                guard let how = Tracer.StallHow(rawValue: request.args["how"]?.string ?? "busy") else {
                    throw ControlFailure("bad_args", "args.how must be busy, wait, draw, event or loop")
                }
                try await Tracer.debugStall(ms: ms, how: how, mode: request.args["mode"]?.string ?? "hush.debug.loop",
                                            busy: request.args["busy"]?.number ?? 0, in: main.window)
                result = [:]
            case "debug.nowPlaying":
                var pages: [JSON] = []
                for (page, read) in engine.pages.map({ page in (page, Task { await page.nowPlayingSession() }) }) {
                    let place: [String: JSON] = ["id": JSON(page.sessionID), "url": JSON(page.url?.absoluteString)]
                    switch await read.value {
                    case nil: continue
                    case .timedOut?: pages.append(.object(place.merging(["timedOut": true]) { $1 }))
                    case let .answered(active, registered, title)?:
                        pages.append(.object(place.merging(["timedOut": false, "active": JSON(active), "registered": JSON(registered), "title": JSON(title)]) { $1 }))
                    }
                }
                result = .object(NowPlayingRead.read().merging(["pages": .array(pages)]) { $1 })
            case "debug.capture":
                let path: String = try request.args.required("path")
                if request.args["window"]?.string == "pip" { result = try capturePiP(to: path) }
                else if request.args["window"]?.string == "little" { result = try await captureLittle(try debugLittleWindow(), to: path) }
                else if request.args["window"]?.string == "popup" { result = try await capturePopup(try debugPopupWindow(), to: path) }
                else { result = try await captureWindow(to: path, of: try debugBrowserWindow(request.args)) }
            case "debug.claudePage":
                if request.args["close"]?.bool == true {
                    main.leaveClaudePage()
                } else if let task = request.args["task"]?.string {
                    main.showClaudePage(task: task, focus: request.args["focus"]?.bool ?? true,
                                   panel: request.args["panel"]?.bool ?? true)
                }
                result = ["shown": JSON(main.claudeTask)]
            case "debug.key":
                result = try input.key(try request.args.required("key"), modifiers: request.args.strings("modifiers"), in: try debugOwnWindow(request.args))
            case "debug.late":
                guard let ms = request.args["ms"]?.number, ms >= 0 else { throw ControlFailure("bad_args", "args.ms must be a number of 0 or more") }
                try input.postLateKeys([ms])
                result = [:]
            case "debug.backlog":
                guard let ages = request.args["ms"]?.array?.compactMap(\.number), !ages.isEmpty else {
                    throw ControlFailure("bad_args", "args.ms must be a list of numbers")
                }
                try input.postLateKeys(ages)
                result = [:]
            case "debug.flags":
                result = try input.flags(request.args.strings("modifiers"))
            case "debug.click":
                let point = try request.args.point()
                let target: NSWindow? = request.args["window"]?.string == "pip" ? try pipPanel() : try debugOwnWindow(request.args)
                let count = Int(request.args["count"]?.number ?? 1)
                let first = Int(request.args["from"]?.number ?? 1)
                guard first >= 1, count >= first else { throw ControlFailure("bad_args", "args.count must be 1 or more, and args.from between 1 and it") }
                let flags = try FakeInput.modifierFlags(request.args.strings("modifiers"))
                let hold = request.args["hold"]?.number ?? 0
                guard (0...2000).contains(hold) else { throw ControlFailure("bad_args", "args.hold must be 0 to 2000 ms") }
                result = try await input.click(at: point, button: request.args["button"]?.string ?? "left",
                                             from: first, count: count, flags: flags, hold: hold / 1000, in: target)
            case "debug.drag":
                guard let from = request.args["from"]?.array?.compactMap(\.number), from.count == 2,
                      let to = request.args["to"]?.array?.compactMap(\.number), to.count == 2 else {
                    throw ControlFailure("bad_args", "args.from and args.to must be [x, y]")
                }
                result = try await input.drag(from: NSPoint(x: from[0], y: from[1]), to: NSPoint(x: to[0], y: to[1]),
                                            press: request.args["press"]?.bool ?? true, release: request.args["release"]?.bool ?? true)
            case "debug.hover":
                let at = try request.args.point()
                guard let shell = main.shell, let content = main.window?.contentView else { throw ControlFailure("no_window", "no main window") }
                let point = NSPoint(x: at.x, y: content.isFlipped ? at.y : content.bounds.height - at.y)
                let inWindow = content.convert(point, to: nil)
                if let pick = main.stage?.pick.made, !pick.isHidden, pick.bounds.contains(pick.convert(inWindow, from: nil)) {
                    pick.point(at: pick.convert(inWindow, from: nil))
                } else {
                    main.sidebarPointer(shell.convert(inWindow, from: nil))
                    shell.sidebar.list.pointer(inWindow)
                    shell.sidebar.claudeRows.pointer(inWindow)
                    shell.toolbar.pointer(inWindow)
                    main.answerCard?.history.pointer(inWindow)
                    main.answerCard?.chipRow.pointer(inWindow)
                    main.answerCard?.text.pointer(inWindow)
                    for button in Self.fillButtons(in: content) { button.pointer(inWindow) }
                    for button in shell.sidebar.spaceBar.buttons { button.pointer(inWindow) }
                    shell.sidebar.spaceBar.downloads.pointer(inWindow)
                    shell.sidebar.mediaBar.pointer(inWindow)
                    shell.sidebar.downloadsPanel.list.pointer(inWindow)
                    main.commandBar?.pointer(inWindow)
                    toast?.pointer(inWindow)
                    main.appAsk?.showing?.icons?.pointer(inWindow)
                }
                result = ["sent": JSON(true)]
            // A wheel notch never moves the test window's list, so this scrolls its clip view the way a finished scroll leaves it.
            case "debug.scroll":
                guard let y = request.args["y"]?.number else { throw ControlFailure("bad_args", "args.y must be a number") }
                guard let shell = main.shell else { throw ControlFailure("no_window", "no main window") }
                shell.sidebar.list.scroll(NSPoint(x: 0, y: y))
                let list = shell.sidebar.list
                // A tab's load can update the list right after a scroll, so the rows the scroll itself made are read in its turn.
                let viewed = list.layout.order.filter { list.rows[$0] != nil || list.folderRows[$0] != nil }
                result = ["top": JSON(Double(list.visibleRect.minY)), "viewed": .array(viewed.map { JSON($0) })]
            case "debug.swipe":
                guard let x = request.args["x"]?.number, let y = request.args["y"]?.number, let dx = request.args["dx"]?.number else {
                    throw ControlFailure("bad_args", "args.x, args.y and args.dx must be numbers")
                }
                let ms = request.args["ms"]?.number ?? 320
                guard ms >= 16 else { throw ControlFailure("bad_args", "args.ms must be 16 or more") }
                result = try await input.swipe(at: NSPoint(x: x, y: y), dx: dx, steps: Int(ms / 16), hold: request.args["hold"]?.number ?? 0,
                                             press: request.args["press"]?.bool != false, release: request.args["release"]?.bool != false,
                                             cancel: request.args["cancel"]?.bool == true)
            case "debug.wheel":
                guard let x = request.args["x"]?.number, let y = request.args["y"]?.number,
                      let dx = request.args["dx"]?.number else {
                    throw ControlFailure("bad_args", "args.x, args.y and args.dx must be numbers")
                }
                let count = Int(request.args["count"]?.number ?? 1)
                let dy = request.args["dy"]?.number ?? 0
                let press = request.args["press"]?.array?.compactMap(\.number)
                guard press == nil || press?.count == 2 else { throw ControlFailure("bad_args", "args.press must be [x, y]") }
                result = try await input.wheel(at: NSPoint(x: x, y: y), dx: dx, dy: dy, count: count, pixels: request.args["pixels"]?.bool == true,
                                               press: press.map { NSPoint(x: $0[0], y: $0[1]) })
            case "debug.menu":
                result = try input.chooseMenuItem(at: try request.args.point(), title: try request.args.required("title"),
                                            in: try debugOwnWindow(request.args))
            case "debug.mainMenu":
                result = try input.mainMenu(path: try request.args.required("title"))
            case "debug.menuView":
                result = try captureMenuView(at: try request.args.point(), title: try request.args.required("title"),
                                             to: try request.args.required("path"), in: try debugOwnWindow(request.args))
            case "debug.siteSearch":
                guard let space = main.current?.space else { throw ControlFailure("no_space", "no Space is showing") }
                let profile = try await spaces.profile(for: space)
                if let add = request.args["add"]?.array?.compactMap(\.string) {
                    guard add.count == 3 else { throw ControlFailure("bad_args", "args.add must be [name, keyword, template]") }
                    try profile.addSiteSearch(SearchSite(name: add[0], keyword: add[1], template: add[2]))
                }
                if let keyword = request.args["remove"]?.string { try profile.removeSiteSearch(keyword) }
                result = ["sites": .array(profile.siteSearches().map { ["name": JSON($0.name), "keyword": JSON($0.keyword)] })]
            case "debug.pageMenu":
                pageMenus.pick = try request.args.required("pick")
                result = ["armed": JSON(true)]
            case "debug.extension" where request.args["file"] != nil:
                guard let space = main.current?.space else { throw ControlFailure("no_space", "no Space is showing") }
                // Only a Web Store build gets the Chrome face, so `store` lets a test install a fixture as one without the store's prompt.
                switch await installExtension(fromFile: try request.args.required("file"), in: space, fromStore: request.args["store"]?.bool == true) {
                case .success(let made):
                    result = ["ok": JSON(true), "id": JSON(made.id), "name": JSON(made.name), "version": JSON(made.version),
                              "outcome": JSON(made.outcome.rawValue)]
                case .failure(let failure):
                    result = ["ok": JSON(false), "error": JSON(failure.code), "said": JSON(failure.said)]
                }
            case "debug.extension":
                let path: String = try request.args.required("path")
                guard let space = main.current?.space else { throw ControlFailure("no_space", "no Space is showing") }
                let made = await (try await spaces.profile(for: space)).installUnpacked(path)
                if made.ok { sharedExtensions.remember(made.id, folder: path) }
                result = ["id": JSON(made.id), "ok": JSON(made.ok)]
            case "debug.extensionAsk":
                // The Web Store's Add needs the network, so this asks the same way and installs from a folder.
                let path: String = try request.args.required("path")
                let name: String = try request.args.required("name")
                guard let front = main.front, let page = front.tabs.pages[front.id] else { throw ControlFailure("no_page", "no tab is showing") }
                let space = front.tabs.space
                page.askAboutExtension(name, kinds: [], verb: .add, allSpaces: spaces.profileCount > 1) { [weak self] yes, everywhere in
                    guard yes, let self else { return }
                    Task {
                        guard let made = try? await self.spaces.profile(for: space).installUnpacked(path), made.ok else {
                            return Log.line("extension at \(path) didn't install")
                        }
                        self.extensionAdded(made.id, name, everywhere: everywhere, in: space.id, folder: path)
                    }
                }
                result = [:]
            case "debug.extensions":
                let profile = try await debugProfile(request.args)
                await profile.extensionsLoaded()
                result = ["list": .array(profile.installedExtensions().map {
                    ["id": JSON($0.id), "name": JSON($0.name), "enabled": JSON($0.enabled), "fromStore": JSON($0.fromStore), "inPrivate": JSON($0.inPrivate),
                     "running": $0.running.map { JSON($0) } ?? .null]
                })]
            // WebKit has no CDP and so no Playwright, so the harness reads and drives its pages through these verbs.
            case "debug.pages":
                result = ["pages": .array(engine.pages.map(pageEntry))]
            case "debug.eval":
                let body: String = try request.args.required("js")
                // The page hands back text, so a value JSON can't hold, like a window, comes back as null instead of failing the call.
                let wrapped = "const value = await (async () => {\n\(body)\n})();\ntry { return value === undefined ? undefined : JSON.stringify(value); } catch { return undefined; }"
                let text: String?
                if request.args["popup"]?.bool == true {
                    guard let popup = main.extensionPopups?.shown?.popup else { throw ControlFailure("no_popup", "no extension popup shows") }
                    do { text = try await popup.evaluate(asyncBody: wrapped) } catch { throw ControlFailure("eval_failed", "\(error)") }
                } else {
                    let page = try debugPage(request.args)
                    do { text = try await page.evaluate(asyncBody: wrapped) } catch { throw ControlFailure("eval_failed", "\(error)") }
                }
                let answer = text.map { Data($0.utf8) }
                guard answer.map({ JSONNesting.fits($0, within: ControlCodec.maxDepth - 1) }) ?? true else { throw ControlCodec.tooDeep }
                result = ["value": try ControlCodec.answer(try answer.map { try JSONDecoder().decode(JSON.self, from: $0).foundation })]
            case "debug.load":
                let page = try debugPage(request.args)
                guard let url = URL(string: try request.args.required("url")) else { throw ControlFailure("bad_args", "args.url must be a URL") }
                let commits = page.commits
                page.load(url)
                result = ["commits": JSON(commits)]
            case "debug.close":
                try await debugPage(request.args).closeAsClient()
                result = [:]
            case "debug.pointer":
                let page = try debugPage(request.args)
                guard let x = request.args["x"]?.number, let y = request.args["y"]?.number else {
                    throw ControlFailure("bad_args", "args.x and args.y must be numbers in page points")
                }
                // A task's page shows in no pane a test can click, so a click there goes in the way the agent's own input does.
                if request.args["click"]?.bool == true {
                    _ = try await driven(page).agent("input", ["kind": "click", "x": JSON(x), "y": JSON(y)], shots: FileManager.default.temporaryDirectory)
                } else {
                    do { try await page.movePointer(to: CGPoint(x: x, y: y)) } catch { throw ControlFailure("no_pointer", "\(error)") }
                }
                result = [:]
            case "debug.sleep":
                result = ["slept": JSON(await debugSleep(try request.args.required("tab")))]
            case "debug.pressure":
                guard let level = request.args["level"]?.string.flatMap(SleepPolicy.Pressure.init(rawValue:)) else {
                    throw ControlFailure("bad_args", "args.level must be normal, warning or critical")
                }
                debugPressure(level)
                result = [:]
            case "debug.hiddenFor":
                guard let seconds = request.args["seconds"]?.number, seconds >= 0 else { throw ControlFailure("bad_args", "args.seconds must be a number of 0 or more") }
                guard debugHiddenFor(try request.args.required("tab"), seconds: seconds) else { throw ControlFailure("no_page", "that tab has no hidden page") }
                result = [:]
            case "debug.holdArm":
                StageHold.seconds = (request.args["ms"]?.number ?? 0) / 1000
                StageHold.lookup = request.args["lookup"]?.bool ?? false
                StageHold.inside = request.args["inside"]?.bool ?? false
                result = [:]
            case "debug.kill":
                let pid = try request.args["task"]?.string.map { try debugKill(task: $0) } ?? debugKill(try request.args.required("tab"))
                result = ["pid": JSON(Int(pid))]
            case "debug.processEnd":
                guard let reason = request.args["reason"]?.number else { throw ControlFailure("bad_args", "reason must be WebKit's number for the end") }
                try debugProcessEnd(tab: request.args["tab"]?.string, task: request.args["task"]?.string, reason: Int(reason))
                result = [:]
            case "debug.agentLeft":
                result = try await debugAgentLeft(try request.args.required("tab"))
            case "debug.picture":
                let path: String = try request.args.required("path")
                guard let picture = main.shell?.sidebar.pictureList(), let contents = picture.sublayers?.first?.contents,
                      CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { throw ControlFailure("no_picture", "the list has no picture") }
                let rep = NSBitmapImageRep(cgImage: contents as! CGImage)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                result = ["path": JSON(path), "height": JSON(Double(picture.bounds.height))]
            case "debug.motion":
                let reduced = request.args["reduced"]?.bool
                let clear = request.args["clear"]?.bool == true
                let freeze = request.args["freeze"]?.bool
                let advance = request.args["advance"]?.number
                guard reduced != nil || clear || freeze != nil || advance != nil else {
                    throw ControlFailure("bad_args", "args needs reduced or freeze as a bool, clear: true, or advance in seconds")
                }
                if let reduced { Motion.override = reduced }
                if clear { Motion.clearLog() }
                // A glide ends 0.2 s after it starts, so a check that a row glides stops the window's clock until it has read the row.
                if let freeze, let layer = main.window?.contentView?.layer {
                    if freeze, layer.speed != 0 {
                        layer.timeOffset = layer.convertTime(CACurrentMediaTime(), from: nil)
                        layer.speed = 0
                    } else if !freeze, layer.speed == 0 {
                        let paused = layer.timeOffset
                        layer.speed = 1
                        layer.timeOffset = 0
                        layer.beginTime = 0
                        layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - paused
                    }
                }
                // A dock move steps real frames, so a held clock moved on by hand shows the frames of that moment.
                if let advance, let layer = main.window?.contentView?.layer, layer.speed == 0 {
                    layer.timeOffset += advance
                    // A layer's shown value follows the clock only from the next commit, so the move is committed before anything reads it.
                    CATransaction.flush()
                    main.shell?.stepDocks()
                }
                // Every other call lands a dock move first, so this answer is the one place a scenario sees a move end with no help.
                result = ["reduced": JSON(Motion.reduced),
                          "sidebarDock": (main.shell?.sidebarDocking).map { JSON($0) } ?? .null,
                          "panelDock": (main.shell?.panelDocking).map { JSON($0) } ?? .null,
                          "dockSteps": .array((main.shell?.dockSteps ?? []).map { JSON(Double($0)) })]
            case "debug.windowSize":
                // The window stays where the harness parked it and only its size changes, the way a drag on its corner would change it.
                guard let window = main.window, let width = request.args["width"]?.number, let height = request.args["height"]?.number else {
                    throw ControlFailure("bad_args", "args.width and args.height must be numbers")
                }
                var frame = window.frame
                frame.origin.y += frame.height - height
                frame.size = NSSize(width: width, height: height)
                window.setFrame(frame, display: true)
                result = ["frame": Self.json(window.frame)]
            case "debug.frameEnd":
                // The test window stays offscreen, so this resizes it and records the frame the way the end of a user's drag would.
                guard let kind = request.args["kind"]?.string, kind == "private" || kind == "little",
                      let x = request.args["x"]?.number, let y = request.args["y"]?.number,
                      let width = request.args["width"]?.number, let height = request.args["height"]?.number else {
                    throw ControlFailure("bad_args", "args.kind must be private or little, and x, y, width and height numbers")
                }
                guard let window = kind == "private" ? privateWindows.last?.window : littles.last?.window else {
                    throw ControlFailure("no_window", "no \(kind) window is open")
                }
                window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: width, height: height)), display: true)
                let frame = NSRect(x: x, y: y, width: width, height: height)
                if kind == "private" { rememberPrivateFrame(frame) } else { rememberLittleFrame(frame) }
                result = ["frame": Self.json(window.frame)]
            case "debug.appearance":
                let names: [String: NSAppearance.Name] = ["light": .aqua, "dark": .darkAqua]
                let name = request.args["name"]?.string
                guard name == nil || names[name ?? ""] != nil else { throw ControlFailure("bad_args", "args.name must be light or dark, or left out to follow the system") }
                // Only this test app changes, so the Mac's own setting stays as the user has it.
                NSApp.appearance = name.flatMap { names[$0] }.flatMap(NSAppearance.init(named:))
                result = ["appearance": JSON(Self.appearanceName)]
            case "debug.clipboard":
                TestPasteboard.board.clearContents()
                TestPasteboard.board.setString(try request.args.required("text"), forType: .string)
                if let html = request.args["html"]?.string { TestPasteboard.board.setString(html, forType: .html) }
                result = [:]
            case "debug.openPanel":
                PanelGate.armOpen(request.args["paths"]?.array?.compactMap(\.string), hold: request.args["hold"]?.bool == true)
                result = [:]
            case "debug.savePanel":
                PanelGate.arm(try request.args.required("path"))
                result = ["armed": JSON(true)]
            case "debug.inspect":
                // A task's page shows in no pane a key reaches, so this asks the way its page menu's Inspect item would.
                try debugPage(request.args).openDevTools(.inspect)
                result = [:]
            case "debug.inspectorStore":
                let close = request.args["close"]?.bool == true
                guard let found = engine.inspectorStore(of: try debugPage(request.args), close: close) else {
                    throw ControlFailure("unsupported", "this engine has no inspector store to read")
                }
                result = ["hush": JSON(found.hush), "persistent": JSON(found.persistent), "outsideProfiles": JSON(found.outsideProfiles),
                          "dir": JSON(found.dir), "loaded": JSON(found.loaded)]
            case "debug.pipTurnDown":
                guard let count = request.args["count"]?.number, count >= 0, count == count.rounded() else {
                    throw ControlFailure("bad_args", "args.count must be a whole number")
                }
                PiPTurnDowns.armed = Int(count)
                result = ["armed": JSON(PiPTurnDowns.armed)]
            case "debug.update":
                let old = updater.standIn ?? .init(active: true, shown: true, unseenFor: 0, idleFor: 0)
                updater.standIn = .init(active: request.args["active"]?.bool ?? old.active, shown: request.args["shown"]?.bool ?? old.shown,
                                        unseenFor: request.args["unseenFor"]?.number ?? old.unseenFor,
                                        idleFor: request.args["idleFor"]?.number ?? old.idleFor)
                if request.args["activate"]?.bool == true { updater.becameActive() } else { updater.evaluate() }
                result = ["state": JSON(updater.state)]
            case "debug.iconLookups":
                if let hold = request.args["hold"]?.bool { IconLookups.held = hold }
                let counts = IconLookups.counts(for: request.args["url"]?.string)
                result = ["held": JSON(IconLookups.held), "waiting": JSON(counts.waiting), "landed": JSON(counts.landed), "dropped": JSON(counts.dropped)]
            // A 9 ms restore always beats the view's first load, so a test holds it back to see which waits for which.
            case "debug.holdRestore":
                guard let ms = request.args["ms"]?.number, ms >= 0 else { throw ControlFailure("bad_args", "args.ms must be a number of 0 or more") }
                let keepsState = request.args["state"]?.bool ?? true
                engine.holdRestores(for: ms / 1000, keepingState: keepsState)
                result = ["ms": JSON(ms), "state": JSON(keepsState)]
            case "debug.holdQuit":
                engine.holdsQuit = true
                result = [:]
            case "debug.endLoadGap":
                engine.endLoadGap()
                result = [:]
            case "debug.holdSuspend":
                guard let ms = request.args["ms"]?.number, ms >= 0 else { throw ControlFailure("bad_args", "ms must be a number of 0 or more") }
                agents.suspendHold = ms / 1000
                result = [:]
            // Under load a short lease can end before the read that expects it, so a test sets how long the next ones run.
            case "debug.awakeFor":
                guard let seconds = request.args["seconds"]?.number, seconds > 0 else {
                    throw ControlFailure("bad_args", "seconds must be a number over 0")
                }
                agents.awakeFor = seconds
                result = [:]
            case "debug.displayChanged":
                let handler = NSSelectorFromString("_displayChangedSoAdjustWindows:")
                guard let method = class_getInstanceMethod(NSWindow.self, handler) else {
                    throw ControlFailure("unsupported", "NSWindow has no display change handler")
                }
                typealias Changed = @convention(c) (AnyObject, Selector, Bool) -> Unmanaged<AnyObject>?
                let changed = unsafeBitCast(method_getImplementation(method), to: Changed.self)
                // A display change can move each window onto a screen, so each is unseen and lets clicks through until the watch sends it back.
                let windows = NSApp.windows
                let kept = windows.map { ($0.alphaValue, $0.ignoresMouseEvents) }
                for window in windows {
                    window.alphaValue = 0
                    window.ignoresMouseEvents = true
                }
                for window in windows { _ = changed(window, handler, true) }
                let frames: [JSON] = windows.filter(\.isVisible).map { ["title": JSON($0.title), "frame": Self.json($0.frame)] }
                screenWatch.check(why: "debug.displayChanged")
                for (window, (alpha, ignores)) in zip(windows, kept) {
                    window.alphaValue = alpha
                    window.ignoresMouseEvents = ignores
                }
                result = ["windows": .array(frames)]
            case "debug.occlusion":
                guard let window = main.window as? HushWindow else { throw ControlFailure("no_window", "the main window isn't up") }
                window.standInOcclusion = request.args["covered"]?.bool.map { $0 ? [] : .visible }
                NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
                result = ["occluded": JSON(!window.occlusionState.contains(.visible))]
            case "debug.mouseButtons":
                TestButtons.held = request.args["held"]?.number.map { Int($0) }
                result = ["held": TestButtons.held.map { JSON($0) } ?? .null]
            // A test can't send a page from an iPhone, so it hands the delegate the activity macOS would.
            case "debug.handoff":
                let activity = NSUserActivity(activityType: request.args["type"]?.string ?? NSUserActivityTypeBrowsingWeb)
                // NSUserActivity raises an exception for a page that isn't http or https, so a test can only leave the page out.
                if let url = request.args["url"]?.string.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme ?? "") {
                    activity.webpageURL = url
                }
                let takes = application(NSApp, willContinueUserActivityWithType: activity.activityType)
                result = ["takes": JSON(takes), "handled": JSON(takes && application(NSApp, continue: activity) { _ in })]
            case "debug.reopen":
                let shown = NSApp.windows.contains { $0.isVisible }
                result = ["handled": JSON(!applicationShouldHandleReopen(NSApp, hasVisibleWindows: shown))]
            case "debug.notification":
                let target: NoteTarget
                if let run = request.args["run"]?.string {
                    target = .chat(run)
                } else if let site = (request.args["site"]?.number).map(Int.init) {
                    target = .site(site)
                } else if request.args["edit"] != nil {
                    target = .edit
                } else {
                    target = .task(try request.args.required("task"))
                }
                guard notifier.posted.contains(where: { $0.target == target }) else {
                    throw ControlFailure("unknown_notification", "no notification \(target.id)")
                }
                // A site's banner also has the site's own buttons and a close button, which Hush's own banners lack.
                if case .site(let number) = target, let button = (request.args["button"]?.number).map(Int.init) {
                    notifier.answer(site: number, .button(button))
                } else if case .site(let number) = target, request.args["dismiss"]?.bool == true {
                    notifier.answer(site: number, .dismissed)
                } else {
                    notifier.click(target)
                }
                result = ["clicked": JSON(target.id)]
            // The prompt's Always Allow needs a blocked pop-up on the user's own tab first, so a test sets the site's saved answer here.
            case "debug.popups":
                let space = try debugSpace(request.args)
                guard let page = request.args["url"]?.string.flatMap(URL.init(string:)), page.host() != nil else {
                    throw ControlFailure("bad_args", "url must name a site")
                }
                let profile = try await spaces.profile(for: space)
                if request.args["allow"]?.bool == false {
                    result = ["reset": JSON(Double(profile.resetPermissions(for: page)))]
                } else {
                    profile.allowPopups(at: page)
                    result = [:]
                }
            case "debug.history":
                let profile = try await debugProfile(request.args)
                let rows = await profile.searchHistory(request.args["search"]?.string ?? "")
                result = ["rows": .array(rows.map {
                    ["url": JSON($0.url), "title": JSON($0.title), "visits": JSON(Double($0.visits)), "typed": JSON(Double($0.typed)),
                     "last": JSON($0.last.timeIntervalSince1970)]
                })]
            case "debug.cookies":
                let profile: HushProfile
                if request.args["deleted"]?.bool == true {
                    guard let gone = engine.lastDeleted else { throw ControlFailure("no_profile", "no profile was deleted this launch") }
                    profile = gone
                } else {
                    profile = try await debugProfile(request.args)
                }
                guard let cookies = await profile.storedCookies() else {
                    throw ControlFailure("unsupported", "this engine's cookie store can't be read back")
                }
                result = ["cookies": .array(cookies.sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }.map {
                    ["name": JSON($0.name), "value": JSON($0.value), "domain": JSON($0.domain), "path": JSON($0.path),
                     "secure": JSON($0.isSecure), "httpOnly": JSON($0.isHTTPOnly), "session": JSON($0.isSessionOnly),
                     "sameSite": JSON($0.sameSitePolicy?.rawValue.lowercased()), "expires": $0.expiresDate.map { JSON($0.timeIntervalSince1970) } ?? .null]
                })]
            // A visit a test makes is always now, so this writes one from some seconds ago for a check that reads a time range.
            case "debug.visit":
                let space = try debugSpace(request.args)
                // A seed brings thousands of visits, so args.visits takes a list of what one visit's args say.
                let asked = request.args["visits"]?.array ?? [.object(request.args)]
                let visits = try asked.map { visit in
                    guard let url = visit["url"]?.string.flatMap({ URL(string: $0) }), let ago = visit["ago"]?.number else {
                        throw ControlFailure("bad_args", "args.url must be a URL and args.ago a number of seconds")
                    }
                    return HistoryVisit(url: url, title: visit["title"]?.string ?? "", time: Date().addingTimeInterval(-ago),
                                        transition: visit["typed"]?.bool == true ? 1 : 0)
                }
                result = ["added": JSON(await (try await spaces.profile(for: space)).addVisits(visits))]
            case "debug.type":
                let text: String = try request.args.required("text")
                let panel = try debugOwnWindow(request.args)
                for character in text { _ = try input.key(String(character), modifiers: character.isUppercase ? ["shift"] : [], in: panel) }
                result = ["typed": JSON(text.count)]
            default:
                throw ControlFailure("unknown_verb", "no verb \(request.verb)\(testing ? "" : " outside test mode")")
            }
            if !options.bench, ["debug.key", "debug.type", "debug.click", "debug.drag", "debug.swipe"].contains(request.verb) { await FakeInput.passEvent() }
            return .ok(id: request.id, result: result)
        } catch let failure as ControlFailure {
            return .failed(id: request.id, failure)
        } catch {
            return .failed(id: request.id, ControlFailure("internal", "\(error)"))
        }
    }

    var input: FakeInput {
        FakeInput(window: main.window, littles: littles)
    }

    func shellFrame(_ view: NSView) -> JSON { subject.window?.contentView.map { Self.frame(view, in: $0) } ?? .null }

    func debugSpace(_ args: [String: JSON]) throws -> Space {
        let id: String = try args.required("space")
        guard let space = spaces.find(id) else { throw ControlFailure("no_space", "no Space \(id)") }
        return space
    }

    func debugProfile(_ args: [String: JSON]) async throws -> HushProfile {
        try await spaces.profile(for: try debugSpace(args))
    }

    // args.page is a page's id from debug.pages, args.tab a tab's id, and neither means the focused pane.
    func debugPage(_ args: [String: JSON]) throws -> HushPage {
        if let id = args["page"]?.number {
            guard let page = engine.pages.first(where: { Double($0.sessionID) == id }) else { throw ControlFailure("no_page", "no page \(Int(id))") }
            return page
        }
        if let tab = args["tab"]?.string {
            guard let page = spaceTabs.values.lazy.compactMap({ $0.pages[tab] }).first else {
                throw ControlFailure("no_page", "tab \(tab) has no page")
            }
            return page
        }
        guard let page = main.page else { throw ControlFailure("no_page", "no tab is showing") }
        return page
    }

    // window: "little" reaches the newest Little window, the one a test just opened.
    func debugLittleWindow() throws -> LittleWindow {
        guard let little = littles.last else { throw ControlFailure("no_little", "no Little window is open") }
        return little
    }

    // window: "popup" reaches the newest pop-up window.
    func debugPopupWindow() throws -> PopupWindow {
        guard let popup = popups.last else { throw ControlFailure("no_popup", "no pop-up window is open") }
        return popup
    }

    // window: 0 is the main window and each later number is the next private window, as debug.state's windows lists them.
    func debugBrowserWindow(_ args: [String: JSON]) throws -> BrowserWindow? {
        guard let index = args["window"]?.number else { return nil }
        guard let at = Int(exactly: index), windows.indices.contains(at) else { throw ControlFailure("no_window", "no window \(index)") }
        return windows[at]
    }

    func debugOwnWindow(_ args: [String: JSON]) throws -> HushWindow? {
        if let shell = try debugBrowserWindow(args) { return shell.window as? HushWindow }
        switch args["window"]?.string {
        case "little": return try debugLittleWindow().window
        case "popup": return try debugPopupWindow().window
        default: return nil
        }
    }
}

extension [String: JSON] {
    func point() throws -> NSPoint {
        guard let x = self["x"]?.number, let y = self["y"]?.number else { throw ControlFailure("bad_args", "args.x and args.y must be numbers") }
        return NSPoint(x: x, y: y)
    }

    func strings(_ key: String) -> [String] { self[key]?.array?.compactMap(\.string) ?? [] }

    func required(_ key: String) throws -> String {
        guard let value = self[key]?.string else { throw ControlFailure("bad_args", "args.\(key) must be a string") }
        return value
    }
}

import AppKit
import CryptoKit
import HushCore

extension AppController {
    // A hidden page may have no host view yet and asking for one would make it, so only a shown pane gives its frame.
    func pageEntry(_ page: HushPage) -> JSON {
        let tab = tabID(of: page)
        let owner = windows.first { $0.shownPanes.contains { $0 === page } }
        let frame = owner?.window?.contentView.map { Self.frame(page.hostView, in: $0) } ?? .null
        return ["id": JSON(page.sessionID), "tab": JSON(tab), "url": JSON(page.url?.absoluteString), "title": JSON(page.title),
                "visibility": JSON(page.visibility), "loading": JSON(page.isLoading), "commits": JSON(page.commits),
                "zoom": JSON(page.zoom), "frame": frame, "process": JSON(Int(driven(page).contentProcess)),
                "screen": screenEntry(page, in: owner?.window?.contentView)]
    }

    func screenEntry(_ page: HushPage, in content: NSView?) -> JSON {
        guard let mode = page.screen else { return .null }
        let view = content.flatMap { content in page.web.map { Self.frame($0, in: content) } } ?? .null
        return ["w": JSON(mode.size.width), "h": JSON(mode.size.height), "choice": JSON(mode.choice == .fit ? "fit" : "actual"),
                "zoom": JSON(page.zoom), "percent": page.screenLayout.map { JSON($0.percent) } ?? .null, "agent": JSON(mode.phoneAgent), "view": view,
                "shown": content.map { Self.frame(page.shownFrame, of: page.hostView, in: $0) } ?? .null]
    }

    func littleState() -> JSON {
        .array(littles.map { little in
            let content = little.window.contentView
            content?.layoutSubtreeIfNeeded()
            let frame = { (view: NSView) -> JSON in content.map { Self.frame(view, in: $0) } ?? .null }
            return ["space": JSON(little.space.id), "title": JSON(little.window.title), "url": JSON(little.page?.url?.absoluteString),
                    "loading": JSON(little.page?.isLoading ?? false),
                    "address": JSON(little.address), "fieldFocused": JSON(little.fieldFocused),
                    "pageFocused": JSON(little.page?.hasFocus ?? false), "frame": Self.json(little.window.frame),
                    "field": frame(little.field),
                    "insecure": ["shown": JSON(!little.insecure.isHidden), "frame": frame(little.insecure)],
                    "open": ["title": JSON(little.open.title), "frame": frame(little.open), "enabled": JSON(little.open.isEnabled),
                             "tip": JSON(little.open.toolTip)],
                    "chevron": frame(little.chevron), "chevronEnabled": JSON(little.chevron.isEnabled),
                    "toast": Self.toastState(little.toast, in: content),
                    "webDialog": little.overlay.dialog.map { dialog -> JSON in
                        let responder = little.window.firstResponder as? NSView
                        return ["title": JSON(dialog.title), "frame": frame(dialog.hostView),
                                "focused": JSON(responder?.isDescendant(of: dialog.hostView) ?? false), "preview": Self.previewState(dialog, in: content)]
                    } ?? .null,
                    "page": little.page.map { frame($0.hostView) } ?? .null,
                    "prompt": JSON(!little.prompt.isHidden), "nativeSheet": JSON(little.window.attachedSheet != nil),
                    "sheet": Self.sheetState(little.dialogs, in: content)]
        })
    }

    // A password field's text never leaves the dialog, so only the first field's text shows.
    static func sheetState(_ dialogs: CardDialog?, in content: NSView?) -> JSON {
        guard let dialogs, let shown = dialogs.showing else { return .null }
        let buttons = dialogs.view.buttons
        return ["kind": JSON(shown.dialog.kind.rawValue), "title": JSON(shown.dialog.title),
                "message": JSON(shown.dialog.message), "text": JSON(shown.fields.first?.stringValue),
                "fields": .array(shown.fields.map { JSON($0.placeholderString ?? "") }),
                "typing": shown.fields.firstIndex { $0.currentEditor() != nil }.map { JSON(Double($0)) } ?? .null,
                "buttons": .array(buttons.map { JSON($0.action.title) }),
                "keys": .array(buttons.map { JSON($0.action.keys.joined()) }),
                "buttonFrames": .array(buttons.map { button in content.map { frame(button, in: $0) } ?? .null }),
                "frame": content.map { frame(dialogs.view.panel, in: $0) } ?? .null]
    }

    // Info.plist can name an icon the compiled catalog lacks, so the name counts only when its image loads.
    static let appIcon = (Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String)
        .flatMap { NSImage(named: $0) == nil ? nil : $0 }

    // Each BrowserWindow's own shell, read through the same readers as the top-level keys, which stay the main window's.
    func windowState(_ window: BrowserWindow) -> JSON {
        stateWindow = window
        defer { stateWindow = nil }
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let win = window.window
        return ["kind": JSON(window.isPrivate ? "private" : "main"), "frame": win.map { Self.json($0.frame) } ?? .null,
                "key": JSON(win.map { $0 === NSApp.keyWindow || ($0 as? HushWindow)?.actsKey == true } ?? false),
                "title": JSON(win?.title), "appearance": JSON(win?.effectiveAppearance.name.rawValue),
                "visible": JSON(win?.isVisible ?? false), "space": JSON(window.current?.space.id),
                "tint": JSON(window.shell.map { SpaceColor.hex($0.tint) }),
                "address": JSON(window.addressField?.stringValue),
                "sidebar": sidebarState(), "whatsNew": whatsNewState(), "toolbar": toolbarState(), "extensions": extensionsState(), "commandBar": commandBarState(), "emptyCard": window.emptyCard.map {
                    Self.emptyCardState($0, in: window.window?.contentView) } ?? Self.hiddenEmptyCard,
                "toast": window.toast.map { Self.toastState($0, in: window.window?.contentView) } ?? .null,
                "tabs": JSON.object(window.spaceTabs.mapValues(tabsState)),
                "page": window.page.map { p in
                    ["url": JSON(p.url?.absoluteString), "title": JSON(p.title), "loading": JSON(p.isLoading), "focused": JSON(p.hasFocus),
                     "frame": window.window?.contentView.map { Self.frame(p.hostView, in: $0) } ?? .null]
                } ?? .null,
                "permission": permissionState(), "sheet": Self.sheetState(window.openDialog, in: window.window?.contentView),
                "askShown": JSON(window.shell?.toolbar.ask.isHidden == false),
                "downloads": .array(window.downloads.rows.map { ["id": JSON($0.id), "name": JSON($0.name), "state": JSON($0.state.rawValue)] }),
                "pageViews": .array(window.pageHost.map { Self.viewLines($0, responder: win?.firstResponder as? NSView) } ?? [])]
    }

    func debugState() -> JSON {
        // A view that changed waits for the next display pass to lay out, so frames read before it would be stale.
        subject.window?.contentView?.layoutSubtreeIfNeeded()
        // A layer's shown value follows an animation only from the next commit, so one added this turn is committed before the glow's head is read.
        CATransaction.flush()
        let responder = subject.window?.firstResponder
        let inPage = (responder as? NSView).map { view in subject.pageHost.map { view.isDescendant(of: $0) } ?? false } ?? false
        let inClaudeDialog = (responder as? NSView).map { view in subject.claudeDialog.map { view.isDescendant(of: $0.view) } ?? false } ?? false
        return [
            "app": ["active": JSON(NSApp.isActive), "hidden": JSON(NSApp.isHidden),
                    "policy": JSON(NSApp.activationPolicy().rawValue), "icon": JSON(Self.appIcon)],
            "window": subject.window.map { w in
                ["title": JSON(w.title), "key": JSON(w.isKeyWindow), "main": JSON(w.isMainWindow),
                 "visible": JSON(w.isVisible), "occluded": JSON(!w.occlusionState.contains(.visible)),
                 "activeSpace": JSON(w.isOnActiveSpace), "frame": Self.json(w.frame),
                 "lights": JSON(w.standardWindowButton(.closeButton)?.isHidden == false),
                 "titleActions": ["count": JSON((w as? HushWindow)?.titleActions.count ?? 0),
                                  "last": JSON((w as? HushWindow)?.titleActions.last?.rawValue)],
                 "lightsMid": .array(NSWindow.ButtonType.traffic.compactMap(w.standardWindowButton).map {
                     JSON(Double(w.frame.height - $0.convert($0.bounds, to: nil).midY))
                 })]
            } ?? .null,
            "responder": ["class": JSON(responder.map { String(describing: type(of: $0)) }),
                          "inPage": JSON(inPage), "inAddress": JSON(subject.addressField?.currentEditor() != nil),
                          "inDialog": JSON(inClaudeDialog || subject.stage?.dialogHas(responder) == true)],
            "address": JSON(subject.addressField?.stringValue),
            "addressEditable": JSON(subject.addressField?.isEditable ?? true),
            "addressSelection": subject.addressField?.currentEditor().map { .array([JSON($0.selectedRange.location), JSON($0.selectedRange.length)]) } ?? .null,
            "nativeSheet": JSON(subject.window?.attachedSheet != nil),
            "space": JSON(subject.current?.space.id),
            "engineFront": subject.engineFront.map { JSON($0) } ?? .null,
            "appearance": JSON(Self.appearanceName),
            "guest": subject.guest.map { ["space": JSON($0.tabs.space.id), "tab": JSON($0.id)] } ?? .null,
            "tint": JSON(subject.shell.map { SpaceColor.hex($0.tint) }),
            "archiveAfter": JSON(archiveAfter),
            "spaces": .array(spaces.list.map { space in
                ["id": JSON(space.id), "loaded": JSON(spaces.isLoaded(space)),
                 "pages": JSON(spaceTabs[space.id]?.pages.count ?? 0), "sites": .array(space.sites.map(JSON.string))]
            }),
            "tabs": JSON.object(spaceTabs.mapValues(tabsState)),
            "lends": .array(agents.lends.all.values.sorted { $0.name < $1.name }.map { lend in
                ["name": JSON(lend.name), "space": JSON(lend.space), "tab": JSON(lend.tab), "page": JSON(lend.page != nil),
                 "mode": JSON(lend.mode.rawValue), "driver": JSON(lend.driver), "drive": JSON(Self.driveName(lend.drive)),
                 "doing": JSON(lend.doing), "waiting": JSON(lend.waiting)]
            }),
            "drives": .array((subject.stage?.driveViews ?? []).map { drive in
                let content = subject.window?.contentView
                let pill = drive.view.pill
                return ["lend": JSON(drive.lend), "frame": content.map { Self.frame(drive.view, in: $0) } ?? .null,
                        "title": JSON(pill.title.stringValue), "detail": JSON(pill.detail.stringValue), "edge": JSON(SpaceColor.hex(drive.view.edge)), "glowDraws": JSON(drive.view.glowDraws),
                        "glows": JSON(drive.view.look?.glows ?? false), "hint": JSON(pill.hinted), "said": JSON(pill.said),
                        "pill": content.map { Self.frame(pill, in: $0) } ?? .null,
                        "button": ["title": JSON(pill.button.title), "lit": JSON(pill.button.role == .primary), "fill": Self.colorName(pill.button.solid),
                                   "frame": content.map { Self.frame(pill.button, in: $0) } ?? .null],
                        "stop": pill.stop.isHidden ? .null : ["title": JSON(pill.stop.title), "frame": content.map { Self.frame(pill.stop, in: $0) } ?? .null]]
            }),
            "runs": .array(runs.all.map { run in
                ["name": JSON(run.name), "job": JSON(run.model.job), "state": JSON(run.model.state.rawValue), "live": JSON(run.model.live),
                 "detail": JSON(run.model.detail), "unread": JSON(run.unread), "answer": JSON(run.model.answer), "error": JSON(run.model.error),
                 "lend": JSON(run.lend), "session": JSON(run.model.session),
                 "reads": .array(run.reads.map { ["tab": JSON($0.tab), "lend": JSON($0.name), "made": JSON($0.made)] }),
                 "tasks": .array(runs.tasks(of: run.name).map { JSON($0.record.name) }), "pid": run.pid.map { JSON(Int($0)) } ?? .null,
                 "script": JSON(run.script), "replays": JSON(run.model.replays), "imported": JSON(run.imported), "steps": JSON(run.steps.count),
                 "turns": JSON(run.model.transcript.count),
                 "recordings": JSON(run.recordings.path),
                 "frames": .array(run.recording.frames.map { frame in
                     ["label": JSON(frame.label), "url": JSON(frame.url), "title": JSON(frame.title), "shot": JSON(frame.shot),
                      "broke": JSON(frame.broke), "recorded": JSON(frame.recorded)]
                 }),
                 "origin": run.origin.map { origin -> JSON in
                     ["tab": JSON(origin.tab), "space": JSON(origin.space), "title": JSON(origin.title), "site": JSON(origin.site)]
                 } ?? .null, "originOpen": JSON(subject.originOpen(run))]
            }),
            "sidebar": sidebarState(),
            "whatsNew": whatsNewState(),
            "toolbar": toolbarState(),
            "commandBar": commandBarState(),
            "answerCard": answerCardState(),
            "recording": recordingState(),
            "motion": .array(Motion.log.map { entry -> JSON in
                var json: [String: JSON] = ["view": JSON(entry.view), "kind": JSON(entry.kind), "duration": entry.duration.map { JSON($0) } ?? .null,
                                            "scale": entry.scale.map { JSON($0) } ?? .null, "reduced": JSON(entry.reduced)]
                if let offset = entry.offset { json["offset"] = JSON(offset) }
                if let count = entry.count { json["count"] = JSON(count) }
                return .object(json)
            }),
            "find": findState(),
            "permission": permissionState(),
            "extensions": extensionsState(),
            "pip": pipState(),
            "crash": crashState(),
            "hung": hungState(),
            "linkStatus": linkStatusState(),
            "asks": .array((subject.permissionPrompt?.asks ?? []).sorted { $0.ask.site < $1.ask.site }.map { page, ask -> JSON in
                ["tab": JSON(tabID(of: page)), "site": JSON(ask.site),
                 "kinds": .array(ask.kinds.map { JSON($0) })]
            }),
            "fullScreen": subject.fullScreen.map { full -> JSON in
                ["tab": JSON(full.page.flatMap(tabID(of:))),
                 "window": .array(full.calls.map { JSON($0) })]
            } ?? .null,
            "devTools": devToolsState(),
            "devBar": devBarState(),
            "screenBar": screenBarState(),
            "built": .array(builtOverlays.map { JSON($0) }),
            "webDialog": webDialogState(),
            "zap": zapState(),
            "capture": captureState(),
            "boost": boostState(),
            "savePanels": .array(PanelGate.asks.map { ask -> JSON in
                var entry: [String: JSON] = ["kind": JSON(ask.kind), "name": JSON(ask.name), "path": JSON(ask.path)]
                if let types = ask.types { entry["types"] = .array(types.map { JSON($0) }) }
                if let multiple = ask.multiple { entry["multiple"] = JSON(multiple) }
                if let folders = ask.folders { entry["folders"] = JSON(folders) }
                return .object(entry)
            }),
            "pageMenu": pageMenus.items.map { ["items": .array($0.map { JSON($0) }), "picked": JSON(pageMenus.picked)] } ?? .null,
            "nativeMenus": .array(MenuGuard.pops.map { ["entry": JSON($0.entry), "items": .array($0.items.map { JSON($0) }), "view": JSON($0.view), "window": JSON($0.window)] }),
            "toast": toast.map { Self.toastState($0, in: subject.window?.contentView) } ?? .null,
            "update": ["waiting": JSON(updater?.waiting), "state": JSON(updater?.state ?? "none"), "busy": .array(updateBusy().map { JSON($0) })],
            "emptyCard": subject.emptyCard.map { Self.emptyCardState($0, in: subject.window?.contentView) } ?? Self.hiddenEmptyCard,
            "switcher": switcherState(),
            "splitDrop": splitDropState(),
            "peek": peekState(),
            "lit": .array(((subject.window?.contentView).map { Self.fillButtons(in: $0) }?.filter { $0.lit && !$0.isHiddenOrHasHiddenAncestor }
                .map { JSON($0.image?.accessibilityDescription ?? $0.title) } ?? []) + (subject.shell?.sidebar.spaceBar.downloads.lit == true ? [JSON("Downloads")] : [])
                + (subject.shell?.sidebar.spaceBar.buttons.filter(\.lit).map { JSON($0.space.name) } ?? [])),
            "tips": .array(Self.tips(in: subject.window?.contentView, sidebar: subject.shell?.sidebar)),
            "usage": .object(usage.today.mapValues { JSON($0) }),
            "panes": panesState(),
            "clipboard": JSON(TestPasteboard.board.string(forType: .string)),
            "clipboardImage": clipboardImage(),
            "downloads": ["rows": .array(downloads.rows.map { row in
                              ["id": JSON(row.id), "name": JSON(row.name), "path": JSON(row.path), "state": JSON(row.state.rawValue),
                               "detail": JSON(row.detail), "tip": JSON(row.tip)]
                          }),
                          "opened": .array(opener.opened.map { ["path": JSON($0.path), "how": JSON($0.how)] })],
            "notifications": .array(notifier.posted.map { note in
                let about: (String, JSON) = switch note.target {
                case .task(let name): ("task", JSON(name))
                case .chat(let name): ("run", JSON(name))
                case .edit: ("edit", JSON(true))
                case .site(let number): ("site", JSON(number))
                }
                guard case .site = note.target else {
                    return [about.0: about.1, "title": JSON(note.title), "subtitle": JSON(note.subtitle), "body": JSON(note.body)]
                }
                return [about.0: about.1, "title": JSON(note.title), "subtitle": JSON(note.subtitle), "body": JSON(note.body),
                        "buttons": .array(note.buttons.map { ["index": JSON($0.index), "title": JSON($0.title)] }),
                        "sound": JSON(note.sound), "icon": JSON(note.icon != nil)]
            }),
            "sheet": Self.sheetState(subject.openDialog, in: subject.window?.contentView),
            "ask": askState(),
            "page": subject.page.map { p in
                ["url": JSON(p.url?.absoluteString), "title": JSON(p.title), "loading": JSON(p.isLoading),
                 "progress": JSON(p.loadProgress), "focused": JSON(p.hasFocus),
                 "canGoBack": JSON(p.canGoBack), "canGoForward": JSON(p.canGoForward), "zoom": JSON(p.zoom), "security": JSON(p.security.rawValue),
                 "swipeArrow": swipeArrowState(p)]
            } ?? .null,
            "pageViews": .array(subject.pageHost.map { Self.viewLines($0, responder: responder as? NSView) } ?? []),
            "popups": .array(popups.map { popup -> JSON in
                let content = popup.window.contentView
                return ["title": JSON(popup.window.title), "visible": JSON(popup.window.isVisible),
                        "responder": JSON(popup.window.firstResponder.map { String(describing: type(of: $0)) }),
                        "size": content.map { Self.json($0.bounds) } ?? .null,
                        "nativeSheet": JSON(popup.window.attachedSheet != nil), "sheet": Self.sheetState(popup.dialogs, in: content),
                        "permission": content.map { Self.promptState(popup.prompt, in: $0) } ?? .null,
                        "dialog": popup.overlay.dialog.map { dialog -> JSON in
                            ["title": JSON(dialog.title), "frame": content.map { Self.frame(dialog.hostView, in: $0) } ?? .null,
                             "focused": JSON((popup.window.firstResponder as? NSView)?.isDescendant(of: dialog.hostView) ?? false),
                             "preview": Self.previewState(dialog, in: content)]
                        } ?? .null]
            }),
            "pages": .array(engine.pages.map(pageEntry)),
            "tasks": .array(agents.all.map { task in
                let card: JSON = {
                    guard subject.claudeTask == task.record.name, let stage = subject.stage, stage.claudeWindow === task.window else { return .null }
                    let bar = stage.claudeBar
                    return [ "frame": shellFrame(stage.claudeView.pageArea),
                             "pointer": JSON(stage.claudePage?.hearsPointer ?? false),
                             "bar": ["title": JSON(bar.title.stringValue), "titleCut": JSON(bar.titleCut), "titleFrame": shellFrame(bar.title),
                                     "address": JSON(bar.address.stringValue), "said": JSON(bar.said), "hint": JSON(bar.hinted), "lit": JSON(bar.pause.role == .primary),
                                     "frame": shellFrame(bar),
                                     "needsYou": JSON(bar.info.needsYou),
                                     "button": bar.pause.isHidden ? .null : JSON(bar.pause.title),
                                     "buttonFrame": bar.pause.isHidden ? .null : shellFrame(bar.pause),
                                     "buttonFill": bar.pause.isHidden ? .null : Self.colorName(bar.pause.solid),
                                     "backFrame": bar.back.isHidden ? .null : shellFrame(bar.back),
                                     "pickerFrame": bar.picker.isHidden ? .null : shellFrame(bar.picker),
                                     "pickerTitle": bar.picker.isHidden ? .null : JSON(bar.picker.title),
                                     "message": bar.message.isHidden ? .null : JSON(bar.message.stringValue),
                                     "instruction": bar.note.isHidden ? .null : JSON(bar.note.stringValue),
                                     "askFrame": bar.frameLine.isHidden ? .null : JSON(bar.frameLine.stringValue),
                                     "done": bar.done.isHidden ? .null : shellFrame(bar.done),
                                     "doneFill": bar.done.isHidden ? .null : Self.colorName(bar.done.solid),
                                     "cancel": bar.cancel.isHidden ? .null : shellFrame(bar.cancel),
                                     "reject": bar.reject.isHidden ? .null : shellFrame(bar.reject)] ]
                }()
                return ["name": JSON(task.record.name),
                        "claims": JSON(task.window.panel.claimsOrderedIn), "key": JSON(task.window.panel.reallyKey),
                        "shownInCard": JSON(subject.claudeTask == task.record.name), "card": card,
                        "state": JSON(task.isDone ? "done" : task.paused == nil ? "running" : "paused"), "reason": JSON(task.paused),
                        "needsYou": JSON(task.ask != nil), "waiting": JSON(task.waiting),
                        "handoff": JSON(task.handoff), "approval": JSON(task.approval),
                        "pages": .array(task.window.pages.map { p in
                            ["url": JSON(p.url?.absoluteString), "title": JSON(p.title), "visibility": JSON(p.visibility),
                             "shown": JSON(p === task.window.shown),
                             "host": JSON(p.hostView.superview === task.window.pageArea ? "task"
                                          : p.hostView.superview == nil ? "none" : "card")]
                        })]
            }),
            "windows": .array(windows.map(windowState)),
            "little": littleState(),
            "littleLinks": JSON(littleLinks),
            "counts": ["pages": JSON(engine.pages.count), "browsers": JSON(engine.browsers.count)],
            "nap": control.map { ["held": JSON($0.nap.held), "holds": JSON($0.nap.holds)] } ?? .null,
            "callers": .array((control?.callers ?? []).map(callerState)),
            "unknownCallers": JSON(control?.unknownCallers ?? 0),
            "trace": Tracer.state(),
            "thumbnailAsks": JSON(engine.pages.filter(\.thumbnailAsked).count),
            "engine": ["version": JSON(engine.version)],
            "profile": ["dir": JSON(profile.dir.path), "guarded": JSON(profile.guarded), "moved": JSON(profile.moved),
                        "entitled": JSON(ProfileBox.ownEntitled)],
        ]
    }

    // A caller that ended while Hush read it has no name.
    private func callerState(_ entry: (client: Int, caller: Caller?, readMs: Double)) -> JSON {
        let driver: String? = switch entry.caller?.driver {
        case .program: "program"
        case .script: "script"
        case nil: nil
        }
        var kind: String?, path: String?
        switch entry.caller?.script {
        case .agent: kind = "agent"
        case .file(let file): (kind, path) = ("file", file)
        case .inline: kind = "inline"
        case nil: break
        }
        return ["client": JSON(entry.client), "name": JSON(entry.caller?.title), "driver": JSON(driver), "script": JSON(kind), "path": JSON(path),
                "host": JSON(entry.caller?.host?.identifier),
                "storable": JSON(entry.caller?.storable ?? false), "processes": JSON(entry.caller?.processes.count ?? 0), "readMs": JSON(entry.readMs)]
    }

    func askState() -> JSON {
        guard let asks = subject.appAsk, let shown = asks.showing, let content = subject.window?.contentView else { return .null }
        return ["title": JSON(shown.ask.title), "message": JSON(shown.ask.message),
                "text": JSON(shown.field?.stringValue), "placeholder": JSON(shown.field?.placeholderString),
                "destructive": JSON(shown.ask.destructive), "focused": JSON(asks.holdsKeyboard),
                "frame": Self.frame(asks.view.panel, in: content),
                "icon": JSON(!asks.view.panel.iconBox.isHidden),
                "iconFrame": asks.view.panel.iconBox.isHidden ? .null : Self.frame(asks.view.panel.iconBox, in: content),
                "icons": shown.icons.map { grid -> JSON in
                    ["frame": Self.frame(grid, in: content), "picked": JSON(grid.picked), "highlighted": grid.highlighted.map { JSON($0) } ?? .null,
                     "tiles": .array(grid.tiles.map { ["id": JSON($0.glyph.id), "label": JSON($0.toolTip), "image": JSON($0.drawn),
                                                       "lit": JSON($0.lit), "picked": JSON($0.picked), "frame": Self.frame($0, in: content)] })]
                } ?? .null,
                "data": (shown.ask.form as? DeleteDataForm).map { form -> JSON in
                    ["range": JSON(form.range.title), "ranges": .array(form.range.items.items.map { JSON($0.title) }),
                     "rangeFrame": Self.frame(form.range, in: content),
                     "history": JSON(form.history.state == .on), "historyFrame": Self.frame(form.history, in: content),
                     "cookies": JSON(form.cookies.state == .on), "cookiesFrame": Self.frame(form.cookies, in: content),
                     "cache": JSON(form.cache.state == .on), "cacheFrame": Self.frame(form.cache, in: content),
                     "line": JSON(form.line.stringValue), "ready": JSON(asks.view.panel.buttons.first?.isEnabled ?? false)]
                } ?? .null,
                "form": (shown.ask.form as? NewSpaceForm).map { form -> JSON in
                    ["from": JSON(form.from), "source": JSON(form.source.title), "items": .array(form.source.items.items.map { JSON($0.title) }),
                     "sourceFrame": Self.frame(form.source, in: content), "pinned": JSON(form.pinned.state == .on),
                     "pinnedEnabled": JSON(form.pinned.isEnabled), "pinnedLabel": JSON(form.pinnedLabel.stringValue),
                     "pinnedFrame": Self.frame(form.pinned, in: content), "line": JSON(form.line.stringValue),
                     "frame": Self.frame(form, in: content)]
                } ?? .null,
                "buttons": .array(asks.view.panel.buttons.map { button in
                    ["title": JSON(button.action.title), "keys": JSON(button.action.keys.joined()), "role": JSON(button.action.role.rawValue),
                     "frame": Self.frame(button, in: content)]
                })]
    }

    func swipeArrowState(_ page: HushPage) -> JSON {
        guard let arrow = driven(page).swipeArrowShown, let content = subject.window?.contentView else { return .null }
        return ["back": JSON(arrow.back), "amount": JSON(arrow.amount), "finished": JSON(arrow.finished), "alpha": JSON(arrow.alpha),
                "frame": Self.frame(arrow.view, in: content)]
    }

    func splitDropState() -> JSON {
        guard let view = subject.splitDropView, !view.isHidden, let content = subject.window?.contentView else { return .null }
        return ["frame": Self.frame(view, in: content), "tab": JSON(view.target), "side": JSON(view.after ? "after" : "before")]
    }

    func switcherState() -> JSON {
        guard let switcher = subject.switcher, let view = subject.switcherView, let content = subject.window?.contentView else { return .null }
        func name(_ pill: TabSwitcherView.Pill?, space: Bool) -> JSON {
            switch pill {
            case .space(let name, _)? where space: return JSON(name)
            case .folder(let name)? where !space: return JSON(name)
            default: return .null
            }
        }
        return ["ids": .array(switcher.ids.map { JSON($0) }), "selected": JSON(switcher.selected), "shown": JSON(!view.isHidden),
                "titles": .array(view.tiles.map { JSON($0.title) }),
                "spaces": .array(view.tiles.map { name($0.pill, space: true) }),
                "folders": .array(view.tiles.map { name($0.pill, space: false) }),
                "claude": .array(view.tiles.map { tile -> JSON in
                    if case .claude? = tile.pill { return JSON(true) }
                    return JSON(false)
                }),
                "frame": view.isHidden ? .null : Self.frame(view, in: content),
                "rows": .array(view.listedTiles.map { Self.frame($0, in: content) }),
                "thumbs": .array(view.thumbs.map { Self.frame($0, in: content) }),
                "pictures": .array(view.pictured.map { JSON($0) }),
                "hosts": .array(view.hosts.map { $0.map { JSON($0) } ?? .null })]
    }

    // Every page the card shows, in order, with its tab, frame and whether it's the focused one.
    func panesState() -> JSON {
        guard let content = subject.window?.contentView else { return .null }
        return .array(subject.shownPanes.map { pane in
            ["tab": JSON((subject.guest?.tabs ?? subject.current)?.id(of: pane)), "frame": pane.hostView.window == nil ? .null : Self.frame(pane.hostView, in: content),
             "focused": JSON(pane === subject.page)]
        })
    }

    func peekState() -> JSON {
        guard let peek = subject.linkPeek, let view = subject.linkPeekView else { return .null }
        return ["tab": JSON(peek.tab), "url": JSON(peek.page.url?.absoluteString), "title": JSON(peek.page.title),
                "loading": JSON(peek.page.isLoading), "focused": JSON(peek.page.hasFocus), "shown": JSON(!view.isHidden),
                "frame": shellFrame(view.card), "dim": shellFrame(view), "page": shellFrame(view.card.pageArea),
                "close": shellFrame(view.closeButton), "expand": shellFrame(view.expandButton)]
    }

    func pipState() -> JSON {
        guard let pip = pipMade, let content = pip.panel.contentView else { return ["shown": false, "tab": .null, "space": .null] }
        func frame(_ view: NSView) -> JSON { Self.frame(view, in: content) }
        let page = pip.page
        let owner = page.flatMap { page in spaceTabs.first { $0.value.id(of: page) != nil } }
        return ["shown": JSON(pip.panel.isVisible), "tab": JSON(page.flatMap { owner?.value.id(of: $0) }), "space": JSON(owner?.key),
                "byHush": page?.pip.map { JSON($0.byHush) } ?? .null, "playing": page?.pip.map { JSON($0.playing) } ?? .null,
                "size": page?.pip.map { .array([JSON(Double($0.size.width)), JSON(Double($0.size.height))]) } ?? .null,
                "hasVideo": JSON(page?.pip.map { $0.view.superview === content } ?? false),
                "frame": Self.json(pip.panel.frame), "floating": JSON(pip.panel.level == .floating),
                "allSpaces": JSON(pip.panel.collectionBehavior.contains(.canJoinAllSpaces)),
                "hidesOnDeactivate": JSON(pip.panel.hidesOnDeactivate), "key": JSON(pip.panel.isKeyWindow),
                "close": frame(pip.controls.close), "play": frame(pip.controls.play), "back": frame(pip.controls.back),
                "playLabel": JSON(pip.controls.play.toolTip), "skipBack": frame(pip.controls.skipBack),
                "skipForward": frame(pip.controls.skipForward), "mute": frame(pip.controls.mute), "muteLabel": JSON(pip.controls.mute.toolTip),
                "seek": frame(pip.controls.seek), "seekable": JSON(!pip.controls.seek.isHidden), "time": JSON(pip.controls.time.stringValue)]
    }

    // shown is how far the fingers moved the old list, and offset is where the list's layer shows, a full width beside it while it waits.
    func swipeState(_ sidebar: SidebarView) -> JSON {
        let offset = sidebar.swipeOffset
        guard subject.swipe != nil || subject.previewSpace != nil || subject.committing != nil || offset != nil else { return .null }
        let width = Double(sidebar.swipeWidth)
        return ["tracking": JSON(subject.swipe != nil), "target": JSON(subject.swipe.map { $0.target?.id } ?? subject.previewSpace?.id),
                "shown": subject.swipe.map { JSON(Double($0.shown)) } ?? .null, "progress": subject.swipe.map { JSON(abs(Double($0.shown)) / width) } ?? .null,
                "offset": offset.map { JSON(Double($0)) } ?? .null, "picture": JSON(sidebar.swipePictured),
                "upright": sidebar.swipeUpright.map { JSON($0) } ?? .null, "committing": JSON(subject.committing)]
    }

    func tabsState(_ tabs: SpaceTabs) -> JSON {
        let row = { (tab: Tab) -> JSON in
            ["id": JSON(tab.id), "url": JSON(tab.url), "title": JSON(tab.title), "name": JSON(tab.name), "home": JSON(tab.home), "loaded": JSON(tabs.pages[tab.id] != nil),
             "icon": JSON(tabs.icons[tab.id] != nil), "iconColor": Self.centerColor(tabs.icons[tab.id]), "iconPicked": tabs.pages[tab.id].map { JSON($0.iconPicked) } ?? .null,
             "life": JSON(tabs.pages[tab.id]?.lifecycle),
             "lent": JSON(self.agents.lends.lend(forTab: tab.id)?.mode.rawValue),
             "opener": JSON(tabs.opener(of: tab.id))]
        }
        var parents: [String: String] = [:]
        func walk(_ items: [PinnedItem], in parent: String?) {
            for case .folder(let folder) in items {
                parents[folder.id] = parent
                walk(folder.items, in: folder.id)
            }
        }
        walk(tabs.list.shelf, in: nil)
        return ["pinned": .array(tabs.list.pinned.filter { !tabs.list.isFavorite($0.id) }.map(row)), "favorites": .array(tabs.list.favorites.map(row)),
                "open": .array(tabs.list.open.map(row)), "archived": .array(tabs.list.archived.map(row)),
                "active": JSON(tabs.list.active), "splits": .array(tabs.list.splits.map { .array($0.map { JSON($0) }) }),
                "folders": .array(tabs.list.folders.map { folder in
                    ["id": JSON(folder.id), "name": JSON(folder.name), "collapsed": JSON(folder.collapsed),
                     "parent": JSON(parents[folder.id]), "items": .array(folder.items.map { JSON($0.id) })]
                })]
    }

    // Every print preview a tab holds, with tab null once its page is gone so a leak shows, and the one over the card.
    func webDialogState() -> JSON {
        guard let stage = subject.stage, let content = subject.window?.contentView else { return .null }
        let tab = { (page: HushPage?) in page.flatMap(self.tabID(of:)) }
        let shown = stage.overlay.dialog.map { dialog -> JSON in
            ["tab": JSON(tab(stage.page)), "title": JSON(dialog.title), "frame": Self.frame(dialog.hostView, in: content),
             "preview": Self.previewState(dialog, in: content)]
        } ?? .null
        return ["shown": shown,
                "held": .array(stage.webDialogs.values.map { ["tab": JSON(tab($0.page)), "title": JSON($0.dialog.title)] })]
    }

    // Hush's own print preview.
    static func previewState(_ dialog: PageWebDialog, in content: NSView?) -> JSON {
        guard let preview = dialog.hostView as? PrintPreview else { return .null }
        return ["pages": JSON(preview.pages), "count": JSON(preview.countText), "waiting": JSON(preview.waitingText), "text": JSON(preview.text), "printers": JSON(preview.printers),
                "sizes": .array(preview.pageSizes.map { .array([JSON(Double($0.width)), JSON(Double($0.height))]) }),
                "firstPage": content.map { box(preview.firstPage, of: preview, in: $0) } ?? .null,
                "pageArea": content.map { frame(preview.pdf, in: $0) } ?? .null,
                "buttons": .array(preview.buttons.map { button in
                    ["title": JSON(button.title), "enabled": JSON(button.isEnabled), "frame": content.map { Self.frame(button, in: $0) } ?? .null]
                })]
    }

    func devBarState() -> JSON {
        guard let bar = subject.shell?.devBar.made else {
            return ["shown": false, "url": .null, "frame": .null, "offTip": .null, "buttons": [:]]
        }
        return ["shown": JSON(!bar.isHidden), "url": JSON(bar.isHidden ? nil : bar.label.stringValue), "frame": shellFrame(bar),
                "offTip": JSON(bar.off.toolTip),
                "buttons": ["inspect": shellFrame(bar.inspect), "console": shellFrame(bar.console), "network": shellFrame(bar.network),
                            "capture": shellFrame(bar.capture), "screen": shellFrame(bar.screen), "off": shellFrame(bar.off)]]
    }

    func screenBarState() -> JSON {
        guard let bar = subject.page?.screenChrome as? ScreenBar, bar.window != nil else { return .null }
        func field(_ view: NSTextField) -> JSON { ["frame": view.isHidden ? .null : shellFrame(view), "text": JSON(view.stringValue)] }
        func handle(_ view: ScreenHandle) -> JSON { view.isHidden ? .null : shellFrame(view) }
        return ["frame": shellFrame(bar.strip), "width": field(bar.width), "height": field(bar.height),
                "list": ["frame": shellFrame(bar.list), "title": JSON(bar.list.title)],
                "fit": ["frame": bar.fit.isHidden ? .null : shellFrame(bar.fit), "title": JSON(bar.fit.title)],
                "rotate": bar.rotate.isHidden ? .null : shellFrame(bar.rotate),
                "agent": ["frame": bar.agent.isHidden ? .null : shellFrame(bar.agent), "on": JSON(bar.agent.state == .on)],
                "done": bar.done.isHidden ? .null : shellFrame(bar.done),
                "items": .array(bar.listTitles.map { JSON($0) }),
                "handles": ["right": handle(bar.right), "bottom": handle(bar.bottom), "corner": handle(bar.corner)]]
    }

    func devToolsState() -> JSON {
        guard subject.stage != nil, let content = subject.window?.contentView else { return .null }
        // Web Inspector opens nothing in a test instance, so its asks list here with the panel each page asked for, and tab null once the page is gone.
        let asked = InspectorAsks.open.map { ask -> JSON in
            let tab = ask.page.flatMap(tabID(of:))
            return ["tab": JSON(tab), "page": JSON(ask.id), "panel": JSON(ask.panel)]
        }
        return ["page": subject.pageHost.map { Self.frame($0, in: content) } ?? .null, "open": .array(asked)]
    }

    // Frames are in window content points from the top left, the same frame debug.click and debug.capture use.
    func sidebarState() -> JSON {
        guard let shell = subject.shell, let content = subject.window?.contentView else { return .null }
        let sidebar = shell.sidebar
        func lit(_ view: NSView, pressed: Bool = false) -> [String] {
            view.subviews.flatMap { sub -> [String] in
                if let row = sub as? TabRowView { return (pressed ? row.pressed : row.hovering) ? [row.title] : [] }
                if let tile = sub as? FavoriteTile { return (pressed ? tile.pressed : tile.hovering) ? [tile.title] : [] }
                return lit(sub, pressed: pressed)
            }
        }
        let list = sidebar.list
        let rows = (subject.listShown?.order ?? []).compactMap { tab -> JSON? in
            guard let row = list.rows[tab.id] else {
                // A row far from view has no view, so it shows only what the layout and model say.
                guard let laid = list.layout.rows[tab.id] else { return nil }
                return ["id": JSON(tab.id), "frame": Self.frame(laid, of: list, in: content), "title": JSON(list.title(of: tab.id)),
                        "active": JSON(tab.id == subject.listShown?.active), "view": false]
            }
            return ["id": JSON(tab.id), "view": true, "glides": JSON(row.layer?.animation(forKey: "hush.glide") != nil), "frame": shellFrame(row), "title": JSON(row.title), "fades": JSON(row.titleFades), "titleShown": JSON(row.titleShows), "tip": JSON(row.toolTip),
                    "lift": JSON(row.lift.map(SpaceColor.hex)), "slash": JSON(row.slashShows), "slashFrame": row.slashMark.map { shellFrame($0) } ?? .null, "home": row.home.map { shellFrame($0) } ?? .null,
                    "renaming": JSON(row.renaming), "ring": JSON(row.titleRings), "close": shellFrame(row.closeButton),
                    "closeShown": JSON(!row.closeButton.isHidden), "closeSymbol": JSON(row.button.symbol), "closeTip": JSON(row.closeButton.toolTip),
                    "lent": JSON(row.lentBadge.isHidden ? nil : row.lentBadge.image?.accessibilityDescription),
                    "lentTip": JSON(row.lentBadge.toolTip), "label": JSON(row.accessibilityLabel()), "picked": JSON(row.picked), "active": JSON(row.selected), "raised": JSON(row.raised),
                    "audio": JSON(row.audio?.rawValue), "audioButton": row.audioButton.isHidden ? .null : shellFrame(row.audioButton),
                    "doing": JSON(row.doingShown)]
        }
        var viewport = sidebar.list.convert(sidebar.list.visibleRect, to: content)
        if !content.isFlipped { viewport.origin.y = content.bounds.height - viewport.maxY }
        // A folder's color reads as its palette name, or as its hex when the palette has no such color.
        func paletteName(_ color: NSColor?) -> JSON {
            guard let color else { return .null }
            let hex = SpaceColor.hex(color)
            return JSON(SpaceColor.palette.first { $0.hex == hex }?.name ?? hex)
        }
        let folders = (subject.current?.list.shelfLines() ?? []).compactMap { line -> JSON? in
            guard case .folder(let name, let collapsed) = line.kind else { return nil }
            guard let row = list.folderRows[line.id] else {
                guard let laid = list.layout.rows[line.id] else { return nil }
                return ["id": JSON(line.id), "frame": Self.frame(laid, of: list, in: content), "title": JSON(name), "depth": JSON(Double(line.depth)),
                        "open": JSON(!collapsed), "view": false]
            }
            return ["id": JSON(line.id), "frame": shellFrame(row), "view": true, "color": paletteName(row.folderTint), "icon": JSON(row.folderIcon), "nameFrame": Self.frame(row.titleRect, of: row, in: content), "title": JSON(row.title), "depth": JSON(Double(line.depth)),
                    "open": JSON(!collapsed), "renaming": JSON(row.renaming), "ring": JSON(row.titleRings), "target": JSON(row.target),
                    "chevron": JSON(row.chevronOpen.map { $0 ? "down" : "right" }), "chevronFrame": row.chevronView.map { shellFrame($0) } ?? .null]
        }
        // Every open top folder's card from the layout, with whether it has a view, since one far from view has none.
        let cards = list.layout.cards.sorted { $0.value.minY < $1.value.minY }.map { id, laid -> JSON in
            ["folder": JSON(id), "frame": Self.frame(laid, of: list, in: content), "view": JSON(list.cards[id] != nil),
             "color": paletteName(list.cards[id]?.tint),
             "viewFrame": list.cards[id].map { shellFrame($0) } ?? .null]
        }
        let peekFill = shell.sidebarPeeking ? sidebar.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)).map(SpaceColor.hex) : nil
        return ["visible": JSON(shell.sidebarShown), "peek": JSON(shell.sidebarPeeking), "peekFill": JSON(peekFill), "sliding": JSON(Motion.sliding(sidebar)), "dock": shell.sidebarDocking.map { JSON($0) } ?? .null, "frame": shellFrame(sidebar), "card": shellFrame(shell.card),
                "folders": .array(folders), "cards": .array(cards), "cardViews": JSON(list.cards.count), "laidOut": JSON(Double(sidebar.list.layout.order.count)),
                "realized": JSON(Double(sidebar.list.rows.count + sidebar.list.folderRows.count)), "selection": .array(sidebar.list.selection.map { JSON($0) }),
                "favorites": .array(subject.favoriteTiles.compactMap { tab -> JSON? in
                    guard let tile = sidebar.list.tiles[tab.id] else { return nil }
                    return ["id": JSON(tab.id), "home": JSON(tab.home.id), "frame": shellFrame(tile), "title": JSON(tile.title), "active": JSON(tile.selected), "raised": JSON(tile.raised),
                            "icon": JSON(tile.hasIcon),
                            "lent": JSON(tile.lentBadge.isHidden ? nil : tile.lentBadge.image?.accessibilityDescription),
                            "lentTip": JSON(tile.lentBadge.toolTip),
                            "audio": JSON(tile.audio?.rawValue), "audioButton": tile.audioButton.isHidden ? .null : shellFrame(tile.audioButton)]
                }),
                "favoriteSlot": sidebar.list.slotTile.isHidden ? .null : shellFrame(sidebar.list.slotTile),
                "band": sidebar.list.band.isHidden ? .null : ["frame": shellFrame(sidebar.list.band), "covering": JSON(sidebar.list.band.covering)],
                "width": JSON(Double(shell.sidebarSize)), "edge": shell.edge.isHidden ? .null : shellFrame(shell.edge),
                "rows": .array(rows), "viewport": Self.json(viewport), "pictures": JSON(sidebar.listClip.layer?.sublayers?.filter { $0.name == "hush.page" }.count ?? 0),
                "swipe": swipeState(sidebar), "newTab": shellFrame(sidebar.list.newTab), "hovering": .array(lit(sidebar.list).map { JSON($0) }),
                "pressed": .array(lit(sidebar.list, pressed: true).map { JSON($0) }),
                "fade": Self.fade(top: sidebar.topFade, bottom: sidebar.bottomFade), "fadeTop": shellFrame(sidebar.topFade),
                "scroller": ["top": JSON(Double(sidebar.scrollerTop)), "overFades": JSON(sidebar.scrollerOverFades)],
                "spaceTitle": sidebar.list.spaceTitle.isHidden ? .null : ["text": JSON(sidebar.list.spaceTitle.stringValue), "frame": shellFrame(sidebar.list.spaceTitle)],
                "clear": sidebar.list.clear.isHidden ? .null : shellFrame(sidebar.list.clear),
                "leaving": JSON(sidebar.list.leaving.count),
                "privateLabel": sidebar.privateLabelView.map { shellFrame($0) } ?? .null,
                "downloadsButton": ["frame": shellFrame(sidebar.spaceBar.downloads), "tip": JSON(sidebar.spaceBar.downloads.toolTip),
                                    "alpha": JSON(Double(sidebar.spaceBar.downloads.strength)),
                                    "ring": sidebar.spaceBar.downloads.ring.map { JSON($0) } ?? .null],
                "downloadsPanel": downloadsPanelState(sidebar.downloadsPanel, frame: shellFrame),
                "claude": sidebar.claudeRows.isHidden ? .null : ["frame": shellFrame(sidebar.claudeRows),
                    "rows": .array(sidebar.claudeRows.items.compactMap { item in
                        sidebar.claudeRows.rows[item.task].map { row in
                            ["task": JSON(item.task), "title": JSON(item.title), "needsYou": JSON(item.needsYou),
                             "shown": JSON(item.shown), "working": JSON(item.working), "doing": JSON(row.doingShown), "mark": JSON(row.detailShown),
                             "tip": JSON(row.toolTip), "label": JSON(row.accessibilityLabel()),
                             "close": row.closeButton.superview == nil || row.closeButton.isHidden ? .null : shellFrame(row.closeButton),
                             "spins": JSON(sidebar.claudeRows.spinners[item.task].map { !$0.isHidden && $0.spins } ?? false), "frame": shellFrame(row)]
                        }
                    })],
                "spaces": .array(sidebar.spaceBar.buttons.map { ["id": JSON($0.space.id), "name": JSON($0.space.name), "tip": JSON($0.toolTip), "color": JSON($0.space.colorName), "mark": JSON($0.markHex),
                                                                 "icon": JSON($0.space.icon), "glyph": JSON($0.glyphName), "alpha": JSON(Double($0.strength)), "frame": shellFrame($0), "drop": JSON($0.dropTarget),
                                                                 "plate": $0.plate.map { JSON(Double($0)) } ?? .null] }),
                "media": sidebar.mediaBar.media.map { media -> JSON in
                    let bar = sidebar.mediaBar
                    return ["tab": JSON(media.tab), "space": JSON(media.space), "title": JSON(media.title), "playing": JSON(media.playing),
                            "frame": shellFrame(bar), "hovering": JSON(bar.hovered), "play": shellFrame(bar.play), "playLabel": JSON(bar.play.toolTip),
                            "previous": bar.previous.isHidden ? .null : shellFrame(bar.previous),
                            "next": bar.next.isHidden ? .null : shellFrame(bar.next)]
                } ?? .null]
    }

    func whatsNewState() -> JSON {
        guard let card = subject.shell?.sidebar.whatsNew.made, let content = subject.window?.contentView else { return .null }
        return ["shown": JSON(!card.isHidden), "headlines": .array(card.headlines.map { JSON($0) }), "more": JSON(Double(card.rest)),
                "frame": Self.frame(card, in: content), "seeAll": Self.frame(card.seeAll, in: content),
                "close": Self.frame(card.close, in: content), "closeTip": JSON(card.close.toolTip)]
    }

    func toolbarState() -> JSON {
        guard let bar = subject.shell?.toolbar, let content = subject.window?.contentView else { return .null }
        return ["shown": JSON(!bar.isHidden), "frame": shellFrame(bar),
                "toggle": ["frame": shellFrame(bar.toggle), "label": JSON(bar.toggle.toolTip)],
                "back": ["frame": shellFrame(bar.back), "enabled": JSON(bar.back.isEnabled)],
                "forward": ["frame": shellFrame(bar.forward), "enabled": JSON(bar.forward.isEnabled)],
                "reload": ["frame": shellFrame(bar.reload), "label": JSON(bar.reload.toolTip)],
                "ask": ["frame": shellFrame(bar.ask), "label": JSON(bar.ask.toolTip), "spins": JSON(bar.askIcon.spins),
                        "dot": bar.askWaiting ? "orange" : .null],
                "title": ["text": JSON(bar.titleShown), "frame": bar.title.isHidden ? .null : shellFrame(bar.title)],
                "load": ["shown": JSON(!bar.loadGlow.isHidden && bar.loadGlow.alphaValue > 0),
                         "progress": JSON(bar.loadGlow.progress), "edge": JSON(bar.loadGlow.edge),
                         "frame": Self.frame(bar.loadGlow.lit, of: bar.loadGlow, in: content)],
                "zoom": ["shown": JSON(!bar.zoomBadge.isHidden), "text": JSON(bar.zoomBadge.title), "frame": shellFrame(bar.zoomBadge)],
                "store": ["shown": JSON(!bar.store.isHidden), "title": JSON(bar.store.title), "enabled": JSON(bar.store.isEnabled),
                          "label": JSON(bar.store.toolTip), "compact": JSON(bar.store.imagePosition == .imageOnly),
                          "frame": shellFrame(bar.store)],
                "pill": shellFrame(bar.pill), "pillShown": JSON(bar.pillShown), "field": shellFrame(bar.field),
                "insecure": ["shown": JSON(!bar.insecure.isHidden), "text": JSON(bar.insecure.text), "label": JSON(bar.insecure.toolTip),
                             "compact": JSON(bar.insecure.compact),
                             "frame": shellFrame(bar.insecure)]]
    }

    func commandBarState() -> JSON {
        guard let bar = subject.commandBar, let content = subject.window?.contentView else { return .null }
        func frame(_ view: NSView) -> JSON {
            var rect = view.convert(view.bounds, to: content)
            if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
            return Self.json(rect)
        }
        let editing = (subject.window?.firstResponder as? NSText).map { $0.delegate === bar.field } ?? false
        let selection: JSON = bar.field.currentEditor().map { .array([JSON($0.selectedRange.location), JSON($0.selectedRange.length)]) } ?? .null
        return ["shown": JSON(!bar.isHidden), "text": JSON(bar.field.stringValue), "inField": JSON(editing),
                "typed": JSON(bar.typed), "fill": JSON(bar.fill), "answered": bar.answered.map { JSON($0) } ?? .null, "selection": selection, "placeholder": JSON(bar.field.placeholderString),
                "selected": JSON(bar.selected), "panel": frame(bar.panel),
                "tiles": .array(bar.tileViews.map { view in
                    ["id": JSON(view.id), "title": JSON(view.title), "frame": frame(view), "selected": JSON(view.picked)]
                }), "frost": Self.frostState(bar.panel),
                "site": bar.site.map { ["name": JSON($0.name), "keyword": JSON($0.keyword)] } ?? .null,
                "pill": bar.pill.isHidden ? .null : frame(bar.pill), "field": frame(bar.field),
                "footer": bar.footer.isHidden ? .null : ["frame": frame(bar.footer), "actions": frame(bar.footer.actions),
                                                         "primary": bar.footer.primary.isHidden ? .null : JSON(bar.footer.primary.title),
                                                         "hovered": .array([bar.footer.primary, bar.footer.actions].filter(\.hovered).map { JSON($0.title) })],
                "actions": bar.actionPanel.isHidden ? .null : ["title": JSON(bar.actionPanel.title), "selected": JSON(bar.actionPanel.selected),
                                                               "panel": frame(bar.actionPanel), "frost": Self.frostState(bar.actionPanel.box),
                                                               "rows": .array(bar.actionPanel.rowViews.map { view in
                                                                   ["title": JSON(view.action.title), "shortcut": JSON(view.action.shortcut),
                                                                    "blocked": view.action.blocked.map { JSON($0) } ?? .null, "frame": frame(view),
                                                                    "fill": JSON(view.fill?.rawValue), "fillColor": Self.fillHex(view.layer)]
                                                               })],
                "rows": .array(bar.rowViews.map { view in
                    let target: JSON = switch view.row.action {
                    case .open(let url): ["url": JSON(url)]
                    case .tab(let space, let id): ["space": JSON(space), "tab": JSON(id)]
                    case .command(let id): ["command": JSON(id)]
                    case .site(let keyword): ["site": JSON(keyword)]
                    case .ask(let job): ["ask": JSON(job)]
                    case .script(let id): ["script": JSON(id)]
                    }
                    return ["kind": JSON(view.row.kind.rawValue), "title": JSON(view.row.title), "detail": JSON(view.row.detail),
                            "host": JSON(view.row.host), "shown": JSON(view.shown),
                            "target": target, "icon": JSON(view.favicon == nil ? "symbol" : "favicon"), "symbol": JSON(view.symbol), "frame": frame(view),
                            "fill": JSON(view.fill?.rawValue), "fillColor": Self.fillHex(view.backLayer),
                            "deletable": JSON(view.row.deletable), "remove": view.remove.isHidden ? .null : frame(view.remove),
                            "removeTip": JSON(view.remove.toolTip),
                            "key": view.row.key.map { JSON($0) } ?? .null, "keyFrame": view.keyCap.map { frame($0) } ?? .null]
                })]
    }

    static func frostState(_ panel: CommandPanel) -> JSON {
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let wash = panel.wash.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }
        return ["shown": JSON(!panel.frost.isHiddenOrHasHiddenAncestor && panel.window != nil),
                "material": JSON(panel.frost.material == .popover ? "popover" : String(panel.frost.material.rawValue)),
                "blending": JSON(panel.frost.blendingMode == .withinWindow ? "withinWindow" : "behindWindow"),
                "tint": panel.spaceTint.map { JSON(SpaceColor.hex($0)) } ?? .null,
                "wash": wash.map { JSON(SpaceColor.hex($0)) } ?? .null,
                "washAlpha": wash.map { JSON(Double($0.alphaComponent)) } ?? .null, "solid": JSON(solid)]
    }

    static func fillHex(_ layer: CALayer?) -> JSON {
        guard let color = layer?.backgroundColor.flatMap({ NSColor(cgColor: $0) }), color.alphaComponent > 0 else { return .null }
        return JSON(SpaceColor.hex(color))
    }

    // colorNameComponent raises for a color outside a catalog, so those read as null.
    static func colorName(_ color: NSColor?) -> JSON {
        guard let color, color.type == .catalog else { return .null }
        return JSON(color.colorNameComponent)
    }

    func recordingState() -> JSON {
        guard let view = subject.recordingView, !view.isHidden, let content = subject.window?.contentView,
              view.frames.indices.contains(view.index) else { return .null }
        let frame = view.frames[view.index]
        func button(_ button: NSButton) -> JSON {
            ["frame": Self.frame(button, in: content), "enabled": JSON(button.isEnabled), "tip": JSON(button.toolTip)]
        }
        func picture(_ picture: FramePicture) -> JSON {
            guard !picture.isHidden else { return .null }
            return ["caption": picture.caption.isHidden ? .null : JSON(picture.caption.stringValue),
                    "size": picture.pixels.map { ["w": JSON(Double($0.width)), "h": JSON(Double($0.height))] } ?? .null,
                    "none": JSON(!picture.none.isHidden), "frame": Self.frame(picture.image, in: content)]
        }
        return ["run": JSON(view.run), "index": JSON(view.index), "count": JSON(view.frames.count), "step": JSON(view.count.stringValue),
                "label": JSON(view.label.stringValue), "page": JSON(view.page.stringValue), "title": JSON(frame.title),
                "url": JSON(frame.url), "broke": view.error.isHidden ? .null : JSON(view.error.stringValue),
                "picture": picture(view.picture), "recorded": picture(view.recorded), "frame": Self.frame(view, in: content),
                "panel": Self.frame(view.panel, in: content), "dots": view.dots.isHidden ? .null : ["count": JSON(view.dots.count), "index": JSON(view.dots.index)],
                "previous": button(view.previous), "next": button(view.next),
                "close": button(view.close), "focused": JSON(subject.window?.firstResponder === view.panel)]
    }

    func needsYouState(_ card: AnswerCard, frame: (NSView) -> JSON) -> JSON {
        let view = card.needsYouCard
        func button(_ button: DialogButton) -> JSON { button.isHidden ? .null : frame(button) }
        return ["kind": JSON(view.need?.kind.rawValue), "title": JSON(view.title), "text": JSON(view.need?.text),
                "instruction": view.showsInstruction ? JSON(view.instructionText) : .null,
                "frame": frame(view), "showPage": view.showPage.isHidden ? .null : frame(view.showPage),
                "done": button(view.done), "cancel": button(view.cancel), "reject": button(view.reject)]
    }

    func answerCardState() -> JSON {
        guard let card = subject.answerCard, let content = subject.window?.contentView else {
            // The panel is built at its first open, so a closed one answers what a built, closed one would.
            return ["shown": false, "open": false, "run": .null, "frame": .null, "tab": .null, "loose": JSON(subject.looseChat),
                    "title": .null, "titleButton": .null, "empty": .null, "chats": .object(runs.chats.mapValues { JSON($0) }),
                    "newChat": .null, "historyMenu": .null,
                    "chips": [], "add": .null, "composer": .null, "send": .null,
                    "status": "", "needsYou": .null, "turns": [], "ask": .null,
                    "live": .null, "rendered": "", "canSend": false, "placeholder": .null, "text": "", "inField": false, "panel": .null,
                    "field": .null, "scroll": .null, "jump": .null, "fade": ["top": 0, "bottom": 0], "scrollerOverFades": false,
                    "model": .null, "links": [], "cells": [], "boxes": [], "originNote": .null, "frost": .null, "fadeColor": .null]
        }
        // The thread's boxes are in the text view, so they move into the window's own frame the way a link's does.
        func words(_ rect: NSRect) -> JSON {
            var rect = card.text.convert(rect, to: content)
            if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
            return Self.json(rect)
        }
        let thread = card.thread()
        let editing = (subject.window?.firstResponder as? NSText).map { $0.delegate === card.field } ?? false
        let header = card.header
        func button(_ view: NSView) -> JSON { view.isHidden ? .null : shellFrame(view) }
        let tab = card.emptyTab ?? card.run.flatMap { runs.run($0)?.origin?.tab }
        let composed = !card.composer.isHidden
        let note: JSON = card.originNote.shown.map { shown in
            ["kind": JSON(shown.kind), "text": JSON(shown.text), "button": shown.button.map { title in
                ["title": JSON(title), "frame": shellFrame(card.originNote.button)]
            } ?? .null]
        } ?? .null
        // The dropdown can cover the empty state, so it still reports the chat under it.
        let emptyShown = !card.emptyView.isHidden
        return ["shown": JSON(!card.isHidden), "open": JSON(subject.shell?.panelShown == true), "dock": (subject.shell?.panelDocking).map { JSON($0) } ?? .null, "run": JSON(card.run), "frame": shellFrame(card),
                "tab": JSON(tab), "loose": JSON(subject.looseChat),
                "title": JSON(header.titleButton.text),
                "titleButton": ["frame": shellFrame(header.titleButton), "text": JSON(header.titleButton.text),
                                "textFrame": Self.box(header.titleButton.textFrame, of: header.titleButton, in: content),
                                "dot": header.titleButton.waiting > 0 ? JSON("orange") : .null],
                "empty": emptyShown ? [
                    "heading": JSON(card.emptyView.heading.stringValue),
                    "headingFrame": shellFrame(card.emptyView.heading),
                    "line": card.emptyView.line.isHidden ? .null : JSON(card.emptyView.line.stringValue),
                    "lineFrame": card.emptyView.line.isHidden ? .null : shellFrame(card.emptyView.line)
                ] : .null,
                "chats": .object(runs.chats.mapValues { JSON($0) }), "newChat": button(header.newChat), "originNote": note,
                "historyMenu": Self.historyState(card.history, in: content, focused: (subject.window?.firstResponder as? NSText).map {
                    $0.delegate === card.history.search
                } ?? false),
                "chips": .array(card.chipRow.isHiddenOrHasHiddenAncestor ? [] : card.chipRow.views.map { chip in
                    ["tab": JSON(chip.chip.tab), "title": JSON(chip.chip.title), "frame": shellFrame(chip), "removable": JSON(chip.chip.removable),
                     "titleShown": JSON(chip.titleShown), "fades": JSON(chip.title.fades), "tip": JSON(chip.toolTip),
                     "icon": JSON(chip.chip.icon != nil), "hovering": JSON(chip.hovering), "close": button(chip.close)]
                }),
                "add": composed ? shellFrame(card.add) : .null, "composer": composed ? shellFrame(card.composer) : .null,
                "send": ["frame": composed ? shellFrame(card.send) : .null, "stop": JSON(card.send.stopping),
                         "enabled": JSON(card.send.armed)],
                "status": JSON(header.state), "needsYou": card.needsYouCard.isHidden ? .null : needsYouState(card, frame: shellFrame),
                "close": button(header.close),
                "turns": .array(card.transcript.enumerated().map { index, turn in
                    let shape = thread.indices.contains(index) ? thread[index] : AnswerCard.TurnShape()
                    return ["question": JSON(turn.question), "state": JSON(turn.state.rawValue), "answer": JSON(turn.answer),
                            "error": JSON(turn.error), "steps": .array(turn.steps.map { JSON($0) }),
                            "draft": JSON(turn.draft), "frame": words(shape.frame), "lastLine": shape.lastLine.map(words) ?? .null,
                            "work": ["text": JSON(shape.work.text), "frame": words(shape.work.frame), "open": JSON(shape.work.open),
                                     "spins": JSON(turn.state == .running && !card.workIcon.isHidden && card.workIcon.spins),
                                     "page": shape.work.page.map(words) ?? .null],
                            "sources": .array(shape.sources.map { ["host": JSON($0.host), "frame": words($0.frame)] }),
                            "actions": shape.actions.map { actions in
                                ["shown": JSON(shape.actionsShown), "frame": words(actions.frame),
                                 "copy": actions.copy.map(words) ?? .null, "retry": actions.retry.map(words) ?? .null,
                                 "label": JSON(actions.label), "copied": JSON(actions.copied)]
                            } ?? .null,
                            "failure": shape.failure.map { ["plain": JSON($0.plain), "hint": JSON($0.hint), "detailsOpen": JSON($0.detailsOpen),
                                                           "details": words($0.details),
                                                           "retry": $0.retry.map(words) ?? .null] } ?? .null]
                }),
                "ask": card.ask.isHidden ? .null : ["title": JSON(card.ask.title.stringValue), "lines": .array(card.ask.lineTexts.map { JSON($0) }),
                                                    "buttons": [JSON(card.ask.deny.title), JSON(card.ask.allow.title)],
                                                    "roles": [JSON(card.ask.deny.role.rawValue), JSON(card.ask.allow.role.rawValue)],
                                                    "frame": shellFrame(card.ask), "allow": shellFrame(card.ask.allow), "deny": shellFrame(card.ask.deny)],
                "live": JSON(card.live), "rendered": JSON(card.text.string), "edits": JSON(card.text.rows.edits), "canSend": JSON(card.canSend), "placeholder": card.field.isHidden ? .null : JSON(card.field.placeholderString),
                "text": JSON(card.field.stringValue), "inField": JSON(editing), "panel": shellFrame(card.panel), "frost": Self.frostState(card.panel), "field": card.field.isHidden ? .null : shellFrame(card.field),
                "scroll": ["frame": shellFrame(card.scroll), "top": JSON(Double(card.scroll.documentVisibleRect.minY)),
                           "height": JSON(Double(card.text.frame.height)), "atEnd": JSON(card.atEnd),
                           "following": JSON(card.following), "jumping": JSON(card.jumping)],
                "jump": card.jumpShown ? shellFrame(card.jump) : .null, "fade": Self.fade(top: card.topFade, bottom: card.bottomFade), "fadeColor": JSON(SpaceColor.hex(card.topFade.color())),
                "scrollerOverFades": JSON(card.scrollerOverFades),
                "model": card.modelMenu.isHidden ? .null : ["title": JSON(card.modelMenu.title),
                                                         "effort": card.effort.map { JSON($0) } ?? .null,
                                                         "items": .array(card.modelMenu.items.items.map { JSON($0.isSeparatorItem ? "" : $0.title) }),
                                                         "efforts": .array((card.modelMenu.items.item(withTitle: "Effort")?.submenu?.items ?? [])
                                                             .map { JSON($0.title) }),
                                                         "frame": shellFrame(card.modelMenu)],
                "links": .array(card.links().map { link in
                    var rect = card.text.convert(link.frame, to: content)
                    if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
                    return ["url": JSON(link.url.absoluteString), "frame": Self.json(rect)]
                }),
                "cells": .array(card.cells().map { cell in
                    var rect = card.text.convert(cell.frame, to: content)
                    if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
                    return ["row": JSON(cell.row), "column": JSON(cell.column), "frame": Self.json(rect),
                            "lines": .array(cell.lines.map { JSON($0) })]
                }),
                "boxes": .array(card.boxes().map { box in
                    var rect = card.text.convert(box.frame, to: content)
                    if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
                    var entry: [String: JSON] = ["kind": JSON(box.kind), "frame": Self.json(rect)]
                    if let bar = card.codeBars.first(where: { $0.range == box.range }) {
                        entry["language"] = JSON(bar.language)
                        entry["copy"] = shellFrame(bar.copy)
                        entry["copyTitle"] = JSON(bar.copy.title)
                    }
                    return .object(entry)
                })]
    }

    static func historyState(_ menu: HistoryMenu, in content: NSView, focused: Bool) -> JSON {
        guard !menu.isHidden else { return .null }
        return ["frame": frame(menu, in: content),
                "search": ["text": JSON(menu.search.stringValue), "frame": frame(menu.search, in: content), "focused": JSON(focused)],
                "groups": .array(menu.groups.map { group in
                    ["title": JSON(group.title), "rows": .array(group.items.compactMap { item -> JSON? in
                        guard let row = menu.list.rows[item.name], !row.isHidden else { return nil }
                        return ["name": JSON(item.name), "title": JSON(row.title), "mark": item.mark.map { JSON($0.rawValue) } ?? .null,
                                "spins": JSON(row.spins), "frame": frame(row, in: content), "selected": JSON(row.selected),
                                "hovering": JSON(row.hovering), "more": row.more.isHidden ? .null : frame(row.more, in: content),
                                "needsYou": JSON(row.needsYou)]
                    })]
                }),
                "empty": menu.emptyShown ? JSON("No chats match") : .null,
                "clear": menu.clear.isHidden ? .null : frame(menu.clear, in: content)]
    }

    func permissionState() -> JSON {
        guard let prompt = subject.permissionPrompt, let content = subject.window?.contentView else { return .null }
        return Self.promptState(prompt, in: content)
    }

    static func promptState(_ prompt: PermissionPrompt, in content: NSView) -> JSON {
        guard !prompt.isHidden else { return .null }
        let claude = prompt.claudeAsk != nil
        guard claude || prompt.shown != nil else { return .null }
        func frame(_ view: NSView) -> JSON { Self.frame(view, in: content) }
        return ["site": claude ? .null : JSON(prompt.shown?.site), "claude": JSON(claude), "title": JSON(prompt.title.stringValue),
                "lines": .array(prompt.lineTexts.map { JSON($0) }), "limits": .array((prompt.shown?.limits ?? []).map { JSON($0) }),
                "under": prompt.shown?.under.map { ["x": JSON(Double($0.minX)), "y": JSON(Double($0.minY)), "w": JSON(Double($0.width)), "h": JSON(Double($0.height))] as JSON } ?? .null,
                "buttons": [JSON(prompt.deny.title), JSON(prompt.allow.title)],
                "roles": [JSON(prompt.deny.role.rawValue), JSON(prompt.allow.role.rawValue)],
                "everywhere": claude || prompt.shown?.everywhere == nil ? .null
                    : ["on": JSON(prompt.everywhere.state == .on), "frame": frame(prompt.everywhere)],
                "frame": frame(prompt), "allow": frame(prompt.allow), "deny": frame(prompt.deny), "close": frame(prompt.close)]
    }

    func extensionsState() -> JSON {
        guard let bar = subject.shell?.toolbar.extensionBar, let content = subject.window?.contentView else { return .null }
        let popup = subject.extensionPopups?.shown.map { view -> JSON in
            ["id": JSON(view.popup.id), "url": JSON(view.popup.url), "title": JSON(view.popup.title),
             "size": ["w": JSON(Double(view.popup.size.width)), "h": JSON(Double(view.popup.size.height))],
             "frame": Self.frame(view, in: content), "focused": JSON(subject.extensionPopups?.holdsFocus(view) ?? false)]
        } ?? .null
        return ["bar": bar.isHidden ? .null : Self.frame(bar, in: content),
                "actions": .array(bar.actions.map { action in
                    let button = bar.shown.contains(action.id) ? bar.buttons[action.id] : nil
                    return ["id": JSON(action.id), "name": JSON(action.name), "tooltip": JSON(action.tooltip),
                            "pinned": action.pinned.map { JSON($0) } ?? .null, "enabled": JSON(action.enabled),
                            "icon": JSON(action.icon != nil), "badge": action.badge.map { JSON($0) } ?? .null, "shown": JSON(button != nil),
                            "lit": JSON(button?.lit ?? false), "frame": button.map { Self.frame($0, in: content) } ?? .null]
                }),
                "more": bar.more.isHidden || bar.isHidden ? .null : Self.frame(bar.more, in: content),
                "offHere": .array((subject.shownBrowser?.offHere ?? []).map { JSON($0.id) }),
                "list": subject.extensionListLater?.made.flatMap { $0.shown ? $0 : nil }.map { list in
                    ["frame": Self.frame(list, in: content),
                     "rows": .array(list.rows.map { row in
                         ["id": JSON(row.id), "name": JSON(row.label.stringValue), "note": JSON(row.note.stringValue),
                          "pinned": JSON(row.toggle.state == .on), "enabled": JSON(row.enabled),
                          "frame": Self.frame(row, in: content), "switch": Self.frame(row.toggle, in: content)]
                     }),
                     "off": .array(list.offRows.map { row in
                         ["id": JSON(row.id), "name": JSON(row.label.stringValue), "frame": Self.frame(row, in: content),
                          "turnOn": row.turnedOn ? .null : Self.frame(row.button, in: content), "line": JSON(row.turnedOn ? row.line.stringValue : "")]
                     }),
                     "header": list.header.isHidden ? .null : Self.frame(list.header, in: content),
                     "manage": Self.frame(list.manage, in: content), "store": list.store.isHidden ? .null : Self.frame(list.store, in: content)] as JSON
                } ?? .null,
                "popup": popup,
                "note": subject.extensionNoteLater?.made.flatMap { $0.isHidden ? nil : $0 }
                    .map { ["text": JSON($0.text), "frame": Self.frame($0, in: content), "arrow": Self.frame($0.arrow, in: content)] as JSON } ?? .null]
    }

    func crashState() -> JSON {
        guard let cover = subject.stage?.cover.made, !cover.isHidden, let content = subject.window?.contentView else { return .null }
        return ["title": JSON(cover.title.stringValue), "line": JSON(cover.line.stringValue),
                "frame": Self.frame(cover, in: content), "reload": Self.frame(cover.reload, in: content)]
    }

    func hungState() -> JSON {
        guard let prompt = subject.stage?.hangPrompt.made, !prompt.isHidden, let content = subject.window?.contentView else { return .null }
        return ["title": JSON(prompt.title.stringValue), "line": JSON(prompt.line.stringValue), "frame": Self.frame(prompt, in: content),
                "buttons": .array([prompt.wait, prompt.reload].map { [JSON($0.title), JSON($0.role.rawValue)] }),
                "wait": Self.frame(prompt.wait, in: content), "reload": Self.frame(prompt.reload, in: content)]
    }

    func linkStatusState() -> JSON {
        guard let pill = subject.stage?.linkStatus, !pill.isHidden, let content = subject.window?.contentView else { return .null }
        return ["text": JSON(pill.label.stringValue), "frame": Self.frame(pill, in: content)]
    }

    func findState() -> JSON {
        guard let bar = subject.findBar else {
            return ["shown": false, "text": "", "inField": false, "selection": .null, "matches": 0, "active": 0, "marked": false, "label": "",
                    "frame": .null, "previous": .null, "next": .null, "close": .null]
        }
        let editing = (subject.window?.firstResponder as? NSText).map { $0.delegate === bar.field } ?? false
        let selection: JSON = bar.field.currentEditor().map { .array([JSON($0.selectedRange.location), JSON($0.selectedRange.length)]) } ?? .null
        return ["shown": JSON(!bar.isHidden), "text": JSON(bar.field.stringValue), "inField": JSON(editing), "selection": selection,
                "matches": JSON(bar.matches), "active": JSON(bar.active), "marked": JSON(bar.marked), "label": JSON(bar.count.stringValue),
                "frame": bar.isHidden ? .null : shellFrame(bar), "previous": shellFrame(bar.previous), "next": shellFrame(bar.next), "close": shellFrame(bar.close)]
    }

    // One line per view under the page host, so a check can see which page view is live after a swap.
    static func viewLines(_ view: NSView, responder: NSView?, depth: Int = 0) -> [JSON] {
        let mark = view === responder ? " responder" : ""
        let line = "\(String(repeating: " ", count: depth))\(type(of: view))\(view.isHidden ? " hidden" : "") \(Int(view.frame.width))x\(Int(view.frame.height))\(mark)"
        return [JSON(line)] + view.subviews.flatMap { viewLines($0, responder: responder, depth: depth + 1) }
    }

    func zapState() -> JSON {
        guard let zap = subject.zap, let content = subject.window?.contentView else { return .null }
        let overlay = zap.layer
        return ["site": JSON(zap.site), "count": JSON(zap.count), "label": JSON(overlay.bar.label.stringValue),
                "hint": JSON(overlay.bar.hint.stringValue), "depth": JSON(zap.picker.depth),
                "chain": .array(zap.picker.chain.map { JSON($0.selector) }),
                "frame": Self.frame(overlay, in: content),
                "highlight": Self.box(overlay.shownBox, of: overlay, in: content),
                "focused": JSON(subject.window?.firstResponder === overlay),
                "undo": ["frame": Self.frame(overlay.bar.undo, in: content), "enabled": JSON(overlay.bar.undo.isEnabled)],
                "done": Self.frame(overlay.bar.done, in: content)]
    }

    func boostState() -> JSON {
        guard let boosting = subject.boosting, let drawer = subject.stage?.drawer.made, let content = subject.window?.contentView else { return .null }
        var mode = drawer.mode.convert(drawer.mode.bounds, to: content)
        if !content.isFlipped { mode.origin.y = content.bounds.height - mode.maxY }
        mode.size.width /= 2
        let modes = [mode, mode.offsetBy(dx: mode.width, dy: 0)].map(Self.json)
        return ["site": JSON(boosting), "title": JSON(drawer.title.stringValue), "css": JSON(drawer.cssEditor.string),
                "js": JSON(drawer.jsEditor.string), "mode": JSON(drawer.scripting ? "js" : "css"),
                "modes": .array(modes),
                "note": drawer.note.isHidden ? .null : JSON(drawer.note.stringValue),
                "on": JSON(drawer.toggle.state == .on), "placeholder": JSON(!drawer.placeholder.isHidden),
                "hint": JSON(drawer.placeholder.stringValue),
                "focused": JSON(subject.window?.firstResponder === drawer.editor),
                "frame": Self.frame(drawer, in: content), "toggle": Self.frame(drawer.toggle, in: content),
                "done": Self.frame(drawer.done, in: content)]
    }

    func captureState() -> JSON {
        guard let capture = subject.capture, let content = subject.window?.contentView else { return .null }
        let layer = capture.layer
        return ["site": JSON(capture.site), "label": JSON(layer.bar.label.stringValue), "depth": JSON(capture.picker.depth),
                "frame": Self.frame(layer, in: content), "highlight": Self.box(layer.shownBox, of: layer, in: content),
                "area": Self.box(layer.shownArea, of: layer, in: content), "focused": JSON(subject.window?.firstResponder === layer),
                "undo": JSON(!layer.bar.undo.isHidden), "cancel": Self.frame(layer.bar.done, in: content)]
    }

    // A shot can carry the display's color profile, so the center pixel is drawn into sRGB through that profile.
    func clipboardImage() -> JSON {
        guard let data = TestPasteboard.board.data(forType: .png), let image = NSBitmapImageRep(data: data)?.cgImage,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return .null }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: sRGB,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .none
            context?.draw(image, in: CGRect(x: -(image.width / 2), y: -(image.height / 2), width: image.width, height: image.height))
        }
        return ["width": JSON(image.width), "height": JSON(image.height),
                "tiff": JSON(TestPasteboard.board.data(forType: .tiff) != nil),
                "digest": JSON(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()),
                "center": .array(pixel.prefix(3).map { JSON(Int($0)) })]
    }

    // A row draws its icon at 16 pt, so the center pixel of the icon drawn at 32 px says which icon it shows.
    static func centerColor(_ icon: NSImage?) -> JSON {
        var rect = CGRect(x: 0, y: 0, width: 32, height: 32)
        guard let icon, let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return .null }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: sRGB,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .none
            context?.draw(image, in: CGRect(x: -(image.width / 2), y: -(image.height / 2), width: image.width, height: image.height))
        }
        return .array(pixel.prefix(3).map { JSON(Int($0)) })
    }

    static func box(_ rect: NSRect?, of view: NSView, in content: NSView) -> JSON {
        guard let rect else { return .null }
        var shown = view.convert(rect, to: content)
        if !content.isFlipped { shown.origin.y = content.bounds.height - shown.maxY }
        return json(shown)
    }

    static func driveName(_ drive: TabDrive) -> String {
        switch drive {
        case .reading: "reading"
        case .driving: "driving"
        case .asking: "asking"
        case .taken: "taken"
        }
    }

    static func toastState(_ toast: Toast, in content: NSView?) -> JSON {
        let button = toast.button.isHidden ? nil : toast.button
        return ["shown": JSON(!toast.isHidden), "text": JSON(toast.label.stringValue), "icon": toast.icon.image == nil ? .null : JSON(toast.symbol), "action": JSON(button?.title),
                "held": JSON(toast.hovered), "frame": content.map { frame(toast, in: $0) } ?? .null,
                "button": button.flatMap { button in content.map { frame(button, in: $0) } } ?? .null]
    }

    static let hiddenEmptyCard: JSON = ["shown": false, "search": .null, "tiles": [], "header": .null, "recent": []]

    static func emptyCardState(_ card: EmptyCard, in content: NSView?) -> JSON {
        guard !card.isHidden, let content else { return hiddenEmptyCard }
        return ["shown": true,
                "search": ["title": JSON(card.search.title), "tip": JSON(card.search.toolTip), "frame": frame(card.search, in: content)],
                "tiles": .array(card.tiles.map { tile in
                    ["id": JSON(tile.id), "title": JSON(tile.title), "tip": JSON(tile.toolTip), "frame": frame(tile, in: content)]
                }),
                "header": card.rows.isEmpty ? .null : JSON(card.header.accessibilityLabel()),
                "recent": .array(card.rows.map { row in
                    ["id": JSON(row.page.id), "title": JSON(row.page.title), "site": JSON(row.page.site), "url": JSON(row.page.url),
                     "kind": JSON(row.page.kind.rawValue), "tip": JSON(row.toolTip), "frame": frame(row, in: content)]
                })]
    }

    static var appearanceName: String {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? "light" : "dark"
    }

    static func frame(_ view: NSView, in content: NSView) -> JSON {
        var rect = view.convert(view.bounds, to: content)
        if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
        return json(rect)
    }

    static func frame(_ rect: NSRect, of view: NSView, in content: NSView) -> JSON {
        var shown = view.convert(rect, to: content)
        if !content.isFlipped { shown.origin.y = content.bounds.height - shown.maxY }
        return json(shown)
    }

    static func json(_ rect: NSRect) -> JSON {
        ["x": JSON(Double(rect.minX)), "y": JSON(Double(rect.minY)),
         "w": JSON(Double(rect.width)), "h": JSON(Double(rect.height))]
    }

    // What hovering each visible control would show, under the name a test knows it by.
    // Rows come in list order with frames in window points, so a scenario clicks a row the way it clicks a tab's.
    func downloadsPanelState(_ panel: DownloadsPanel, frame: (NSView) -> JSON) -> JSON {
        guard !panel.isHidden else { return ["shown": JSON(false)] }
        let clip = panel.scroll.contentView.bounds
        return ["shown": JSON(true), "frame": frame(panel), "empty": panel.empty.isHidden ? .null : JSON(panel.empty.stringValue),
                "rows": .array(panel.downloads.compactMap { download -> JSON? in
                    guard let row = panel.rows[download.id] else { return nil }
                    return ["id": JSON(download.id), "frame": frame(row), "close": frame(row.closeButton),
                            "closeShown": JSON(!row.closeButton.isHidden), "closeLabel": JSON(row.closeButton.toolTip),
                            "detail": JSON(row.detail.stringValue), "tip": JSON(row.toolTip), "progress": row.filled.map { JSON($0) } ?? .null,
                            "hovering": JSON(row.hovering)]
                }),
                "scroll": ["top": JSON(Double(clip.minY)), "height": JSON(Double(panel.list.frame.height)), "shown": JSON(Double(clip.height))],
                "fade": Self.fade(top: panel.topFade, bottom: panel.bottomFade)]
    }

    static func tips(in content: NSView?, sidebar: SidebarView?) -> [JSON] {
        guard let content else { return [] }
        var pairs = buttons(in: content).compactMap { button in
            button.toolTip.flatMap { tip in
                button.isHiddenOrHasHiddenAncestor ? nil : (button.image?.accessibilityDescription ?? button.accessibilityLabel() ?? button.title, tip)
            }
        }
        pairs += dialogButtons(in: content).filter { !$0.isHiddenOrHasHiddenAncestor }.compactMap { button in button.toolTip.map { (button.title, $0) } }
        if let bar = find(ExtensionBar.self, in: content), !bar.isHiddenOrHasHiddenAncestor { pairs.append(("Extensions", bar.more.toolTip ?? "")) }
        if let list = find(ExtensionList.self, in: content), list.shown {
            pairs += [list.manage, list.store].filter { !$0.isHidden }.map { ($0.label.stringValue, $0.toolTip ?? "") }
        }
        if let sidebar {
            pairs.append(("Downloads", sidebar.spaceBar.downloads.toolTip ?? ""))
            pairs += sidebar.spaceBar.buttons.map { ($0.space.name, $0.toolTip ?? "") }
            if !sidebar.list.newTab.isHiddenOrHasHiddenAncestor { pairs.append(("New Tab", sidebar.list.newTab.toolTip ?? "")) }
        }
        return pairs.map { .array([JSON($0.0), JSON($0.1)]) }
    }

    static func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
        for sub in view.subviews {
            if let found = sub as? V ?? find(type, in: sub) { return found }
        }
        return nil
    }

    static func buttons(in view: NSView) -> [NSButton] {
        view.subviews.flatMap { sub -> [NSButton] in (sub as? NSButton).map { [$0] } ?? buttons(in: sub) }
    }

    static func dialogButtons(in view: NSView) -> [DialogButton] {
        view.subviews.flatMap { sub -> [DialogButton] in (sub as? DialogButton).map { [$0] } ?? dialogButtons(in: sub) }
    }

    static func fillButtons(in view: NSView) -> [FirstClickButton] {
        view.subviews.flatMap { sub -> [FirstClickButton] in
            if let button = sub as? FirstClickButton, button.hoverFill { return [button] }
            return fillButtons(in: sub)
        }
    }

    static func fade(top: EdgeFade, bottom: EdgeFade) -> JSON {
        .object(["top": top, "bottom": bottom].mapValues { JSON($0.isHidden ? 0 : (Double($0.alphaValue) * 100).rounded() / 100) })
    }
}

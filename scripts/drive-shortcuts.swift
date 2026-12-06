// Takes focus and types into Hush, so run it only when the user has said OK.
// Usage: swiftc -O scripts/drive-shortcuts.swift -o build/drive && build/drive build/Build/Products/Debug/Hush.app "$PWD/scripts/drive-pages" <screenshot dir>
import AppKit
import CoreGraphics

let appURL = URL(fileURLWithPath: CommandLine.arguments[1])
let pages = CommandLine.arguments[2]
let shots = CommandLine.arguments[3]
let bundleID = Bundle(url: appURL)?.bundleIdentifier ?? "dev.hla.hush.debug"

func spin(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
func say(_ s: String) { print(s); fflush(stdout) }

let pb = NSPasteboard.general
let savedClipboard: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
    let copy = NSPasteboardItem()
    for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
    return copy
}
func restoreClipboard() {
    pb.clearContents()
    if !savedClipboard.isEmpty { pb.writeObjects(savedClipboard) }
}
func fail(_ why: String) -> Never {
    restoreClipboard()
    say("FAIL \(why)")
    exit(1)
}

func running() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
}

func window(_ pid: pid_t) -> (id: Int, title: String)? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerPID as String] as? Int) == Int(pid) && (w[kCGWindowLayer as String] as? Int) == 0 {
        let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        if (b["Height"] as? Double ?? 0) > 200 {
            return (w[kCGWindowNumber as String] as? Int ?? 0, w[kCGWindowName as String] as? String ?? "")
        }
    }
    return nil
}

func wait(_ what: String, _ seconds: Double, _ ok: () -> Bool) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if ok() { return }
        spin(0.2)
    }
    fail("timed out waiting for \(what)")
}

if let old = running() {
    say("quitting running Hush pid \(old.processIdentifier)")
    old.terminate()
    wait("old Hush to exit", 20) { old.isTerminated }
}

let config = NSWorkspace.OpenConfiguration()
config.activates = true
var launched: NSRunningApplication?
NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, _ in launched = app }
wait("launch", 20) { launched != nil }
let app = launched!
let pid = app.processIdentifier
wait("window", 20) { window(pid) != nil }
wait("Google to load", 20) { window(pid)?.title == "Google" }
app.activate()
wait("Hush frontmost", 5) { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
say("launched pid \(pid)")

let src = CGEventSource(stateID: .privateState)

func guardFront() {
    spin(0.05)
    if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
        fail("Hush lost focus, stopped so no keys go anywhere else")
    }
}

func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    guardFront()
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
        e.flags = flags
        e.postToPid(pid)
    }
    spin(0.25)
}

func type(_ text: String) {
    guardFront()
    for ch in text {
        let units = Array(String(ch).utf16)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)!
            e.flags = []
            e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            e.postToPid(pid)
        }
        spin(0.01)
    }
    spin(0.2)
}

func title() -> String { window(pid)?.title ?? "" }
func shot(_ name: String) {
    guard let id = window(pid)?.id else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-l", "\(id)", "-o", "-x", "\(shots)/\(name).png"]
    try? p.run()
    p.waitUntilExit()
}

let cmd: CGEventFlags = .maskCommand
func open(_ page: String) {
    key(37, cmd)
    type("file://\(pages)/\(page)")
    key(36)
}

open("a.html")
wait("page A", 10) { title().hasPrefix("Hush A") }
let first = title()
say("PASS Cmd+L and Enter: \(first)")
shot("drive-a")

key(15, cmd)
wait("reload to change the timestamp", 10) { title().hasPrefix("Hush A") && title() != first }
say("PASS Cmd+R reload: \(title())")

open("b.html")
wait("page B", 10) { title() == "Hush B" }
key(33, cmd)
wait("back to A", 10) { title().hasPrefix("Hush A") }
say("PASS Cmd+[ back: \(title())")
key(30, cmd)
wait("forward to B", 10) { title() == "Hush B" }
say("PASS Cmd+] forward")

pb.clearContents()
key(0, cmd)
key(8, cmd)
wait("page text on the clipboard", 5) { pb.string(forType: .string)?.contains("bravo-text-456") == true }
say("PASS Cmd+A and Cmd+C in the page")

open("c.html")
wait("page C", 10) { title() == "Hush C" }
key(9, cmd)
wait("paste into the textarea", 5) { title().hasPrefix("pasted:") && title().contains("bravo-text-456") }
say("PASS Cmd+V in the page: \(title())")
shot("drive-c")

key(6, cmd)
wait("undo to empty the textarea", 5) { title() == "pasted:" }
say("PASS Cmd+Z in the page")

restoreClipboard()
key(12, cmd)
wait("Hush to quit", 20) { app.isTerminated }
say("PASS Cmd+Q quit")

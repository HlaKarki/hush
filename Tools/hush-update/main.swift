import AppKit
import Security

// Hush can't replace its own bundle while it runs, so it starts this, quits, and this swaps the staged build in.
//   hush-update verify <staged> <target>
//   hush-update swap <pid> <staged> <target> <update dir> <front|background|hidden|none> [--dry]

let files = FileManager.default

func team(_ code: SecStaticCode) -> String? {
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
}

func plist(_ app: URL) -> NSDictionary? {
    NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
}

// Nil when the staged build is the same app as the target, whole, and signed by the team that signed this tool.
func refusal(_ staged: URL, _ target: URL) -> String? {
    var me: SecCode?
    var mine: SecStaticCode?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
          let own = team(mine) else { return "hush-update has no signing team" }
    guard let id = plist(staged)?["CFBundleIdentifier"] as? String else { return "the staged build has no Info.plist" }
    guard id == plist(target)?["CFBundleIdentifier"] as? String else { return "the staged build is \(id), another app" }
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(staged as CFURL, [], &code) == errSecSuccess, let code else { return "the staged build isn't signed" }
    var requirement: SecRequirement?
    let rule = "anchor apple generic and certificate leaf[subject.OU] = \"\(own)\""
    guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess else { return "bad requirement" }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
    let status = SecStaticCodeCheckValidity(code, flags, requirement)
    if status == errSecSuccess { return nil }
    let why = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "status \(status)"
    return "the staged build's signature doesn't hold: \(why)"
}

@discardableResult
func tool(_ path: String, _ arguments: [String]) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = arguments
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return -1 }
    task.waitUntilExit()
    return task.terminationStatus
}

func runs(_ app: URL) -> Bool {
    guard let name = plist(app)?["CFBundleExecutable"] as? String,
          let real = realpath(app.appending(path: "Contents/MacOS/\(name)").path, nil) else { return false }
    defer { free(real) }
    let main = String(cString: real)
    var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    return pids.prefix(Int(max(0, count))).contains { pid in
        pid > 0 && proc_pidpath(pid, &path, UInt32(path.count)) > 0 && String(cString: path) == main
    }
}

func front() -> String {
    NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
}

func swap(pid: pid_t, staged: URL, target: URL, dir: URL, relaunch: String, dry: Bool) -> Never {
    var last: [String: Any] = ["rev": plist(staged)?["HushCommit"] as? String ?? "an unnamed build", "relaunch": relaunch,
                               "dry": dry]
    func finish(_ result: String) -> Never {
        last["result"] = result
        last["at"] = ISO8601DateFormatter().string(from: Date())
        if let data = try? JSONSerialization.data(withJSONObject: last, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appending(path: "last.json"), options: .atomic)
        }
        exit(result == "ok" ? 0 : 1)
    }
    func open() {
        guard !dry, relaunch != "none" else { return }
        last["frontBefore"] = front()
        let how = ["front": [], "background": ["-g"], "hidden": ["-g", "-j"]][relaunch] ?? []
        // An open right after the old Hush's exit can start nothing, so this opens again until Hush runs.
        var opens: [Int32] = []
        repeat {
            opens.append(tool("/usr/bin/open", how + [target.path] + (relaunch == "front" ? [] : ["--args", "--hush-after-update", relaunch])))
            // Hush takes a few seconds to put its window up, and a steal of the front shows only after that.
            sleep(5)
        } while !runs(target) && opens.count < 3
        last["opens"] = opens
        last["up"] = runs(target)
        last["frontAfter"] = front()
    }
    // Spotlight calls an app by its staging folder's name for about 2 s after a move, so each build waits under the bundle's own
    // name in a folder Spotlight skips.
    func hold(_ step: String) -> URL {
        let folder = dir.appending(path: "\(step).noindex")
        try? files.removeItem(at: folder)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: target.lastPathComponent)
    }
    func fail(_ why: String, reopen: Bool = true) -> Never {
        try? files.moveItem(at: staged, to: hold("failed"))
        rmdir(staged.deletingLastPathComponent().path)
        if reopen { open() }
        finish(why)
    }

    let deadline = Date().addingTimeInterval(30)
    while kill(pid, 0) == 0 || errno == EPERM {
        // Hush's own watchdog ends a stuck quit, so a Hush still here is one that never started quitting.
        if Date() > deadline { fail("Hush still ran 30 s after it started the update", reopen: false) }
        usleep(50_000)
    }
    if let why = refusal(staged, target) { fail(why) }
    let old = hold("old")
    do {
        try files.moveItem(at: target, to: old)
    } catch {
        fail("the old build didn't move out: \(error.localizedDescription)")
    }
    do {
        try files.moveItem(at: staged, to: target)
    } catch {
        try? files.moveItem(at: old, to: target)
        fail("the new build didn't move in: \(error.localizedDescription)")
    }
    // Icon Services keeps its drawings of a bundle until the bundle's date changes.
    try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
    if !dry {
        tool("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", target.path])
    }
    try? files.removeItem(at: old.deletingLastPathComponent())
    rmdir(staged.deletingLastPathComponent().path)
    open()
    finish("ok")
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "verify" where arguments.count == 3:
    if let why = refusal(URL(fileURLWithPath: arguments[1]), URL(fileURLWithPath: arguments[2])) {
        print(why)
        exit(1)
    }
    exit(0)
case "swap" where arguments.count >= 6:
    guard let pid = pid_t(arguments[1]) else { exit(64) }
    swap(pid: pid, staged: URL(fileURLWithPath: arguments[2]), target: URL(fileURLWithPath: arguments[3]),
         dir: URL(fileURLWithPath: arguments[4]), relaunch: arguments[5], dry: arguments.contains("--dry"))
default:
    exit(64)
}

import AppKit
import ApplicationServices

// Never activates an app or posts input, so hush-verify can run while the user works.

func emit(_ value: Any) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data("macprobe: \(message)\n".utf8))
    exit(1)
}

func windows(pid: Int32) -> [[String: Any]] {
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { w in
        guard (w[kCGWindowOwnerPID as String] as? Int32) == pid else { return nil }
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return [
            "id": w[kCGWindowNumber as String] as? Int ?? 0,
            "title": w[kCGWindowName as String] as? String ?? "",
            "layer": w[kCGWindowLayer as String] as? Int ?? 0,
            "onscreen": w[kCGWindowIsOnscreen as String] as? Bool ?? false,
            "x": b["X"] ?? 0, "y": b["Y"] ?? 0, "w": b["Width"] ?? 0, "h": b["Height"] ?? 0,
        ]
    }
}

func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
}

func frame(_ el: AXUIElement) -> [String: Double]? {
    guard let p = attr(el, kAXPositionAttribute), let s = attr(el, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point)
    AXValueGetValue(s as! AXValue, .cgSize, &size)
    return ["x": point.x, "y": point.y, "w": size.width, "h": size.height]
}

func dump(_ el: AXUIElement, depth: Int, path: [Int]) -> [String: Any] {
    var node: [String: Any] = ["path": path.map(String.init).joined(separator: ".")]
    for (key, name) in [("role", kAXRoleAttribute), ("subrole", kAXSubroleAttribute), ("title", kAXTitleAttribute),
                        ("description", kAXDescriptionAttribute), ("identifier", kAXIdentifierAttribute)] {
        if let v = attr(el, name) as? String, !v.isEmpty { node[key] = v }
    }
    if let v = attr(el, kAXValueAttribute) {
        if let s = v as? String { node["value"] = s } else if let n = v as? NSNumber { node["value"] = n }
    }
    if let f = frame(el) { node["frame"] = f }
    if let focused = attr(el, kAXFocusedAttribute) as? Bool, focused { node["focused"] = true }
    if depth > 0, let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement], !kids.isEmpty {
        node["children"] = kids.enumerated().map { dump($1, depth: depth - 1, path: path + [$0]) }
    }
    return node
}

func element(pid: Int32, path: String) -> AXUIElement {
    var el = AXUIElementCreateApplication(pid)
    for part in path.split(separator: ".").compactMap({ Int($0) }) {
        guard let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement], part < kids.count else {
            die("no element at path \(path)")
        }
        el = kids[part]
    }
    return el
}

func frontmost() -> [String: Any] {
    let app = NSWorkspace.shared.frontmostApplication
    return ["pid": app?.processIdentifier ?? 0, "bundle": app?.bundleIdentifier ?? ""]
}

// kill(pid, 0) answers 0 for a child that exited and wasn't reaped yet, so a pid runs only while its state isn't a zombie.
func runs(_ pid: Int32) -> Bool {
    guard kill(pid, 0) == 0 else { return false }
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return true }
    return size > 0 && Int32(info.kp_proc.p_stat) != SZOMB
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    die("usage: macprobe windows|ax|set|press|front|quit|trusted|usage|procs ...")
}
func arg(_ i: Int) -> String {
    guard i < args.count else { die("missing argument \(i) for \(command)") }
    return args[i]
}

// A process and all its descendants, with what Activity Monitor calls Memory (phys_footprint), its peak since launch, CPU time and wakeups.
func usage(root: Int32) -> [[String: Any]] {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    var pids = [root]
    var index = 0
    while index < pids.count {
        var children = [pid_t](repeating: 0, count: 512)
        let count = proc_listchildpids(pids[index], &children, Int32(children.count * MemoryLayout<pid_t>.size))
        if count > 0 { pids += children.prefix(Int(count)) }
        index += 1
    }
    return pids.compactMap { pid in
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        // rusage CPU times come in mach ticks, which differ from nanoseconds on Apple silicon.
        let cpuNs = (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
        return ["pid": Int(pid), "footprint": Int(info.ri_phys_footprint), "peak": Int(info.ri_lifetime_max_phys_footprint), "cpuNs": Int(cpuNs),
                "wakeups": Int(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)]
    }
}

// Every live process with its parent, group and start time to the microsecond, so a quit can tie a helper to its instance after the instance is gone.
func processes() -> [[String: Any]] {
    var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return pids.prefix(Int(max(count, 0))).compactMap { pid in
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, Int32(info.pbi_status) != SZOMB else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        return ["pid": Int(pid), "ppid": Int(info.pbi_ppid), "pgid": Int(info.pbi_pgid),
                "start": Double(info.pbi_start_tvsec) * 1000 + Double(info.pbi_start_tvusec) / 1000, "path": length > 0 ? String(cString: path) : ""]
    }
}

switch command {
case "usage":
    emit(usage(root: Int32(arg(1))!))
case "procs":
    emit(processes())
case "trusted":
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    emit(["accessibility": AXIsProcessTrusted(), "screen": CGPreflightScreenCaptureAccess(),
          "locked": session["CGSSessionScreenIsLocked"] as? Bool ?? false])
case "front":
    emit(frontmost())
case "windows":
    emit(windows(pid: Int32(arg(1))!))
case "ax":
    let pid = Int32(arg(1))!
    let depth = args.count > 2 ? Int(args[2])! : 12
    emit(dump(AXUIElementCreateApplication(pid), depth: depth, path: []))
case "set":
    // Some apps answer an error for these attributes even when they take the value, so callers check the effect.
    let value = arg(3) == "true" ? kCFBooleanTrue! : kCFBooleanFalse!
    emit(["status": Int(AXUIElementSetAttributeValue(AXUIElementCreateApplication(Int32(arg(1))!), arg(2) as CFString, value).rawValue)])
case "press":
    let el = element(pid: Int32(arg(1))!, path: arg(2))
    emit(["ok": AXUIElementPerformAction(el, kAXPressAction as CFString) == .success])
case "quit":
    let pid = Int32(arg(1))!
    let limit = Double(args.count > 2 ? args[2] : "20")!
    let lookupEnd = Date().addingTimeInterval(limit)
    // Under load Launch Services can lag behind a live instance, so the lookup waits while the pid still runs.
    var found = NSRunningApplication(processIdentifier: pid)
    while found == nil && runs(pid) && Date() < lookupEnd {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        found = NSRunningApplication(processIdentifier: pid)
    }
    guard let app = found else {
        let answer: [String: Any] = runs(pid)
            ? ["ok": false, "step": "apple event", "reason": "pid \(pid) ran but Launch Services listed no app for it in \(Int(limit)) s"]
            : ["ok": true, "already": true]
        emit(answer)
        exit(0)
    }
    guard app.terminate() else {
        emit(["ok": false, "step": "apple event", "reason": "macOS didn't send pid \(pid) the quit event"])
        exit(0)
    }
    // An app found late in the lookup still needs the whole limit to quit, so the exit wait starts its own clock here.
    let end = Date().addingTimeInterval(limit)
    while !app.isTerminated && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    let answer: [String: Any] = app.isTerminated
        ? ["ok": true]
        : ["ok": false, "step": "exit wait", "reason": "pid \(pid) still ran \(Int(limit)) s after macOS sent it the quit event"]
    emit(answer)
case "pixel":
    guard let data = FileManager.default.contents(atPath: arg(1)), let rep = NSBitmapImageRep(data: data),
          let color = rep.colorAt(x: Int(arg(2))!, y: Int(arg(3))!)?.usingColorSpace(.sRGB) else { die("no pixel at \(arg(2)),\(arg(3)) in \(arg(1))") }
    emit(["rgb": [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }])
case "row":
    guard let data = FileManager.default.contents(atPath: arg(1)), let rep = NSBitmapImageRep(data: data),
          let y = Int(arg(2)), let from = Int(arg(3)), let to = Int(arg(4)), from <= to else { die("no row \(arg(2)) from \(arg(3)) to \(arg(4)) in \(arg(1))") }
    emit(["rgbs": (from...to).map { x -> [Int] in
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { die("no pixel at \(x),\(y) in \(arg(1))") }
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
    }])
default:
    die("unknown command \(command)")
}

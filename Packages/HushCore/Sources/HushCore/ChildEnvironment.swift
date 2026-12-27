import Foundation

// `open --env` can plant a variable in Hush, and a shell or bun runs code from one, so a child gets this list and nothing of Hush's own.
public enum ChildEnvironment {
    public enum Extra: String, CaseIterable, Sendable {
        case socket = "HUSH_SOCKET", run = "HUSH_RUN", script = "HUSH_SCRIPT"
    }

    public static func make(home: String, user: String, shell: String, temp: String, extra: [Extra: String] = [:]) -> [String: String] {
        var names = ["HOME": home, "USER": user, "LOGNAME": user, "SHELL": shell, "TMPDIR": temp, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        for (name, value) in extra { names[name.rawValue] = value }
        return names
    }

    public static func own(testHome: String? = nil, extra: [Extra: String] = [:]) -> [String: String] {
        let account = account()
        return make(home: testHome ?? account.home, user: account.user, shell: account.shell, temp: NSTemporaryDirectory(), extra: extra)
    }

    // macOS reads this name at every temp folder lookup and answers with a folder of its value, so Hush drops it once at launch.
    public static func dropMovedTemp() { unsetenv("DIRHELPER_USER_DIR_SUFFIX") }

    // Two helpers can start at once on their own threads, so this is the lookup that shares no buffer.
    private static func account() -> (home: String, user: String, shell: String) {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { text in
            var record = passwd()
            var found: UnsafeMutablePointer<passwd>?
            guard getpwuid_r(getuid(), &record, text.baseAddress, text.count, &found) == 0, found != nil else {
                // Hush's own HOME could be planted, so a failed lookup gives macOS's empty home.
                return ("/var/empty", "nobody", "/bin/sh")
            }
            return (String(cString: record.pw_dir), String(cString: record.pw_name), String(cString: record.pw_shell))
        }
    }
}

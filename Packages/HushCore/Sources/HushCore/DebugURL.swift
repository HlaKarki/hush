import Foundation

// Chromium's debug addresses, from blink's chrome_debug_urls.h and IsRendererDebugURL.
public enum DebugURL {
    // A Chromium engine acts on these before a page commits, so a tab saved on one would crash, hang or quit the browser at every launch.
    private static let hosts: Set<String> = [
        "badcastcrash", "blink-oom", "checkcrash", "crash", "crashdump", "delayeduithreadhang", "gpu-java-crash", "gpuclean",
        "gpucrash", "gpuhang", "hang", "heapcorruptioncrash", "inducebrowsercrashforrealz", "inducebrowserdcheckforrealz",
        "inducebrowserheapcorruption", "kill", "memory-exhaust", "memory-pressure-critical", "memory-pressure-moderate", "shorthang",
        "uithreadhang", "v8-oom", "quit", "restart",
    ]

    public static func matches(_ address: String) -> Bool {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "javascript" { return true }
        guard scheme == "chrome", let host = url.host()?.lowercased() else { return false }
        return hosts.contains(host)
    }
}

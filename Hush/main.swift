import AppKit
import HushCore

// Removing a name while another thread reads the environment can crash, so this runs before Hush starts one.
ChildEnvironment.dropMovedTemp()
MainActor.assumeIsolated { StallWatch.start() }

// macOS's AutoFill popup joins the window as a child and AppKit then moves a test instance's task windows onto a screen, so a test instance turns it off.
// AppKit draws a layer over 768 by 768 px on its GPU path, which takes 30 ms or more a redraw in a window on no screen, so a test instance turns that off too.
// After a few killed launches macOS asks on the screen whether to reopen the windows, and some scenarios kill Hush, so a test instance ignores saved windows.
if CommandLine.arguments.contains("--hush-test") {
    UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false, "NSViewCanUseGPUAcceleration": false, "ApplePersistenceIgnoreState": true])
    // A view made before the watch goes unseen, so a test instance starts it before anything can make one.
    HushEngine.watchStores()
}
let app = HushApplication.shared
var options = AppController.Options()

var rest = CommandLine.arguments.dropFirst().makeIterator()
while let arg = rest.next() {
    switch arg {
    case "--hush-test":
        options.testDir = rest.next().map { URL(fileURLWithPath: $0) }
        // Test runs start blank so a scenario never depends on the network.
        options.startURL = URL(string: "about:blank")!
    case "--hush-url": options.startURL = rest.next().flatMap(URL.init(string:)) ?? options.startURL
    case "--hush-unclaimed-after": options.unclaimedAfter = rest.next().flatMap(TimeInterval.init) ?? options.unclaimedAfter
    case "--hush-sleep-after": options.sleepAfter = rest.next().flatMap(TimeInterval.init) ?? options.sleepAfter
    case "--hush-archive-after": options.archiveAfter = rest.next().flatMap(TimeInterval.init) ?? options.archiveAfter
    case "--hush-awake-for": options.awakeFor = rest.next().flatMap(TimeInterval.init) ?? options.awakeFor
    case "--hush-working-for": options.workingFor = rest.next().flatMap(TimeInterval.init) ?? options.workingFor
    case "--hush-nap-after": options.napAfter = rest.next().flatMap(TimeInterval.init) ?? options.napAfter
    case "--hush-dialog-timeout": options.dialogTimeout = rest.next().flatMap(TimeInterval.init) ?? options.dialogTimeout
    case "--hush-store": options.store = rest.next().flatMap(URL.init(string:))
    case "--hush-claude": options.claude = rest.next().map { URL(fileURLWithPath: $0) }
    case "--hush-guard": options.guardStandIn = true
    case "--hush-hour": options.hour = rest.next().flatMap(TimeInterval.init) ?? options.hour
    case "--hush-after-update": options.afterUpdate = rest.next().flatMap(UpdatePolicy.Relaunch.init(rawValue:))
    case "--hush-restored-awake": options.restoredAwake = true
    case "--hush-quit-watch": options.quitWatch = rest.next().flatMap(TimeInterval.init) ?? options.quitWatch
    case "--hush-close-gap": options.closeGap = rest.next().flatMap(TimeInterval.init) ?? options.closeGap
    case "--hush-arc-history-hold": options.arcHistoryHold = rest.next().flatMap(TimeInterval.init) ?? options.arcHistoryHold
    case "--hush-bench": options.bench = true
    default: options.engineArgs.append(arg)
    }
}

// macOS sometimes activates a freshly launched background app, so test runs use prohibited, which it never activates.
app.setActivationPolicy(options.testDir != nil ? .prohibited : .regular)

// A runner that dies or skips its quit leaves its test instance running, so a test instance leaves with the process
// that started it. A renderer still loading at that moment aborts and writes a crash report a later scenario reads,
// so the instance leads its own process group and SIGKILLs all of it, which writes no report.
var parentWatch: DispatchSourceProcess?
func suspendOtherThreads() {
    var threads: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return }
    let current = mach_thread_self()
    for thread in UnsafeBufferPointer(start: threads, count: Int(count)) where thread != current { thread_suspend(thread) }
}
if options.testDir != nil {
    let ownGroup = setpgid(0, 0) == 0
    parentWatch = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .global())
    parentWatch?.setEventHandler {
        // In the runner's group the kill would take the runner's other processes too.
        if ownGroup {
            // A group kill skips a helper still being spawned, so stop every other thread and let a spawn in flight land.
            suspendOtherThreads()
            usleep(100_000)
            killpg(getpid(), SIGKILL)
        }
        _exit(0)
    }
    parentWatch?.resume()
    // launchd adopts a test instance whose starter is gone or was open, and nothing would ever quit that one.
    if getppid() == 1 { _exit(0) }
}

let status = MainActor.assumeIsolated {
    // NSApp holds its delegate weakly, so the controller has to outlive the run loop inside start.
    let controller = AppController(options: options)
    return withExtendedLifetime(controller) { controller.start() }
}
Log.finish()
exit(status)

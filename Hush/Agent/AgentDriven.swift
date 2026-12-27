import AppKit
import HushCore

// WebKit has no CDP, so hush-agent drives a page through Hush instead: script calls in a world of Hush's own,
// trusted input, shots and frames.
@MainActor
protocol AgentDriven: AnyObject {
    // The id hush-agent names the page by.
    var agentID: String { get }
    var onAgentEvent: (([String: JSON]) -> Void)? { get set }
    // The script runs in Hush's world and the hook in the page's, both at every document's start from the next load on.
    func agentPrepare(script: String, hook: String)
    // A lent tab is the user's, so its scripts go in only when a call needs them and agentRelease takes everything back out.
    func agentLend(script: String)
    func agentRelease() async
    // What the agent still holds on the page, so a test can see a returned tab carries nothing of it.
    func agentLeftovers() async -> JSON
    func agent(_ verb: String, _ args: [String: JSON], shots: URL) async throws -> JSON
    // An agent's script can wait on the page for as long as it likes, so its call ends when the agent loses the page.
    func agentEndScripts()
    func agentBlocked(_ url: URL)
    var agentStaged: Bool { get }
    var agentStagedFrame: URL? { get }
    func agentUnstage()
    // A test can't send chrome://kill to a hidden tab, so it ends this process the way a crash would, and 0 means none.
    var contentProcess: Int32 { get }
    // WebKit kills a content process for its memory only past several GB, so a test hands WebKit's private report the reason instead.
    func reportProcessEnd(reason: Int)
    // The swipe's arrow lives inside the page's view, which a capture paints over, so a test reads it and the capture draws it again on top.
    var swipeArrowShown: (view: NSView, back: Bool, amount: Double, finished: Bool, alpha: Double)? { get }
}

// A test holds each WebKit arm, so a page can close or load a new document between the stage finding it and the arm.
@MainActor
enum StageHold {
    static var seconds: TimeInterval = 0
    // A hold before the page lookup lets a test close the page between the mark and the stage.
    static var lookup = false
    // A hold inside the arm's call lets a test send the page away while the call is still in flight.
    static var inside = false
}

@MainActor
func driven(_ page: HushPage) -> AgentDriven {
    page
}

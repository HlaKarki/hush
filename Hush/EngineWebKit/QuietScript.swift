import WebKit

// WebKit's public script calls run as a click in the page, which marks the page as one the user used, so Hush's own scripts go without one.
extension WKWebView {
    private typealias Answer = @convention(block) (Any?, NSError?) -> Void
    private typealias Evaluate = @convention(c) (NSObject, Selector, NSString, NSURL?, WKFrameInfo?, WKContentWorld, ObjCBool, Answer) -> Void
    private typealias CallAsync = @convention(c) (NSObject, Selector, NSString, NSDictionary, WKFrameInfo?, WKContentWorld, ObjCBool, Answer) -> Void

    func runQuietly(_ script: String, in frame: WKFrameInfo? = nil, in world: WKContentWorld, then done: @escaping (Result<Any, Error>) -> Void = { _ in }) {
        let spi = WebKitSPI.evaluateQuietly
        guard let evaluate = spi.imp(self, as: Evaluate.self) else {
            return evaluateJavaScript(script, in: frame, in: world) { done($0) }
        }
        let answer: Answer = { value, error in done(error.map { .failure($0) } ?? .success(value ?? NSNull())) }
        evaluate(self, spi.selector, script as NSString, nil, frame, world, false, answer)
    }

    func callQuietly(_ body: String, arguments: [String: Any] = [:], in frame: WKFrameInfo? = nil, in world: WKContentWorld,
                     then done: @escaping (Result<Any, Error>) -> Void = { _ in }) {
        let spi = WebKitSPI.callAsyncQuietly
        guard let call = spi.imp(self, as: CallAsync.self) else {
            return callAsyncJavaScript(body, arguments: arguments, in: frame, in: world) { done($0) }
        }
        let answer: Answer = { value, error in done(error.map { .failure($0) } ?? .success(value ?? NSNull())) }
        call(self, spi.selector, body as NSString, arguments as NSDictionary, frame, world, false, answer)
    }
}

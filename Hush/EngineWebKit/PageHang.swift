import AppKit
import HushCore
import os
import WebKit

extension HushPage {
    // WebKit tells of a hang once until the page answers, so Wait pings again 15 s later and the prompt comes back at Chromium's 16 s.
    func waitForHung() {
        guard hung else { return }
        hung = false
        onChange?(self)
        checkHang(after: 15)
    }

    // asyncAfter gives a timer a tenth of its delay as leeway, which put the prompt about 0.9 s late, so this timer keeps 10 ms.
    func checkHang(after seconds: TimeInterval) {
        hangCheck?.cancel()
        let check = DispatchSource.makeTimerSource(queue: .main)
        check.schedule(deadline: .now() + seconds, leeway: .milliseconds(10))
        check.setEventHandler { [weak self] in
            self?.ping { answered in
                guard let self, !answered, !self.hung, self.crash == nil else { return }
                self.hung = true
                Log.line("page stopped responding at \(self.profile.logged(self.url?.absoluteString ?? "a blank page"))")
                self.onChange?(self)
            }
        }
        hangCheck = check
        check.resume()
    }

    // A script runs only once the page's main thread is free, so an answer within a second means the page responds.
    func ping(_ done: @escaping (Bool) -> Void) {
        guard let web else { return done(true) }
        Race.first(within: 1, else: { false }, { answered in
            web.runQuietly("0", in: nil, in: .defaultClient) { _ in answered(true) }
        }, then: done)
    }

    func respondingAgain() {
        hangCheck?.cancel()
        guard hung else { return }
        hung = false
        Log.line("page responding again at \(profile.logged(url?.absoluteString ?? "a blank page"))")
        onChange?(self)
    }
}

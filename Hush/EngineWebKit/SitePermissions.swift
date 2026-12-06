import Foundation
import HushCore

// WebKit asks Hush every time and keeps nothing but a notifications grant, so each profile saves its answers, and a private one has no file to save them in.
@MainActor
final class SitePermissions {
    private let file: URL?
    private var answers = SiteAnswers()

    init(file: URL?) {
        self.file = file
        guard let file else { return }
        let read = SiteAnswers.read(file)
        answers = read.answers
        if let aside = read.aside { Log.line("permissions.json unreadable. The old file is at \(aside.path)") }
    }

    func verdict(for kinds: [SiteAnswers.Kind], at origin: String?) -> SiteAnswers.Verdict {
        answers.verdict(for: kinds, at: origin)
    }

    func keep(_ answer: SiteAnswers.Answer, for kinds: [SiteAnswers.Kind], at origin: String) {
        let before = answers
        answers.keep(answer, for: kinds, at: origin)
        if answers != before { save() }
    }

    func answers(for kind: SiteAnswers.Kind) -> [String: Bool] { answers.answers(for: kind) }

    func reset(_ origin: String) -> Int {
        let count = answers.reset(origin)
        if count > 0 { save() }
        return count
    }

    private func save() {
        guard let file else { return }
        do { try answers.write(to: file) } catch { Log.line("FAIL permissions.json write failed: \(error.localizedDescription)") }
    }
}

extension HushProfile {
    // WebKit keeps no answers of its own, so this is how the user takes a wrong answer back.
    func resetPermissions(for page: URL) -> Int {
        guard let origin = SiteAnswers.origin(of: page) else { return 0 }
        let notes = sitePermissions.answers(for: .notifications)[origin] != nil
        let count = sitePermissions.reset(origin)
        if notes { SiteNoteCenter.shared.forgetAnswer(for: origin, in: self) }
        if count > 0 { Log.line("reset \(count) permissions for a site in \(name)") }
        return count
    }

    func allowPopups(at page: URL) {
        guard let origin = SiteAnswers.origin(of: page) else { return }
        sitePermissions.keep(.allow, for: [.popups], at: origin)
    }
}

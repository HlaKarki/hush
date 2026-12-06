import AppKit

// The site notifications that still show a banner. The engine names each by a key, and a banner by a number Hush counts.
@MainActor
final class SiteNotes {
    private var shown: [String: (number: Int, note: SiteNote)] = [:]
    private var count = 0
    private let notifier: Notifier
    // The user clicked the banner or one of its buttons, which the site hears first.
    var onPick: ((SiteNote, _ body: Bool) -> Void)?

    init(notifier: Notifier) {
        self.notifier = notifier
        notifier.onSite = { [weak self] number, answer in self?.answered(number, answer) }
    }

    // A site that posts again under one tag replaces its own notification, so the banner keeps its number.
    func show(_ note: SiteNote) {
        let old = shown[note.key]
        if old == nil { count += 1 }
        let number = old?.number ?? count
        shown[note.key] = (number, note)
        notifier.post(site: number, banner: note.banner(replaces: old != nil), icon: note.icon)
    }

    func close(_ key: String) {
        guard let gone = shown.removeValue(forKey: key) else { return }
        notifier.withdraw(site: gone.number)
    }

    private func answered(_ number: Int, _ answer: Notifier.SiteAnswer) {
        guard let (key, entry) = shown.first(where: { $0.value.number == number }) else { return }
        shown[key] = nil
        switch answer {
        case .click:
            entry.note.click()
            onPick?(entry.note, true)
        case .button(let index):
            entry.note.click(button: index)
            onPick?(entry.note, false)
        case .dismissed:
            entry.note.closed(byUser: true)
        }
    }
}

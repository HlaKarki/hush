import AppKit

extension AppController {
    func showWhatsNewCard() {
        whatsNew.load(firstLaunch: firstLaunch)
        main.shell?.sidebar.showWhatsNew(whatsNew.current)
    }

    func seeAllWhatsNew() {
        main.openInNewTab(HushEngine.changelogPage)
        closeWhatsNew()
    }

    func closeWhatsNew() {
        whatsNew.markAllSeen()
        main.shell?.sidebar.showWhatsNew(nil)
    }
}

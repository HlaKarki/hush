import Foundation
import Testing
import HushCore

@Suite struct StoreLinkTests {
    private let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"

    private func refused(_ text: String) -> StoreFailure? {
        do throws(StoreFailure) {
            _ = try StoreLink.id(in: text)
            return nil
        } catch {
            return error
        }
    }

    @Test func aBareIDIsItself() throws {
        #expect(try StoreLink.id(in: id) == id)
        #expect(try StoreLink.id(in: "  \(id)\n") == id)
        #expect(try StoreLink.id(in: id.uppercased()) == id)
    }

    @Test(arguments: [
        "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com/detail/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh?hl=en&pli=1",
        "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh#reviews",
        "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh/",
        "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh/reviews",
        "https://CHROMEWEBSTORE.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chrome.google.com/webstore/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chrome.google.com/webstore/detail/ddkjiahejlhfcafbddmgiahcphecmpfh?utm_source=x#top",
        "chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "http://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
    ])
    func aStoreLinkGivesItsID(_ link: String) throws {
        #expect(try StoreLink.id(in: link) == id)
    }

    @Test func nothingTypedIsRefused() {
        #expect(refused("") == .notALink)
        #expect(refused("   ") == .notALink)
    }

    @Test func anIDOfTheWrongLettersOrLengthIsRefused() {
        #expect(refused(String(id.dropLast())) == .notALink)
        #expect(refused(id + "a") == .notALink)
        #expect(refused(String(id.dropLast()) + "q") == .badID)
        #expect(refused("ublock origin lite") == .notALink)
    }

    @Test(arguments: [
        "https://example.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com.example.com/detail/x/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/",
        "https://chrome.google.com/detail/x/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "ftp://chromewebstore.google.com/detail/x/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "file:///detail/x/ddkjiahejlhfcafbddmgiahcphecmpfh",
    ])
    func aLinkToAnotherPlaceIsRefused(_ link: String) {
        #expect(refused(link) == .notTheStore)
    }

    @Test(arguments: [
        "https://chromewebstore.google.com/",
        "https://chromewebstore.google.com/category/extensions",
        "https://chromewebstore.google.com/detail/",
        "https://chromewebstore.google.com/detail/ublock-origin-lite",
        "https://chromewebstore.google.com/detail/ublock-origin-lite/reviews/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com/detail/x/ddkjiahejlhfcafbddmgiahcphecmpfz",
        "https://chromewebstore.google.com/search/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chrome.google.com/webstore/category/extensions",
    ])
    func aStoreLinkWithNoExtensionIsRefused(_ link: String) {
        #expect(refused(link) == .noExtension)
    }

    @Test func theEndpointAsksGoogleForACRX3OfOneID() throws {
        let url = StoreEndpoint().url(for: id)
        #expect(url.absoluteString == "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=\(StoreEndpoint.prodversion)"
            + "&acceptformat=crx3&x=id%3D\(id)%26uc")
    }

    @Test func aBaseTakesTheSchemeHostAndPathPrefix() throws {
        let base = try #require(URL(string: "http://127.0.0.1:4010/store/"))
        #expect(StoreEndpoint(base: base).url(for: id).absoluteString
            == "http://127.0.0.1:4010/store/crx?response=redirect&prodversion=\(StoreEndpoint.prodversion)&acceptformat=crx3&x=id%3D\(id)%26uc")
        let bare = try #require(URL(string: "http://127.0.0.1:4010"))
        #expect(StoreEndpoint(base: bare).url(for: id).absoluteString.hasPrefix("http://127.0.0.1:4010/crx?response=redirect"))
    }

    @Test func onlyHTTPSPassesWithNoBase() throws {
        let google = StoreEndpoint()
        #expect(google.allows(try #require(URL(string: "https://clients2.googleusercontent.com/crx/blobs/x.crx"))))
        #expect(!google.allows(try #require(URL(string: "http://clients2.googleusercontent.com/crx/blobs/x.crx"))))
        #expect(!google.allows(try #require(URL(string: "file:///tmp/x.crx"))))
        #expect(!google.allows(try #require(URL(string: "data:text/plain,Cr24"))))
    }

    @Test func aBaseKeepsTheDownloadOnItsOwnServer() throws {
        let local = StoreEndpoint(base: URL(string: "http://127.0.0.1:4010/store/"))
        #expect(local.allows(try #require(URL(string: "http://127.0.0.1:4010/files/one.crx"))))
        #expect(!local.allows(try #require(URL(string: "https://example.com/one.crx"))))
        #expect(!local.allows(try #require(URL(string: "http://127.0.0.1:4011/files/one.crx"))))
        #expect(!local.allows(try #require(URL(string: "http://localhost:4010/files/one.crx"))))
        #expect(!local.allows(try #require(URL(string: "http://example.com/one.crx"))))
    }

    @Test func aStatusSaysWhatWentWrong() {
        #expect(StoreEndpoint.failure(status: 200) == nil)
        #expect(StoreEndpoint.failure(status: 204) == .noVersion)
        #expect(StoreEndpoint.failure(status: 404) == .notFound)
        #expect(StoreEndpoint.failure(status: 503) == .status(503))
        #expect(StoreEndpoint.failure(status: 302) == .status(302))
    }

    @Test func aDownloadStartsWithTheCRXMagic() {
        #expect(StoreEndpoint.packed(Data("Cr24".utf8) + Data([3, 0, 0, 0])))
        #expect(!StoreEndpoint.packed(Data("<!doctype html>".utf8)))
        #expect(!StoreEndpoint.packed(Data("Cr2".utf8)))
        #expect(!StoreEndpoint.packed(Data("PK".utf8) + Data([3, 4])))
    }

    @Test func aFailureCodeNeverHoldsWhatTheUserTyped() {
        #expect(StoreFailure.status(503).code == "status503")
        #expect(StoreFailure.file(.crx2).code == "crx2")
        #expect(StoreFailure.file(.crx2).said == PackedFailure.crx2.said)
        #expect(StoreFailure.notFound.code == "notFound")
    }

    @Test func permissionLinesDropRepeatsAndCutALongList() {
        #expect(StoreAsk.lines(hosts: [], everywhere: false, permissions: ["tabs", "webNavigation"]) == ["Read your browsing history"])
        #expect(StoreAsk.lines(hosts: ["b.example", "a.example"], everywhere: false, permissions: [])
            == ["Read and change your data on a.example", "Read and change your data on b.example"])
        #expect(StoreAsk.lines(hosts: ["", "a.example"], everywhere: false, permissions: []) == ["Read and change your data on a.example"])
        let many = (1...9).map { "site\($0).example" }
        #expect(StoreAsk.lines(hosts: many, everywhere: false, permissions: ["nativeMessaging"]) == [
            "Read and change your data on site1.example", "Read and change your data on site2.example",
            "Read and change your data on site3.example", "Read and change your data on 6 more sites",
            "Communicate with cooperating native applications",
        ])
    }

    @Test func permissionLinesFollowChromesRules() {
        // A manifest with only these permissions gets no line from Chrome, since none of them warn and a file:// site names no host.
        #expect(StoreAsk.lines(hosts: [""], everywhere: false, permissions: ["activeTab", "contextMenus", "scripting", "storage"]) == [])
        #expect(PermissionWarnings.lines(["storage", "clipboardWrite"], everywhere: false) == ["Modify data you copy and paste"])
        // AdGuard's manifest, where the all sites line stands for the history and blocking lines.
        let adguard = ["tabs", "webRequest", "webNavigation", "storage", "unlimitedStorage", "contextMenus", "cookies", "declarativeNetRequest",
                       "declarativeNetRequestFeedback", "scripting", "userScripts"]
        #expect(StoreAsk.lines(hosts: ["*"], everywhere: true, permissions: adguard) == ["Read and change all your data on all websites"])
        #expect(PermissionWarnings.lines(adguard, everywhere: false) == ["Read your browsing history", "Block content on any page"])
        #expect(PermissionWarnings.lines(["clipboardWrite", "clipboardRead", "notifications"], everywhere: false)
            == ["Display notifications", "Read and modify data you copy and paste"])
        #expect(PermissionWarnings.lines(["tabs", "sessions", "history"], everywhere: false) == ["Read and change your browsing history on all your signed-in devices"])
    }

    @Test func aRequestAsksOnlyWhenItsNewNamesMakeALine() {
        #expect(PermissionWarnings.request(["idle", "offscreen", "cookies"], holding: ["storage"]) == [])
        #expect(PermissionWarnings.request(["idle", "notifications"], holding: ["storage"]) == ["Display notifications"])
        // Chrome's request leaves hosts and held names out, so an all sites extension still asks for webNavigation, and tabs asks beside history.
        #expect(PermissionWarnings.request(["webNavigation"], holding: []) == ["Read your browsing history"])
        #expect(PermissionWarnings.request(["tabs"], holding: ["history"]) == ["Read your browsing history"])
        #expect(PermissionWarnings.request(["clipboardWrite"], holding: ["clipboardWrite"]) == [])
    }

    @Test func anUpdateAsksOnlyWhenItAddsALine() {
        #expect(PermissionWarnings.added(["tabs"], to: ["webNavigation"]) == [])
        #expect(PermissionWarnings.added(["nativeMessaging", "storage", "tabs"], to: ["nativeMessaging", "storage"]) == ["Read your browsing history"])
        #expect(PermissionWarnings.added(["clipboardRead"], to: ["clipboardWrite"]) == ["Read and modify data you copy and paste"])
    }

    @Test(arguments: [
        "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com/detail/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh/reviews?hl=en#top",
        "https://chrome.google.com/webstore/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
    ])
    func aStoreItemPageNamesItsExtension(_ page: String) throws {
        #expect(StoreEndpoint().item(on: try #require(URL(string: page))) == id)
    }

    @Test(arguments: [
        "http://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com/category/extensions",
        "https://chromewebstore.google.com/detail/ublock-origin-lite",
        "https://chrome.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://example.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "https://chromewebstore.google.com.example.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "http://127.0.0.1:4010/store/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
        "chrome://extensions",
        "about:blank",
    ])
    func anyOtherPageNamesNone(_ page: String) throws {
        #expect(StoreEndpoint().item(on: try #require(URL(string: page))) == nil)
    }

    @Test func aTestStoreCountsOnlyItsOwnItemPages() throws {
        let local = StoreEndpoint(base: URL(string: "http://127.0.0.1:4010/store/"))
        let item = { (page: String) in local.item(on: try #require(URL(string: page))) }
        #expect(try item("http://127.0.0.1:4010/store/detail/hush-stored/\(id)") == id)
        #expect(try item("http://127.0.0.1:4010/store/detail/\(id)?hl=en") == id)
        #expect(try item("http://127.0.0.1:4010/store/detail/hush-stored") == nil)
        #expect(try item("http://127.0.0.1:4010/detail/hush-stored/\(id)") == nil)
        #expect(try item("http://127.0.0.1:4010/store/other/detail/hush-stored/\(id)") == nil)
        #expect(try item("http://127.0.0.1:4011/store/detail/hush-stored/\(id)") == nil)
        #expect(try item("http://localhost:4010/store/detail/hush-stored/\(id)") == nil)
        #expect(try item("https://127.0.0.1:4010/store/detail/hush-stored/\(id)") == nil)
        #expect(try item("https://chromewebstore.google.com/detail/hush-stored/\(id)") == nil)
        let bare = StoreEndpoint(base: URL(string: "http://127.0.0.1:4010"))
        #expect(bare.item(on: try #require(URL(string: "http://127.0.0.1:4010/detail/hush-stored/\(id)"))) == id)
    }

    @Test func theOfferSaysWhatItsControlShows() {
        #expect(StoreOffer(id: id, installed: false, busy: false).state == .add)
        #expect(StoreOffer(id: id, installed: false, busy: true).state == .busy)
        #expect(StoreOffer(id: id, installed: true, busy: false).state == .added)
        #expect(StoreOffer(id: id, installed: true, busy: true).state == .added)
        #expect(StoreOffer.State.add.title == "Add to Hush")
        #expect(StoreOffer.State.busy.title == "Add to Hush")
        #expect(StoreOffer.State.added.title == "Added to Hush")
        #expect(StoreOffer.State.allCases.filter(\.acts) == [.add])
        #expect(StoreOffer(id: id, installed: true, busy: true, inPrivate: true).state == .privateWindow)
        #expect(StoreOffer(id: id, installed: false, busy: false, inPrivate: true).state == .privateWindow)
        #expect(StoreOffer.State.privateWindow.title == "Add From a Main Window")
        #expect(StoreOffer.State.privateWindow.tip == "A private window can't add an extension")
    }

    @Test func theStoreHomeStaysOffGoogleUnderATestBase() {
        #expect(StoreEndpoint().home.absoluteString == "https://chromewebstore.google.com/category/extensions")
        #expect(StoreEndpoint(base: URL(string: "http://127.0.0.1:4010/store/")).home.absoluteString == "http://127.0.0.1:4010/store/category/extensions")
    }

    @Test func everyPageOnTheStoresHostIsTheStore() {
        let google = StoreEndpoint()
        for page in ["https://chromewebstore.google.com/", "https://chromewebstore.google.com/detail/x/\(id)", "https://CHROMEWEBSTORE.google.com/category/extensions",
                     "https://chrome.google.com/webstore/detail/x/\(id)"] {
            #expect(google.isStore(URL(string: page)!), "\(page)")
        }
        for page in ["http://chromewebstore.google.com/", "https://example.com/detail/x/\(id)", "https://chrome.google.com/other", "https://google.com/webstore"] {
            #expect(!google.isStore(URL(string: page)!), "\(page)")
        }
        let local = StoreEndpoint(base: URL(string: "http://127.0.0.1:4010/store/"))
        #expect(local.isStore(URL(string: "http://127.0.0.1:4010/store/detail/x/\(id)")!))
        #expect(local.isStore(URL(string: "http://127.0.0.1:4010/anything")!))
        #expect(!local.isStore(URL(string: "http://127.0.0.1:4011/store/")!))
        #expect(!local.isStore(URL(string: "https://127.0.0.1:4010/store/")!))
        #expect(!local.isStore(URL(string: "https://chromewebstore.google.com/")!))
    }
}

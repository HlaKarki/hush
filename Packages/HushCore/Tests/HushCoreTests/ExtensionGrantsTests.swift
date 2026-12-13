import Foundation
import Testing
@testable import HushCore

@Suite struct ExtensionGrantsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let never = Date.distantFuture

    @Test func aFirstLoadGrantsWhatTheManifestAsksFor() {
        let made = ExtensionGrants.restored(nil, permissions: ["tabs", "storage"], optional: ["cookies"], sites: ["*://a.com/*"], asks: { _ in true }, allHosts: true, at: now)
        #expect(made.permissions == .init(granted: ["storage": never, "tabs": never], required: ["storage", "tabs"]))
        #expect(made.sites == .init(granted: ["*://a.com/*": never], required: ["*://a.com/*"]))
        #expect(made.allHosts == false)
    }

    @Test func aSavedOptionalGrantComesBackWithItsDate() {
        let later = now.addingTimeInterval(3600)
        let saved = ExtensionGrants(permissions: .init(granted: ["storage": never, "cookies": later], required: ["storage"]),
                                    sites: .init(granted: ["*://b.com/*": never]), allHosts: true)
        let made = ExtensionGrants.restored(saved, permissions: ["storage"], optional: ["cookies"], sites: [], asks: { $0 == "*://b.com/*" },
                                            allHosts: true, at: now)
        #expect(made.permissions.granted == ["storage": never, "cookies": later])
        #expect(made.sites.granted == ["*://b.com/*": never])
        #expect(made.allHosts)
    }

    @Test func accessToAllHostsGoesOnceAnUpdateStopsAskingForIt() {
        let saved = ExtensionGrants(sites: .init(granted: ["*://b.com/*": never]), allHosts: true)
        let made = ExtensionGrants.restored(saved, permissions: [], optional: [], sites: [], asks: { $0 == "*://b.com/*" }, allHosts: false, at: now)
        #expect(made.sites.granted == ["*://b.com/*": never])
        #expect(!made.allHosts)
        #expect(!ExtensionGrants.restored(ExtensionGrants(), permissions: [], optional: [], sites: [], asks: { _ in true }, allHosts: true, at: now).allHosts)
    }

    @Test func anExpiredGrantOrDenialStaysGone() {
        let saved = ExtensionGrants(permissions: .init(granted: ["cookies": now.addingTimeInterval(-1), "alarms": now.addingTimeInterval(60)],
                                                       denied: ["tabs": now, "webNavigation": never]),
                                    sites: .init(denied: ["*://c.com/*": now.addingTimeInterval(-5)]))
        let made = ExtensionGrants.restored(saved, permissions: [], optional: ["cookies", "alarms", "tabs", "webNavigation"], sites: [], asks: { _ in true }, allHosts: false, at: now)
        #expect(made.permissions.granted == ["alarms": now.addingTimeInterval(60)])
        #expect(made.permissions.denied == ["webNavigation": never])
        #expect(made.sites.denied.isEmpty)
    }

    @Test func aRequiredGrantTakenBackStaysTakenBack() {
        let saved = ExtensionGrants(permissions: .init(granted: ["storage": never], required: ["storage", "tabs"]),
                                    sites: .init(required: ["*://a.com/*"]))
        let made = ExtensionGrants.restored(saved, permissions: ["storage", "tabs"], optional: [], sites: ["*://a.com/*"], asks: { _ in false }, allHosts: false, at: now)
        #expect(made.permissions.granted == ["storage": never])
        #expect(made.sites.granted.isEmpty)
    }

    @Test func aRequiredOneAnUpdateAddsIsGrantedUnlessDenied() {
        let saved = ExtensionGrants(permissions: .init(granted: ["storage": never], denied: ["tabs": never], required: ["storage"]),
                                    sites: .init(required: ["*://a.com/*"]))
        let made = ExtensionGrants.restored(saved, permissions: ["storage", "alarms", "tabs"], optional: [], sites: ["*://a.com/*", "*://d.com/*"], asks: { _ in false }, allHosts: false, at: now)
        #expect(made.permissions.granted == ["storage": never, "alarms": never])
        #expect(made.permissions.denied == ["tabs": never])
        #expect(made.permissions.required == ["alarms", "storage", "tabs"])
        #expect(made.sites.granted == ["*://d.com/*": never])
    }

    @Test func aGrantOrDenialTheManifestNoLongerAsksForIsDropped() {
        let saved = ExtensionGrants(permissions: .init(granted: ["storage": never, "cookies": never, "tabs": never], denied: ["history": never, "alarms": never],
                                                       required: ["storage"]),
                                    sites: .init(granted: ["https://x.com/*": never, "https://y.com/*": never], denied: ["https://z.com/*": never]))
        let made = ExtensionGrants.restored(saved, permissions: ["storage"], optional: ["cookies", "alarms"], sites: [],
                                            asks: { $0 == "https://x.com/*" }, allHosts: false, at: now)
        #expect(made.permissions.granted == ["storage": never, "cookies": never])
        #expect(made.permissions.denied == ["alarms": never])
        #expect(made.sites.granted == ["https://x.com/*": never])
        #expect(made.sites.denied.isEmpty)
    }

    @Test func aRecordHushCantReadCostsOnlyItsOwnExtension() throws {
        let kept = ExtensionGrants(permissions: .init(granted: ["cookies": now], required: ["storage"]))
        let good = String(decoding: try JSONEncoder().encode(kept), as: UTF8.self)
        let read = try #require(ExtensionGrants.file(Data(#"{"a": \#(good), "b": {"permissions": 7}, "c": null}"#.utf8)))
        #expect(read.kept == ["a": kept])
        #expect(read.unreadable == ["b", "c"])
        #expect(ExtensionGrants.file(Data("{ not json".utf8)) == nil)
        #expect(ExtensionGrants.file(Data("[1]".utf8)) == nil)
    }

    @Test func aSavedFileReadsBackTheSame() throws {
        let saved = ["abc": ExtensionGrants(permissions: .init(granted: ["cookies": now], required: ["storage"]), sites: .init(), allHosts: false)]
        let data = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode([String: ExtensionGrants].self, from: data) == saved)
    }

    @Test func aPrivateGrantStaysOutOfTheSavedCopy() {
        let saved = ExtensionGrants(permissions: .init(granted: ["storage": never, "bookmarks": never, "cookies": now], denied: ["tabs": never], required: ["storage"]),
                                    sites: .init(granted: ["*://a.com/*": never, "*://b.com/*": never], denied: ["*://c.com/*": never], required: ["*://a.com/*"]), allHosts: true)
        let kept = saved.leaving(permissions: ["bookmarks", "alarms"], sites: ["*://b.com/*"])
        #expect(kept.permissions.granted == ["storage": never, "cookies": now])
        #expect(kept.sites.granted == ["*://a.com/*": never])
        #expect(kept.permissions.denied == saved.permissions.denied)
        #expect(kept.sites.denied == saved.sites.denied)
        #expect(kept.permissions.required == ["storage"])
        #expect(kept.allHosts)
        #expect(saved.leaving(permissions: [], sites: []) == saved)
    }
}

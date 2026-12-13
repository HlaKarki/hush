import Testing
import HushCore

@Suite struct StoreProgressTests {
    @Test func aKnownTotalCountsWholePercentsNeverPast100() {
        #expect(StoreProgress(received: 430, total: 1000).title == "Adding 43%")
        #expect(StoreProgress(received: 0, total: 1000).title == "Adding 0%")
        #expect(StoreProgress(received: 1999, total: 2000).title == "Adding 99%")
        #expect(StoreProgress(received: 1500, total: 1000).title == "Adding 100%")
    }

    @Test func noTotalCountsBytes() {
        #expect(StoreProgress(received: 1_234_567, total: nil).title == "Adding 1.2 MB")
        #expect(StoreProgress(received: 1_000_000, total: nil).title == "Adding 1.0 MB")
        #expect(StoreProgress(received: 340_000, total: nil).title == "Adding 340 KB")
        #expect(StoreProgress(received: 999_999, total: nil).title == "Adding 999 KB")
        #expect(StoreProgress(received: 0, total: nil).title == "Adding")
        #expect(StoreProgress(received: 5_000_000, total: 0).title == "Adding 5.0 MB")
    }
}

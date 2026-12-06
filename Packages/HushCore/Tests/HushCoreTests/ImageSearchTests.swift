import Foundation
import Testing
@testable import HushCore

@Suite struct ImageSearchTests {
    @Test func anImageAddressWithItsOwnQueryComesBackWhole() throws {
        let image = try #require(URL(string: "https://cdn.example.com/a b.png?w=200&h=100#top"))
        let search = try #require(ImageSearch.url(for: image))
        #expect(search.absoluteString == "https://lens.google.com/uploadbyurl?url=https%3A%2F%2Fcdn.example.com%2Fa%2520b.png%3Fw%3D200%26h%3D100%23top")
        let parts = try #require(URLComponents(url: search, resolvingAgainstBaseURL: false))
        #expect(parts.queryItems == [URLQueryItem(name: "url", value: image.absoluteString)])
    }
}

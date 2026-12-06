import Foundation
import Testing
import HushCore

@Suite struct LoadFailureTests {
    private func url(_ code: Int) -> LoadFailure? { LoadFailure.cause(domain: NSURLErrorDomain, code: code) }

    @Test func aNameThatDoesNotResolveIsItsOwnCause() {
        #expect(url(NSURLErrorCannotFindHost) == .unknownName)
        #expect(url(NSURLErrorDNSLookupFailed) == .unknownName)
    }

    @Test func aMacWithNoNetworkIsOffline() {
        #expect(url(NSURLErrorNotConnectedToInternet) == .offline)
        #expect(url(NSURLErrorDataNotAllowed) == .offline)
        #expect(url(NSURLErrorInternationalRoamingOff) == .offline)
    }

    @Test func aRefusedOrDroppedConnectionIsOneCause() {
        #expect(url(NSURLErrorCannotConnectToHost) == .noConnection)
        #expect(url(NSURLErrorNetworkConnectionLost) == .noConnection)
    }

    @Test func aLoadThatRanOutOfTimeTimedOut() {
        #expect(url(NSURLErrorTimedOut) == .timedOut)
    }

    @Test func aFileThatIsGoneIsItsOwnCause() {
        #expect(url(NSURLErrorFileDoesNotExist) == .noFile)
        #expect(url(NSURLErrorNoPermissionsToReadFile) == .other)
    }

    @Test func everyOtherFailureGetsTheGeneralCause() {
        #expect(url(NSURLErrorAppTransportSecurityRequiresSecureConnection) == .other)
        #expect(url(NSURLErrorSecureConnectionFailed) == .other)
        #expect(url(NSURLErrorUnsupportedURL) == .other)
        #expect(LoadFailure.cause(domain: NSPOSIXErrorDomain, code: 54) == .other)
        #expect(LoadFailure.cause(domain: "WebKitErrorDomain", code: 101) == .other)
        #expect(LoadFailure.cause(domain: "WebKitErrorDomain", code: 103) == .other)
    }

    @Test func aLoadThatWasStoppedOrTakenOverShowsNoPage() {
        #expect(url(NSURLErrorCancelled) == nil)
        #expect(url(NSURLErrorUserCancelledAuthentication) == nil)
        #expect(LoadFailure.cause(domain: "WebKitErrorDomain", code: 102) == nil)
        #expect(LoadFailure.cause(domain: "WebKitErrorDomain", code: 204) == nil)
    }

    @Test func noSentenceShowsACodeOrASeparator() {
        for cause in LoadFailure.allCases {
            #expect(!cause.sentence.isEmpty)
            #expect(cause.sentence.rangeOfCharacter(from: .decimalDigits) == nil)
            for mark in ["—", "–", "--", "·", "NSURL"] { #expect(!cause.sentence.contains(mark)) }
        }
    }
}

import Foundation

// Why a page's load failed, in the words Hush's own page for it shows.
public enum LoadFailure: String, CaseIterable, Sendable {
    case unknownName, offline, noConnection, timedOut, noFile, other

    // WebKit also reports a stopped load, a download and a file a plug-in takes as failures, so those give no cause.
    public static func cause(domain: String, code: Int) -> LoadFailure? {
        if domain == "WebKitErrorDomain" { return [102, 203, 204].contains(code) ? nil : .other }
        guard domain == NSURLErrorDomain else { return .other }
        switch code {
        case NSURLErrorCancelled, NSURLErrorUserCancelledAuthentication: return nil
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return .unknownName
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff: return .offline
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: return .noConnection
        case NSURLErrorTimedOut: return .timedOut
        case NSURLErrorFileDoesNotExist: return .noFile
        default: return .other
        }
    }

    public var sentence: String {
        switch self {
        case .unknownName: "Hush couldn't find this site, so check the address for a typo."
        case .offline: "Your Mac isn't connected to the internet."
        case .noConnection: "The site refused the connection or dropped it before it answered."
        case .timedOut: "The site took too long to answer."
        case .noFile: "Hush couldn't find this file, so it may have moved or been deleted."
        case .other: "Something stopped this page from loading."
        }
    }
}

// What Claude is doing in a tab that an Ask Claude chat lent: reading it, acting in it in view, waiting on the user's OK, or
// waiting until the user hands it back.
public enum TabDrive: Equatable, Sendable {
    case reading
    case driving
    case asking(String)
    case taken

    public enum Refusal: Error, Equatable, Sendable {
        case readOnly
        case otherChat
        case waiting(String)
        case takenOver
    }

    public var glows: Bool {
        switch self {
        case .driving, .asking: true
        case .reading, .taken: false
        }
    }

    // It shows from Claude's first act, so a question that only reads the page changes nothing the user sees.
    public var hasPill: Bool { self != .reading }

    public var isUsers: Bool {
        switch self {
        case .asking, .taken: true
        case .reading, .driving: false
        }
    }

    // The user clicks the outlined control to give the OK, so there is nothing to take over while one waits.
    public var takenOver: TabDrive { self == .driving ? .taken : self }

    public var handedBack: TabDrive { self == .taken ? .driving : self }

    public var answered: TabDrive {
        if case .asking = self { return .driving }
        return self
    }

    // The user's Allow Claude to Act lets any agent act, and a chat acts only in the tab it lent, during its own turn.
    public static func act(_ drive: TabDrive, allowed: Bool, driver: String?, caller: String?) -> Result<TabDrive, Refusal> {
        guard let driver, caller == driver else {
            if allowed { return .success(drive) }
            return .failure(driver == nil ? .readOnly : .otherChat)
        }
        switch drive {
        case .reading, .driving: return .success(.driving)
        case .asking(let summary): return .failure(.waiting(summary))
        case .taken: return .failure(.takenOver)
        }
    }

    // The agent outlines the control before it asks, so only a chat that already drives the tab gets to ask.
    public static func ask(_ drive: TabDrive, _ summary: String, driver: String?, caller: String?) -> Result<TabDrive, Refusal> {
        guard let driver else { return .failure(.readOnly) }
        guard caller == driver else { return .failure(.otherChat) }
        switch drive {
        case .driving: return .success(.asking(summary))
        case .asking(let current): return current == summary ? .success(drive) : .failure(.waiting(current))
        case .reading: return .failure(.readOnly)
        case .taken: return .failure(.takenOver)
        }
    }
}

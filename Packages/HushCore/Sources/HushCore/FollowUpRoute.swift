// Where a reply or a Try Again goes. A chat whose tab closed can still go on, since the shown page takes its place.
public enum FollowUpRoute: Equatable, Sendable {
    case origin
    // The tab is open but its Space hasn't opened this launch, so Hush shows it first and sends once its page is there.
    case showFirst
    // The tab is closed, so the reply goes to the shown tab and the chat moves there.
    case shown
    case none

    public static func of(tabOpen: Bool, lendable: Bool, pageShown: Bool, alreadyShown: Bool) -> FollowUpRoute {
        guard tabOpen else { return pageShown ? .shown : .none }
        if lendable { return .origin }
        return alreadyShown ? .none : .showFirst
    }
}

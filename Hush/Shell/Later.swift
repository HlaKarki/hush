import AppKit

// An overlay built at its first show, since a hidden one still costs memory and launch time.
final class Later<V: NSView> {
    // A hidden marker holds the overlay's place among its siblings, so a late build stacks where an early one did.
    let slot = NSView()
    private(set) var made: V?
    private let make: () -> V
    private let placed: (V) -> Void

    init(_ make: @escaping () -> V, placed: @escaping (V) -> Void = { _ in }) {
        self.make = make
        self.placed = placed
        slot.isHidden = true
    }

    var view: V {
        if let made { return made }
        let view = make()
        made = view
        slot.superview?.addSubview(view, positioned: .above, relativeTo: slot)
        placed(view)
        return view
    }
}

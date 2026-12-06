import CoreGraphics

// Every button has to stay within reach in a narrow toolbar, so the extension icons give way first and then the address.
public struct ToolbarLayout: Equatable {
    public static let height: CGFloat = 46
    private static let addressFloor: CGFloat = 160
    private static let titleFloor: CGFloat = 48
    // The buttons, the address pill and Ask Claude share one height, so they line up on one row.
    private static let control: CGFloat = 30
    private static let top = (height - control) / 2

    public struct Marker {
        public let full: CGFloat
        public let compact: CGFloat
        public let height: CGFloat

        public init(full: CGFloat, compact: CGFloat, height: CGFloat) {
            self.full = full
            self.compact = compact
            self.height = height
        }
    }

    public let toggle: CGRect
    public let back: CGRect
    public let forward: CGRect
    public let reload: CGRect
    public let ask: CGRect
    public let extensions: CGRect?
    public let pill: CGRect
    // The marker, the field and the badges are in the pill's own coordinates.
    public let insecure: CGRect?
    public let insecureCompact: Bool
    public let field: CGRect
    public let title: CGRect?
    public let zoom: CGRect?
    public let store: CGRect?
    public let storeCompact: Bool

    // `lead` is the room the traffic lights take, `extensions` the width every pinned icon needs, `extensionsFloor` the puzzle button's width
    // and `host` the width of the address's text when a page title follows it.
    public init(width: CGFloat, lead: CGFloat, extensions wanted: CGFloat, extensionsFloor: CGFloat, insecure marker: Marker?,
                zoom: CGSize?, store offer: Marker? = nil, fieldHeight: CGFloat, host: CGFloat?) {
        let control = Self.control
        let button = { (place: Int) in CGRect(x: lead + 6 + CGFloat(place) * 34, y: Self.top, width: 30, height: control) }
        toggle = button(0)
        back = button(1)
        forward = button(2)
        reload = button(3)
        let left = reload.maxX + 8
        ask = CGRect(x: width - 4 - 30, y: Self.top, width: 30, height: control)
        var right = ask.minX - 6
        let room = right - left
        if wanted > 0, room >= extensionsFloor {
            let share = min(wanted, max(room - 6 - Self.addressFloor, min(wanted, extensionsFloor)))
            extensions = CGRect(x: right - share, y: (Self.height - 32) / 2, width: share, height: 32)
            right -= share + 6
        } else {
            extensions = nil
        }
        pill = CGRect(x: left, y: Self.top, width: max(0, right - left), height: control)

        var edge = pill.width - 6
        let badge = { (size: CGSize?) -> CGRect? in
            guard let size else { return nil }
            edge -= size.width
            defer { edge -= 4 }
            return CGRect(x: edge, y: (control - size.height) / 2, width: size.width, height: size.height)
        }
        self.zoom = badge(zoom)
        // The address needs 96 pt here too, so a store offer that would leave less keeps its icon and drops its words.
        let tight = offer.map { edge - $0.full - 4 - 4 - 8 < 96 } ?? false
        store = badge(offer.map { CGSize(width: tight ? $0.compact : $0.full, height: $0.height) })
        storeCompact = tight
        var start: CGFloat = 8
        if let marker {
            // The address needs 96 pt to show a site's name, so a marker that would leave less keeps its lock and drops its words.
            let compact = edge - 4 - (6 + marker.full + 4) < 96
            let shown = compact ? marker.compact : marker.full
            insecure = CGRect(x: 6, y: (control - marker.height) / 2, width: shown, height: marker.height)
            insecureCompact = compact
            start = 6 + shown + 4
        } else {
            insecure = nil
            insecureCompact = false
        }
        let text = CGRect(x: start, y: (control - fieldHeight) / 2, width: max(0, edge - 4 - start), height: fieldHeight)
        field = text
        // A text field draws its text 2 pt in, so the title's label starts 2 pt past the host's last letter and its text a space past it.
        if let host, text.maxX - (text.minX + host + 4) >= Self.titleFloor {
            title = CGRect(x: text.minX + host + 4, y: text.minY, width: text.maxX - (text.minX + host + 4), height: fieldHeight)
        } else {
            title = nil
        }
    }
}

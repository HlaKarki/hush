import CoreGraphics

public enum ScreenBarFit {
    public enum Piece: CaseIterable, Hashable, Sendable { case agent, fit, rotate, fields, done }

    public struct Layout: Equatable, Sendable {
        public var listX: CGFloat
        public var listWidth: CGFloat
        public var spans: [Piece: ClosedRange<CGFloat>]
        public var shown: Set<Piece> { Set(spans.keys) }
    }

    public static let gap: CGFloat = 8
    public static let listWidth: CGFloat = 124
    public static let listFloor: CGFloat = 40
    public static let fieldsWidth: CGFloat = 54 + 14 + 54
    public static let rotateWidth: CGFloat = 24
    public static let fitWidth: CGFloat = 74
    public static let doneWidth: CGFloat = 56
    public static let side: CGFloat = 8

    // A bar too narrow for every piece drops them from the right, and the size list takes whatever room is left.
    public static func place(width: CGFloat, agent: CGFloat) -> Layout {
        func size(_ piece: Piece) -> CGFloat {
            switch piece {
            case .agent: gap * 2 + agent
            case .fit: gap + fitWidth
            case .rotate: gap + rotateWidth
            case .fields: gap + fieldsWidth
            case .done: gap + doneWidth
            }
        }
        var shown = Set(Piece.allCases)
        func rest() -> CGFloat { shown.reduce(0) { $0 + size($1) } }
        for piece in Piece.allCases where listWidth + rest() > width - side * 2 { shown.remove(piece) }
        let list = min(listWidth, max(width - side * 2 - rest(), listFloor))
        var x = max((width - list - rest()) / 2, side)
        var layout = Layout(listX: x, listWidth: list, spans: [:])
        x += list
        for piece in [Piece.fields, .rotate, .fit, .agent, .done] where shown.contains(piece) {
            let start = x + (piece == .agent ? gap * 2 : gap)
            let end = start + (piece == .agent ? agent : pieceWidth(piece))
            layout.spans[piece] = start...end
            x = end
        }
        return layout
    }

    private static func pieceWidth(_ piece: Piece) -> CGFloat {
        switch piece {
        case .fields: fieldsWidth
        case .rotate: rotateWidth
        case .fit: fitWidth
        case .done: doneWidth
        case .agent: 0
        }
    }
}

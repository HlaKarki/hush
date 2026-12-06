public enum QuestionRecall {
    // A recall in progress: the question it shows, by place in the list of distinct asks, and what the user had typed before it began.
    public struct Recall: Equatable, Sendable {
        public var at: Int
        public var kept: String

        public init(at: Int, kept: String) {
            self.at = at
            self.kept = kept
        }
    }

    // nil leaves the key to the field. Text that no longer matches the recalled question is the user's again, so Up starts over from it.
    public static func step(_ questions: [String], typed: String, recall: Recall?, up: Bool) -> (text: String, recall: Recall?)? {
        let asked = questions.enumerated().filter { $0.offset == 0 || questions[$0.offset - 1] != $0.element }.map(\.element)
        guard !asked.isEmpty else { return nil }
        guard let recall, asked.indices.contains(recall.at), asked[recall.at] == typed else {
            guard up else { return nil }
            let at = asked.count - 1
            return (asked[at], Recall(at: at, kept: typed))
        }
        if up {
            let at = max(recall.at - 1, 0)
            return (asked[at], Recall(at: at, kept: recall.kept))
        }
        let at = recall.at + 1
        guard at < asked.count else { return (recall.kept, nil) }
        return (asked[at], Recall(at: at, kept: recall.kept))
    }
}

// Seconds, except the counts entries, text, frames, samples and kept.
public enum TraceLimits {
    public static let stall = 0.030
    public static let late = 0.050
    public static let logged = 0.100
    public static let saves = 0.400
    public static let hang = 3.0
    public static let saveGap = 600.0
    public static let window = 180.0
    public static let entries = 4000
    public static let text = 300
    public static let host = 253
    public static let frames = 48
    public static let sampleEvery = 0.030
    public static let samples = 20
    public static let kept = 30
    public static let stale = 30.0
}

public struct TraceEntry: Sendable, Equatable {
    public var at: Double
    public var what: What

    public init(at: Double, what: What) {
        self.at = at
        self.what = what
    }

    public enum Phase: String, Sendable { case events, work, drawing }
    public enum RunState: String, Sendable { case running, waiting, other }
    public enum Place: String, Sendable { case tab, `private`, task, lent, little, other }

    // Milliseconds from the page's own navigation timing.
    public struct PageTiming: Sendable, Equatable {
        public var before, server, dom, loaded: Double?
        public var kind: String?
        public var redirects: Double?
        public var hidden: Bool

        public init(before: Double? = nil, server: Double? = nil, dom: Double? = nil, loaded: Double? = nil, kind: String? = nil,
                    redirects: Double? = nil, hidden: Bool = false) {
            self.before = before
            self.server = server
            self.dom = dom
            self.loaded = loaded
            self.kind = kind
            self.redirects = redirects
            self.hidden = hidden
        }
    }

    public enum LoadStep: Sendable, Equatable {
        case start(place: Place, host: String?)
        case commit(ms: Double, pid: Int32?, host: String? = nil)
        case paint(ms: Double)
        case finish(ms: Double, timing: PageTiming?)
        case fail(ms: Double, code: String)
    }

    public enum ProcessChange: Sendable, Equatable { case started, ended(reason: String) }

    public enum What: Sendable, Equatable {
        case log(String)
        case stall(began: Double, ms: Double, phase: Phase)
        // after is in ms, and cpu is the share 0...1 of the time since the watch last looked.
        case sample(began: Double, after: Double, state: RunState, cpu: Double?, frames: [UInt])
        case late(event: String, ms: Double)
        case command(String)
        case load(id: Int, step: LoadStep)
        case process(pid: Int32, change: ProcessChange)
        case mark(String)
    }
}

public struct TraceCounts: Sendable, Equatable {
    static let edges: [Double] = [30, 50, 100, 250]

    public var stalls: [Int]
    public var late: Int
    public var loads: Int

    public init(stalls: [Int] = [0, 0, 0, 0], late: Int = 0, loads: Int = 0) {
        self.stalls = stalls
        self.late = late
        self.loads = loads
    }

    mutating func add(_ what: TraceEntry.What) {
        switch what {
        case .stall(_, let ms, _): if let bucket = Self.edges.lastIndex(where: { ms >= $0 }) { stalls[bucket] += 1 }
        case .late: late += 1
        case .load(_, .start): loads += 1
        default: break
        }
    }
}

public struct TraceRing: Sendable {
    public private(set) var counts = TraceCounts()
    public private(set) var lost: Double?
    private var entries: [TraceEntry] = []
    private var next = 0
    private let capacity: Int
    private let text: Int
    private let home: String?

    public init(capacity: Int = TraceLimits.entries, text: Int = TraceLimits.text, home: String? = nil) {
        self.capacity = capacity
        self.text = text
        self.home = home
        entries.reserveCapacity(capacity)
    }

    public var count: Int { entries.count }

    public mutating func add(_ entry: TraceEntry) {
        var entry = entry
        entry.what = fitted(entry.what)
        counts.add(entry.what)
        if entries.count < capacity {
            entries.append(entry)
        } else {
            lost = Swift.max(lost ?? -.infinity, entries[next].at)
            entries[next] = entry
        }
        next = (next + 1) % capacity
    }

    // A page chooses some of this text, so every string an entry holds has a limit and the ring's size has one too.
    private func fitted(_ what: TraceEntry.What) -> TraceEntry.What {
        let cut = { TraceText.cut($0, to: text) }
        switch what {
        case .log(let line): return .log(cut(TraceText.safe(TraceText.cut(line, to: text * 8), home: home)))
        case .mark(let line): return .mark(cut(TraceText.safe(TraceText.cut(line, to: text * 8), home: home)))
        case .command(let name): return .command(cut(name))
        case .late(let event, let ms): return .late(event: cut(event), ms: ms)
        case .load(let id, .start(let place, let host?)): return .load(id: id, step: .start(place: place, host: TraceText.cut(host, to: TraceLimits.host)))
        case .load(let id, .commit(let ms, let pid, let host?)): return .load(id: id, step: .commit(ms: ms, pid: pid, host: TraceText.cut(host, to: TraceLimits.host)))
        case .load(let id, .fail(let ms, let code)): return .load(id: id, step: .fail(ms: ms, code: cut(code)))
        case .load(let id, .finish(let ms, var timing?)):
            timing.kind = timing.kind.map(cut)
            return .load(id: id, step: .finish(ms: ms, timing: timing))
        case .process(let pid, .ended(let reason)): return .process(pid: pid, change: .ended(reason: cut(reason)))
        default: return what
        }
    }

    public func since(_ at: Double) -> [TraceEntry] {
        Array(entries[next...] + entries[..<next]).since(at)
    }
}

extension [TraceEntry] {
    // A stall's entry lands when it ends, so the samples it took before `at` come along and a report holds the whole stall.
    public func since(_ at: Double) -> [TraceEntry] {
        var stalls = Set<Double>()
        for entry in self where entry.at >= at {
            if case .stall(let began, _, _) = entry.what, began < at { stalls.insert(began) }
        }
        return filter { entry in
            guard entry.at < at else { return true }
            guard case .sample(let began, _, _, _, _) = entry.what else { return false }
            return stalls.contains(began)
        }
    }
}

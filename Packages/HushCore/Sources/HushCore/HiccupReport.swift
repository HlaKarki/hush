import Foundation

public enum HiccupReport {
    public struct System: Sendable, Equatable {
        public var load: [Double]
        public var cores: Int
        public var thermal: String
        public var lowPower: Bool
        public var hz: Double?
        public var up: Double
        public var pages: Int?
        public var live: Int?

        public init(load: [Double], cores: Int, thermal: String, lowPower: Bool, hz: Double?, up: Double, pages: Int?, live: Int?) {
            self.load = load
            self.cores = cores
            self.thermal = thermal
            self.lowPower = lowPower
            self.hz = hz
            self.up = up
            self.pages = pages
            self.live = live
        }
    }

    public static func json(
        entries: [TraceEntry], now: Double, saved: Date, reason: String, commit: String?,
        window: Double = TraceLimits.window, lost: Double? = nil, system: System, counts: TraceCounts, awake: Double,
        name: (UInt) -> String
    ) -> JSON {
        let items = timeline(entries, now: now, window: window)
        let covers = covers(now: now, window: window, lost: lost)
        return object([
            "version": 1,
            "saved": .string(saved.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))),
            "reason": .string(reason),
            "commit": commit.map(JSON.string),
            "window": .number(window),
            "covers": .number(round(covers, 1)),
            "system": object([
                "load": .array(system.load.map { .number(round($0, 1)) }),
                "cores": JSON(system.cores),
                "thermal": .string(system.thermal),
                "lowPower": .bool(system.lowPower),
                "hz": system.hz.map(JSON.number),
                "up": .number(round(system.up, 1)),
                "pages": system.pages.map { JSON($0) },
                "live": system.live.map { JSON($0) },
            ]),
            "counts": [
                "stalls": .object(Dictionary(uniqueKeysWithValues: zip(TraceCounts.edges, counts.stalls).map { (String(Int($0)), JSON($1)) })),
                "late": JSON(counts.late),
                "loads": JSON(counts.loads),
                "awake": .number(round(awake, 1)),
            ],
            "summary": .array(summary(items, window: window, covers: covers, system: system, name: name).map(JSON.string)),
            "entries": .array(items.map { json($0, now: now, name: name) }),
        ])
    }

    public static func summary(entries: [TraceEntry], now: Double, window: Double = TraceLimits.window, lost: Double? = nil, system: System, name: (UInt) -> String) -> [String] {
        summary(timeline(entries, now: now, window: window), window: window, covers: covers(now: now, window: window, lost: lost), system: system, name: name)
    }

    // The ring drops its oldest entries when it fills, so a report reaches back only to the newest one it dropped.
    static func covers(now: Double, window: Double, lost: Double?) -> Double {
        lost.map { min(window, now - $0) } ?? window
    }

    public static func line(ms: Double, phase: TraceEntry.Phase, samples: [[String]]) -> String {
        "stall: the main thread held \(held(ms, phase, place(samples)))"
    }

    public static func fileName(saved: Date, reason: String, zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyyMMdd-HHmmss"
        return "\(format.string(from: saved))-\(reason).json"
    }

    // A name carries local time, which moves back with the clock or a time zone, so the order comes from when each file was saved.
    // The reports the user asked for have their own keep, so the ones Hush saves by itself can't push them out.
    public static func stale(_ files: [(name: String, saved: Date)], new: String, keep: Int = TraceLimits.kept) -> [String] {
        let asked = { (name: String) in name.hasSuffix("-asked.json") }
        let old = files.filter { $0.name != new && $0.name.wholeMatch(of: /\d{8}-\d{6}-.+\.json/) != nil }
            .sorted { ($0.saved, $0.name) < ($1.saved, $1.name) }.map(\.name)
        return [true, false].flatMap { group in old.filter { asked($0) == group }.dropLast(max(0, keep - (asked(new) == group ? 1 : 0))) }
    }

    public static func lateMs(made: Double, handled: Double) -> Double? {
        let gap = handled - made
        return gap >= TraceLimits.late && gap <= TraceLimits.stale ? gap * 1000 : nil
    }
}

public struct HiccupSaves: Sendable {
    private var last: Double?

    public init() {}

    public mutating func due(ms: Double, at now: Double) -> Bool {
        guard ms / 1000 >= TraceLimits.saves, last.map({ now - $0 >= TraceLimits.saveGap }) ?? true else { return false }
        last = now
        return true
    }
}

extension HiccupReport {
    struct Sample {
        var after: Double
        var state: TraceEntry.RunState
        var cpu: Double?
        var frames: [UInt]
    }

    struct Stall {
        var began: Double
        var ms: Double
        var phase: TraceEntry.Phase?
        var samples: [Sample]
    }

    enum Item {
        case stall(Stall)
        case other(TraceEntry)

        var start: Double {
            switch self {
            case .stall(let stall): stall.began
            case .other(let entry): entry.at
            }
        }
    }

    static func timeline(_ entries: [TraceEntry], now: Double, window: Double) -> [Item] {
        let kept = entries.since(now - window)
        var samples: [Double: [Sample]] = [:]
        for case .sample(let began, let after, let state, let cpu, let frames) in kept.map(\.what) {
            samples[began, default: []].append(Sample(after: after, state: state, cpu: cpu, frames: frames))
        }
        samples = samples.mapValues { $0.sorted { $0.after < $1.after } }
        var items: [Item] = []
        for entry in kept {
            switch entry.what {
            case .sample: continue
            case .stall(let began, let ms, let phase):
                items.append(.stall(Stall(began: began, ms: ms, phase: phase, samples: samples.removeValue(forKey: began) ?? [])))
            default: items.append(.other(entry))
            }
        }
        items += samples.map { began, taken in .stall(Stall(began: began, ms: (now - began) * 1000, phase: nil, samples: taken)) }
        return items.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    static func summary(_ items: [Item], window: Double, covers: Double, system: System, name: (UInt) -> String) -> [String] {
        var stalls: [Stall] = []
        var lates: [(event: String, ms: Double)] = []
        var hosts: [Int: String] = [:]
        var landed: [Int: String] = [:]
        var commits: [Int: Double] = [:]
        var slowest: (id: Int, ms: Double, timing: TraceEntry.PageTiming?)?
        var fails = 0
        for item in items {
            switch item {
            case .stall(let stall) where stall.ms >= TraceLimits.logged * 1000: stalls.append(stall)
            case .stall: break
            case .other(let entry):
                switch entry.what {
                case .late(let event, let ms): lates.append((event, ms))
                case .load(let id, .start(_, let host?)): hosts[id] = host
                case .load(let id, .commit(let ms, _, let host)):
                    commits[id] = ms
                    landed[id] = host
                case .load(let id, .finish(let ms, let timing)) where ms > 1000 && ms > slowest?.ms ?? 0: slowest = (id, ms, timing)
                case .load(_, .fail): fails += 1
                default: break
                }
            }
        }

        let logged = Int(TraceLimits.logged * 1000)
        var lines: [String] = []
        if let longest = stalls.max(by: { $0.ms < $1.ms }) {
            let place = place(longest.samples.map { $0.frames.map(name) })
            let lead = stalls.count == 1 ? "It" : "The longest"
            lines.append("\(many(stalls.count, "stall")) of \(logged) ms or more. \(lead) held the main thread \(held(longest.ms, longest.phase, place)).")
        }
        if let worst = lates.max(by: { $0.ms < $1.ms }) {
            let lead = lates.count == 1 ? "It was" : "The worst was"
            lines.append("\(many(lates.count, "input")) came late. \(lead) a \(worst.event) handled \(Int(worst.ms.rounded())) ms after it was made.")
        }
        if let slowest {
            let hidden = slowest.timing?.hidden == true
            let split = hidden ? [commits[slowest.id].map { "\(seconds($0)) until the page committed" }].compactMap { $0 } : [
                slowest.timing?.redirects.map { "\(seconds($0)) in redirects" },
                slowest.timing?.before.map { "\(seconds($0)) before the request left" },
                slowest.timing?.server.map { "\(seconds($0)) waiting for the server" },
            ].compactMap { $0 }
            let first = hosts[slowest.id]
            var took = "\(landed[slowest.id] ?? first ?? "A page") took \(seconds(slowest.ms)) to load"
            if let first, landed[slowest.id] != nil { took += " after a redirect from \(first)" }
            var line = split.isEmpty ? "\(took)." : "\(took): \(split.joined(separator: ", "))."
            if hidden { line += " The page hides how that time splits after a redirect to another scheme, host or port." }
            lines.append(line)
        }
        if fails > 0 { lines.append("\(many(fails, "load")) failed.") }
        let quiet = lines.isEmpty

        if let load = system.load.first, load > Double(system.cores) {
            lines.append("The Mac was busy: load \(String(format: "%.1f", load)) on \(system.cores) cores.")
        }
        if system.thermal != "nominal" {
            lines.append("The Mac's thermal state was \(system.thermal), so macOS may have slowed Hush down.")
        }
        if system.lowPower { lines.append("Low Power Mode was on, so the Mac ran slower than usual.") }
        if quiet {
            lines.append("Nothing in the last \(Int(covers)) s went over the limits: no stall of \(logged) ms or more, no late input, no load over 1 s and no failed load.")
        }
        if covers < window { lines.append("The trace filled up, so this report reaches back only \(Int(covers)) s.") }
        return lines
    }

    static func held(_ ms: Double, _ phase: TraceEntry.Phase?, _ place: String?) -> String {
        let doing = switch phase {
        case .events: " while handling an event"
        case .drawing: " while drawing"
        case .work: ""
        case nil: " and still held it when this report was saved"
        }
        let ms = Int(ms.rounded())
        guard let place else { return "\(ms) ms\(doing), and no stack was taken" }
        return "\(ms) ms in \(place)\(doing.isEmpty ? "" : ",")\(doing)"
    }

    // A stall's place is where most of its samples were, and the earliest of those on a tie.
    static func place(_ samples: [[String]]) -> String? {
        let places = samples.compactMap(place(in:))
        let counts = Dictionary(places.map { ($0, 1) }, uniquingKeysWith: +)
        return places.max { counts[$0]! < counts[$1]! }
    }

    static func place(in frames: [String]) -> String? {
        let above = frames.prefix { !FrameName.runLoop($0) }
        guard let frame = above.first(where: { $0.hasPrefix("Hush ") && !FrameName.made($0) }).map({ String($0.dropFirst(5)) })
            ?? above.first(where: FrameName.named) ?? frames.first else { return nil }
        return frame.range(of: " + ", options: .backwards).map { String(frame[..<$0.lowerBound]) } ?? frame
    }

    static func many(_ count: Int, _ noun: String) -> String { count == 1 ? "1 \(noun)" : "\(count) \(noun)s" }

    static func seconds(_ ms: Double) -> String { String(format: "%.2f s", ms / 1000) }

    // A tiny negative rounds to -0, so adding 0 keeps the file from reading -0.
    static func round(_ value: Double, _ places: Double) -> Double {
        let scale = pow(10, places)
        return (value * scale).rounded() / scale + 0
    }

    static func object(_ fields: [String: JSON?]) -> JSON { .object(fields.compactMapValues { $0 }) }

    static func json(_ item: Item, now: Double, name: (UInt) -> String) -> JSON {
        let at = JSON.number(round(item.start - now, 3))
        let ms = { (value: Double) in JSON.number(round(value, 1)) }
        switch item {
        case .stall(let stall):
            return object([
                "at": at, "kind": "stall", "ms": ms(stall.ms),
                "phase": stall.phase.map { .string($0.rawValue) },
                "open": stall.phase == nil ? true : nil,
                "samples": .array(stall.samples.map { sample in
                    object([
                        "after": ms(sample.after), "state": .string(sample.state.rawValue),
                        "cpu": sample.cpu.map { .number(round($0, 2)) }, "frames": .array(sample.frames.map { .string(name($0)) }),
                    ])
                }),
            ])
        case .other(let entry):
            var fields: [String: JSON?] = switch entry.what {
            case .log(let text): ["kind": "log", "text": .string(text)]
            case .mark(let text): ["kind": "mark", "text": .string(text)]
            case .command(let command): ["kind": "command", "name": .string(command)]
            case .late(let event, let value): ["kind": "late", "event": .string(event), "ms": ms(value)]
            case .process(let pid, .started): ["kind": "process", "pid": JSON(Int(pid)), "change": "started"]
            case .process(let pid, .ended(let reason)): ["kind": "process", "pid": JSON(Int(pid)), "change": "ended", "reason": .string(reason)]
            case .load(let id, .start(let place, let host)):
                ["kind": "load", "id": JSON(id), "step": "start", "place": .string(place.rawValue), "host": host.map(JSON.string)]
            case .load(let id, .commit(let value, let pid, let host)):
                ["kind": "load", "id": JSON(id), "step": "commit", "ms": ms(value), "pid": pid.map { JSON(Int($0)) }, "host": host.map(JSON.string)]
            case .load(let id, .paint(let value)): ["kind": "load", "id": JSON(id), "step": "paint", "ms": ms(value)]
            case .load(let id, .finish(let value, let timing)):
                ["kind": "load", "id": JSON(id), "step": "finish", "ms": ms(value), "timing": timing.map { timing in
                    object([
                        "before": timing.before.map(ms), "server": timing.server.map(ms), "dom": timing.dom.map(ms),
                        "loaded": timing.loaded.map(ms), "kind": timing.kind.map(JSON.string),
                        "redirects": timing.redirects.map(ms), "hidden": timing.hidden ? true : nil,
                    ])
                }]
            case .load(let id, .fail(let value, let code)): ["kind": "load", "id": JSON(id), "step": "fail", "ms": ms(value), "code": .string(code)]
            case .stall, .sample: [:]
            }
            fields["at"] = at
            return object(fields)
        }
    }
}

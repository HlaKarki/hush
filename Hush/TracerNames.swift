import Foundation
import HushCore

final class StackNames {
    private typealias SwiftDemangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32)
        -> UnsafeMutablePointer<CChar>?
    private typealias CxxDemangle = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int32>?)
        -> UnsafeMutablePointer<CChar>?

    private static let anywhere = UnsafeMutableRawPointer(bitPattern: -2)
    private static let swiftDemangle = dlsym(anywhere, "swift_demangle").map { unsafeBitCast($0, to: SwiftDemangle.self) }
    private static let cxxDemangle = dlsym(anywhere, "__cxa_demangle").map { unsafeBitCast($0, to: CxxDemangle.self) }

    private var known: [UInt: String] = [:]
    private var stubs: [UnsafeMutableRawPointer: [Range<UInt>]] = [:]

    func stack(_ frames: [UInt]) -> [String] {
        FrameName.fold(frames.enumerated().map { name($1, returned: $0 > 0) })
    }

    // A return address points past its call, so each frame after the pc is looked up one byte back and keeps its own offset.
    private func name(_ address: UInt, returned: Bool) -> String {
        let key = address << 1 | (returned ? 1 : 0)
        if let name = known[key] { return name }
        var info = Dl_info()
        let name: String
        if dladdr(UnsafeRawPointer(bitPattern: returned ? address &- 1 : address), &info) != 0, let path = info.dli_fname {
            let image = FrameName.image(String(cString: path))
            if let symbol = info.dli_sname, !stub(address, in: info.dli_fbase) {
                name = FrameName.line(image: image, symbol: Self.readable(String(cString: symbol)), offset: address - UInt(bitPattern: info.dli_saddr))
            } else {
                name = FrameName.line(image: image, symbol: nil, offset: address - UInt(bitPattern: info.dli_fbase))
            }
        } else {
            name = "0x" + String(address, radix: 16)
        }
        known[key] = name
        return name
    }

    // dladdr answers the last symbol before an address, and an image's import stubs have none, so a pc in them would read as the function above them.
    private func stub(_ address: UInt, in image: UnsafeMutableRawPointer) -> Bool {
        let ranges = stubs[image] ?? ["__stubs", "__auth_stubs", "__stub_helper"].compactMap { section in
            var size: UInt = 0
            guard let start = getsectiondata(image.assumingMemoryBound(to: mach_header_64.self), "__TEXT", section, &size) else { return nil }
            return UInt(bitPattern: start)..<UInt(bitPattern: start) + size
        }
        stubs[image] = ranges
        return ranges.contains { $0.contains(address) }
    }

    private static func readable(_ symbol: String) -> String {
        if symbol.hasPrefix("$s"), let demangle = swiftDemangle, let text = demangle(symbol, symbol.utf8.count, nil, nil, 0) {
            defer { free(text) }
            return FrameName.short(String(cString: text))
        }
        if symbol.hasPrefix("_Z"), let demangle = cxxDemangle, let text = demangle(symbol, nil, nil, nil) {
            defer { free(text) }
            return String(cString: text)
        }
        return symbol
    }
}

extension Tracer {
    // HiccupReport names a frame from a UInt, so each sample's frames become indexes into one table of folded names.
    // Samples of a stretch that ended with no stall, like a sleep in a run loop mode nobody watched, would read as a stall still open, so they go.
    static func named(_ entries: [TraceEntry], open: Double?) -> (entries: [TraceEntry], names: [String]) {
        var stalls: Set<Double> = open.map { [$0] } ?? []
        for case .stall(let began, _, _) in entries.map(\.what) { stalls.insert(began) }
        let entries = entries.filter { entry in
            guard case .sample(let began, _, _, _, _) = entry.what else { return true }
            return stalls.contains(began)
        }
        let names = StackNames()
        var table: [String] = []
        var index: [String: UInt] = [:]
        var stacks: [Double: [[String]]] = [:]
        var named = entries.map { entry in
            guard case .sample(let began, let after, let state, let cpu, let frames) = entry.what else { return entry }
            let stack = names.stack(frames)
            stacks[began, default: []].append(stack)
            let tokens = stack.map { name in
                if let token = index[name] { return token }
                table.append(name)
                index[name] = UInt(table.count - 1)
                return UInt(table.count - 1)
            }
            return TraceEntry(at: entry.at, what: .sample(began: began, after: after, state: state, cpu: cpu, frames: tokens))
        }
        for at in named.indices {
            if case .stall(let began, let ms, .work) = named[at].what, FrameName.drawing(stacks[began] ?? []) {
                named[at].what = .stall(began: began, ms: ms, phase: .drawing)
            }
        }
        return (named, table)
    }

    static func samples(of began: Double, in entries: [TraceEntry]) -> [[UInt]] {
        entries.compactMap { entry in
            guard case .sample(let from, _, _, _, let frames) = entry.what, from == began else { return nil }
            return frames
        }
    }
}

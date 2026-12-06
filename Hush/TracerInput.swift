import AppKit
import HushCore

extension Tracer {
    private static let inputs: [NSEvent.EventType: String] = [
        .keyDown: "keyDown", .leftMouseDown: "mouseDown", .leftMouseUp: "mouseUp", .rightMouseDown: "mouseDown", .rightMouseUp: "mouseUp",
        .otherMouseDown: "mouseDown", .otherMouseUp: "mouseUp", .scrollWheel: "scroll", .magnify: "magnify", .swipe: "swipe",
    ]
    @MainActor private static var lates = LateInputs()

    @MainActor
    static func input(_ event: NSEvent) {
        guard let kind = inputs[event.type], let ms = lates.late(made: event.timestamp, handled: now) else { return }
        note(.late(event: kind, ms: ms))
        saveIfDue(ms: ms, reason: "late")
    }

    @MainActor
    static func watchSystem() {
        let info = ProcessInfo.processInfo
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            Log.line("the Mac's thermal state is now \(thermal(info.thermalState))")
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Log.line("Low Power Mode turned \(info.isLowPowerModeEnabled ? "on" : "off")")
        }
    }

    static func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

import Foundation
import Testing
import HushCore

private func frame(_ label: String, broke: String? = nil) -> RecordedFrame {
    RecordedFrame(label: label, url: "http://127.0.0.1/todo", title: "To-do", shot: nil, broke: broke)
}

@Suite struct RecordingTests {
    @Test func addingPastTheCapKeepsTheFirstFrames() {
        var recording = Recording()
        for index in 0..<Recording.limit { #expect(recording.add(frame("Step \(index)")) == index) }
        #expect(recording.add(frame("One too many")) == nil)
        #expect(recording.frames.count == Recording.limit)
        #expect(recording.frames.last?.label == "Step \(Recording.limit - 1)")
    }

    @Test func aStepsShotIsAFileInsideItsOwnFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "shots-\(UUID().uuidString)")
        let folder = root.appending(path: "script", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in ["beside.jpg", "script/0.jpg"] { try Data("shot".utf8).write(to: root.appending(path: file)) }
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.jpg"), withDestinationURL: root.appending(path: "beside.jpg"))
        #expect(Recording.shot("0.jpg", in: folder)?.path == folder.appending(path: "0.jpg").path)
        for name in ["../beside.jpg", "/etc/hosts", "./0.jpg", "..", ".", "", "link.jpg"] { #expect(Recording.shot(name, in: folder) == nil, "\(name)") }
    }

    @Test func itOpensAtTheNewestBreakElseTheFirstFrame() {
        var recording = Recording()
        #expect(recording.opening == 0)
        _ = recording.add(frame("Starting todo in General"))
        _ = recording.add(frame("Working in todo", broke: "Step 2 of 3: no ref e7"))
        _ = recording.add(frame("Working in todo"))
        _ = recording.add(frame("Working in todo", broke: "Step 3 of 3 landed on 127.0.0.1/done instead of 127.0.0.1/todo"))
        _ = recording.add(frame("Waiting for your approval"))
        #expect(recording.opening == 3)
        var plain = Recording()
        _ = plain.add(frame("Starting todo in General"))
        _ = plain.add(frame("Working in todo"))
        #expect(plain.opening == 0)
    }

    @Test func aStepLineReadsTheWayTheChatListsIt() {
        #expect(RecordedFrame.label(tool: "task_start", args: ["name": "todo", "space": "General"]) == "Starting todo in General")
        #expect(RecordedFrame.label(tool: "approve", args: ["task": "todo"]) == "Waiting for your approval")
    }

    private func address(_ url: String?) -> String {
        RecordedFrame(label: "Working", url: url, title: "Page", shot: nil).address
    }

    @Test func aStepsAddressIsItsHostAndPath() {
        #expect(address("https://app.example.com/acme/settings/caching?tab=1#top") == "app.example.com/acme/settings/caching")
        #expect(address("https://example.com/") == "example.com")
        #expect(address("http://127.0.0.1:4100/todo") == "127.0.0.1/todo")
        #expect(address("https://example.com/a%20b/") == "example.com/a b/")
    }

    @Test func aStepWithNoHostShowsItsAddressAsItIs() {
        #expect(address("about:blank") == "about:blank")
        #expect(address("data:text/html,hi") == "data:text/html,hi")
        #expect(address("") == "No page")
        #expect(address(nil) == "No page")
    }
}

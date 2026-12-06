import Foundation
import Testing
import HushCore

@Suite struct DownloadNameTests {
    private let folder = URL(fileURLWithPath: "/tmp/hush/downloads")

    private func free(_ name: String, onDisk: Set<String> = [], taken: Set<String> = []) -> String {
        DownloadName.free(name, in: folder, taken: Set(taken.map { folder.appending(path: $0).path }),
                          exists: { onDisk.contains($0.lastPathComponent) }).lastPathComponent
    }

    @Test func aFreeNameIsKept() {
        #expect(free("grades.csv") == "grades.csv")
        #expect(free("/Users/sam/Downloads/grades.csv") == "grades.csv")
        #expect(free("") == "download")
    }

    @Test func aTakenNameGetsTheNextFreeNumberBeforeItsExtension() {
        #expect(free("grades.csv", onDisk: ["grades.csv"]) == "grades (1).csv")
        #expect(free("grades.csv", onDisk: ["grades.csv"], taken: ["grades (1).csv"]) == "grades (2).csv")
        #expect(free("README", onDisk: ["README"]) == "README (1)")
    }
}

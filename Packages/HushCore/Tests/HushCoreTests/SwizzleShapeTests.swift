import Testing
import HushCore

@Suite struct SwizzleShapeTests {
    @Test func anObjectABlockAndANamedClassAreAllObjects() {
        #expect(SwizzleShape.kind("@") == .object)
        #expect(SwizzleShape.kind("@?") == .object)
        #expect(SwizzleShape.kind("@\"NSViewController\"") == .object)
    }

    @Test func aRectIsARectUnderEitherName() {
        #expect(SwizzleShape.kind("{CGRect={CGPoint=dd}{CGSize=dd}}") == .rect)
        #expect(SwizzleShape.kind("{_NSRect={_NSPoint=dd}{_NSSize=dd}}") == .rect)
        #expect(SwizzleShape.kind("{NSRect={NSPoint=dd}{NSSize=dd}}") == .rect)
    }

    @Test func anyOtherStructOrScalarIsOther() {
        #expect(SwizzleShape.kind("{CGPoint=dd}") == .other)
        #expect(SwizzleShape.kind("{CGRectEdge=i}") == .other)
        #expect(SwizzleShape.kind("B") == .other)
        #expect(SwizzleShape.kind("") == .other)
    }

    @Test func aMethodOfTheExpectedShapeIsTakenWithNoLine() {
        #expect(SwizzleShape.mismatch("PIPViewController a:b:", encodings: ["@", "@?"], expected: [.object, .object], testing: true) == nil)
        #expect(SwizzleShape.mismatch("PIPViewController r:w:c:", encodings: ["{_NSRect={_NSPoint=dd}{_NSSize=dd}}", "@", "@?"],
                                      expected: [.rect, .object, .object], testing: true) == nil)
    }

    @Test func aChangedShapeFailsATestInstance() {
        let line = SwizzleShape.mismatch("PIPViewController a:", encodings: ["B"], expected: [.object], testing: true)
        #expect(line?.hasPrefix("FAIL ") == true)
        #expect(line?.contains("PIPViewController a:") == true)
    }

    @Test func aChangedShapeOnlyLogsForTheUser() {
        let line = SwizzleShape.mismatch("PIPViewController a:", encodings: ["@", "@"], expected: [.object], testing: false)
        #expect(line != nil)
        #expect(line?.hasPrefix("FAIL") == false)
    }

    @Test func aMissingMethodFailsATestInstance() {
        let line = SwizzleShape.mismatch("PIPViewController a:", encodings: nil, expected: [.object], testing: true)
        #expect(line?.hasPrefix("FAIL ") == true)
        #expect(line?.contains("PIPViewController a:") == true)
        #expect(line?.contains("other arguments") == false)
    }

    @Test func aMissingMethodOnlyLogsForTheUser() {
        let line = SwizzleShape.mismatch("PIPViewController a:", encodings: nil, expected: [], testing: false)
        #expect(line != nil)
        #expect(line?.hasPrefix("FAIL") == false)
    }
}

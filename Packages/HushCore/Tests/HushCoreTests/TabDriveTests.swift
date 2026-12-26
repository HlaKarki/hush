import Testing
import HushCore

@Suite struct TabDriveTests {
    @Test func theChatThatLentTheTabStartsDrivingOnItsFirstAct() {
        #expect(TabDrive.act(.reading, allowed: false, driver: "ask:1", caller: "ask:1") == .success(.driving))
        #expect(TabDrive.act(.driving, allowed: false, driver: "ask:1", caller: "ask:1") == .success(.driving))
    }

    @Test func aTabNoChatLentStaysReadOnlyUntilTheUserAllowsActions() {
        #expect(TabDrive.act(.reading, allowed: false, driver: nil, caller: nil) == .failure(.readOnly))
        #expect(TabDrive.act(.reading, allowed: false, driver: nil, caller: "ask:1") == .failure(.readOnly))
        #expect(TabDrive.act(.reading, allowed: true, driver: nil, caller: nil) == .success(.reading))
    }

    @Test func anotherCallerNeverDrivesAChatsTab() {
        #expect(TabDrive.act(.reading, allowed: false, driver: "ask:1", caller: nil) == .failure(.otherChat))
        #expect(TabDrive.act(.driving, allowed: false, driver: "ask:1", caller: "ask:2") == .failure(.otherChat))
        #expect(TabDrive.act(.driving, allowed: true, driver: "ask:1", caller: nil) == .success(.driving))
    }

    @Test func aTabTheUserTookOverRefusesItsChatUntilTheyHandItBack() {
        #expect(TabDrive.act(.taken, allowed: false, driver: "ask:1", caller: "ask:1") == .failure(.takenOver))
        #expect(TabDrive.act(.taken, allowed: true, driver: "ask:1", caller: "ask:1") == .failure(.takenOver))
        #expect(TabDrive.act(.taken, allowed: true, driver: "ask:1", caller: nil) == .success(.taken))
        #expect(TabDrive.act(TabDrive.taken.handedBack, allowed: false, driver: "ask:1", caller: "ask:1") == .success(.driving))
    }

    @Test func anActWaitsWhileTheUsersOKIsPending() {
        #expect(TabDrive.act(.asking("Send the list"), allowed: false, driver: "ask:1", caller: "ask:1") == .failure(.waiting("Send the list")))
    }

    @Test func theUserTakesOverOnlyATabClaudeIsDriving() {
        #expect(TabDrive.driving.takenOver == .taken)
        #expect(TabDrive.reading.takenOver == .reading)
        #expect(TabDrive.asking("Send the list").takenOver == .asking("Send the list"))
        #expect(TabDrive.taken.takenOver == .taken)
    }

    @Test func aHandBackChangesOnlyATabTheUserTookOver() {
        #expect(TabDrive.taken.handedBack == .driving)
        #expect(TabDrive.driving.handedBack == .driving)
        #expect(TabDrive.reading.handedBack == .reading)
        #expect(TabDrive.asking("Send the list").handedBack == .asking("Send the list"))
    }

    @Test func theGlowMarksClaudesTurnAndThePillStaysWhileTheUserHasTheTab() {
        #expect(TabDrive.driving.glows && TabDrive.driving.hasPill)
        #expect(TabDrive.asking("Send the list").glows && TabDrive.asking("Send the list").hasPill)
        #expect(!TabDrive.taken.glows && TabDrive.taken.hasPill)
        #expect(!TabDrive.reading.glows && !TabDrive.reading.hasPill)
    }

    @Test func aStepWaitsOnlyWhileTheTabIsTheUsers() {
        #expect(TabDrive.taken.isUsers)
        #expect(TabDrive.asking("Send the list").isUsers)
        #expect(!TabDrive.driving.isUsers)
        #expect(!TabDrive.reading.isUsers)
    }

    @Test func onlyADrivingChatMayAskForTheUsersOK() {
        #expect(TabDrive.ask(.driving, "Send the list", driver: "ask:1", caller: "ask:1") == .success(.asking("Send the list")))
        #expect(TabDrive.ask(.asking("Send the list"), "Send the list", driver: "ask:1", caller: "ask:1") == .success(.asking("Send the list")))
        #expect(TabDrive.ask(.asking("Send the list"), "Delete it", driver: "ask:1", caller: "ask:1") == .failure(.waiting("Send the list")))
        #expect(TabDrive.ask(.reading, "Send the list", driver: "ask:1", caller: "ask:1") == .failure(.readOnly))
        #expect(TabDrive.ask(.taken, "Send the list", driver: "ask:1", caller: "ask:1") == .failure(.takenOver))
        #expect(TabDrive.ask(.driving, "Send the list", driver: "ask:1", caller: nil) == .failure(.otherChat))
        #expect(TabDrive.ask(.reading, "Send the list", driver: nil, caller: nil) == .failure(.readOnly))
    }

    @Test func theUsersAnswerPutsClaudeBackToDriving() {
        #expect(TabDrive.asking("Send the list").answered == .driving)
        #expect(TabDrive.taken.answered == .taken)
        #expect(TabDrive.reading.answered == .reading)
    }
}

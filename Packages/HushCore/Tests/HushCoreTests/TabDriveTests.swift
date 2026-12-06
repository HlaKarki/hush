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

    @Test func aTabTheUserTookBackRefusesItsChatForTheRestOfTheTurn() {
        #expect(TabDrive.act(.taken, allowed: false, driver: "ask:1", caller: "ask:1") == .failure(.takenBack))
        #expect(TabDrive.act(.taken, allowed: true, driver: "ask:1", caller: "ask:1") == .failure(.takenBack))
        #expect(TabDrive.act(.taken, allowed: true, driver: "ask:1", caller: nil) == .success(.taken))
    }

    @Test func anActWaitsWhileTheUsersOKIsPending() {
        #expect(TabDrive.act(.asking("Send the list"), allowed: false, driver: "ask:1", caller: "ask:1") == .failure(.waiting("Send the list")))
    }

    @Test func theUsersTouchTakesBackOnlyATabClaudeIsDriving() {
        #expect(TabDrive.driving.touched == .taken)
        #expect(TabDrive.reading.touched == .reading)
        #expect(TabDrive.asking("Send the list").touched == .asking("Send the list"))
        #expect(TabDrive.taken.touched == .taken)
    }

    @Test func theRingShowsWhileClaudeDrivesOrWaitsOnTheUsersOK() {
        #expect(TabDrive.driving.shows)
        #expect(TabDrive.asking("Send the list").shows)
        #expect(!TabDrive.reading.shows)
        #expect(!TabDrive.taken.shows)
    }

    @Test func onlyADrivingChatMayAskForTheUsersOK() {
        #expect(TabDrive.ask(.driving, "Send the list", driver: "ask:1", caller: "ask:1") == .success(.asking("Send the list")))
        #expect(TabDrive.ask(.asking("Send the list"), "Send the list", driver: "ask:1", caller: "ask:1") == .success(.asking("Send the list")))
        #expect(TabDrive.ask(.asking("Send the list"), "Delete it", driver: "ask:1", caller: "ask:1") == .failure(.waiting("Send the list")))
        #expect(TabDrive.ask(.reading, "Send the list", driver: "ask:1", caller: "ask:1") == .failure(.readOnly))
        #expect(TabDrive.ask(.taken, "Send the list", driver: "ask:1", caller: "ask:1") == .failure(.takenBack))
        #expect(TabDrive.ask(.driving, "Send the list", driver: "ask:1", caller: nil) == .failure(.otherChat))
        #expect(TabDrive.ask(.reading, "Send the list", driver: nil, caller: nil) == .failure(.readOnly))
    }

    @Test func theUsersAnswerPutsClaudeBackToDriving() {
        #expect(TabDrive.asking("Send the list").answered == .driving)
        #expect(TabDrive.taken.answered == .taken)
        #expect(TabDrive.reading.answered == .reading)
    }
}

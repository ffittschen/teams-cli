import ApplicationServices
import XCTest
@testable import TeamsCore

final class TextCursorTests: XCTestCase {
    func testMuteCameraAndHandGiveTheFocusBackRightAfterThePress() throws {
        for command in CommandUnderTest.allCases {
            let harness = try barHarness()
            harness.accessibility.chat = ChatBoxSimulation()
            XCTAssertTrue(try command.run(harness).success)
            XCTAssertEqual(harness.accessibility.pressed, [command.button])
            XCTAssertEqual(harness.accessibility.chat?.isFocused, true)
            // No wait or read in between: the user may be typing.
            let press = try XCTUnwrap(harness.lifecycle.events.firstIndex(of: "press"))
            XCTAssertEqual(harness.lifecycle.events[press + 1], "chat focus")
            XCTAssertEqual(focusChanges(harness), 1)
            harness.assertFinalized()
        }
    }

    func testFocusLostAgainIsGivenBackDuringVerification() throws {
        for command in CommandUnderTest.allCases {
            let harness = try barHarness()
            harness.accessibility.chat = ChatBoxSimulation(losesFocusAgain: 1)
            XCTAssertTrue(try command.run(harness).success)
            XCTAssertEqual(harness.accessibility.chat?.isFocused, true)
            XCTAssertEqual(focusChanges(harness), 2)
        }
    }

    func testFailedPressStillGivesTheFocusBack() throws {
        let harness = try barHarness()
        harness.accessibility.chat = ChatBoxSimulation()
        harness.accessibility.pressError = .cannotComplete
        XCTAssertEqual(try CommandUnderTest.microphone.run(harness).reason, "action_outcome_unknown")
        XCTAssertEqual(harness.accessibility.chat?.isFocused, true)
    }

    func testNothingIsFocusedWhenNoTextBoxHadTheFocus() throws {
        for command in CommandUnderTest.allCases {
            let harness = try barHarness()
            harness.accessibility.chat = ChatBoxSimulation(isFocused: false)
            XCTAssertTrue(try command.run(harness).success)
            XCTAssertEqual(focusChanges(harness), 0)
        }
    }

    func testNoPressLeavesTheFocusAlone() throws {
        let harness = try barHarness()
        harness.accessibility.chat = ChatBoxSimulation()
        XCTAssertTrue(try CommandUnderTest.microphone.run(harness, target: false).success)
        XCTAssertTrue(harness.accessibility.pressed.isEmpty)
        XCTAssertEqual(focusChanges(harness), 0)
    }

    func testHandInMenuGivesTheFocusBackToTheReplacedChatBox() throws {
        let harness = try menuHarness()
        XCTAssertTrue(try CommandUnderTest.hand.run(harness).success)
        XCTAssertEqual(harness.accessibility.chat?.isFocused, true)
        XCTAssertEqual(focusChanges(harness), 1)
        harness.assertFinalized()
    }

    func testRefusalInsideTheMenuGivesTheFocusBack() throws {
        let harness = try menuHarness()
        harness.menu.buttons["raisehands-button"] = nil
        XCTAssertEqual(try CommandUnderTest.hand.run(harness).reason, "hand_control_missing")
        XCTAssertEqual(harness.accessibility.chat?.isFocused, true)
    }

    func testMenuThatStaysOpenKeepsTheFocus() throws {
        let harness = try menuHarness()
        harness.menu.closesOnEscape = nil
        XCTAssertEqual(try CommandUnderTest.hand.run(harness).reason, "menu_cleanup_failed")
        XCTAssertEqual(focusChanges(harness), 0)
    }

    func testReactionGivesTheFocusBack() throws {
        for (inBar, missing) in [(false, false), (false, true), (true, false)] {
            var frame = CommandFrame.handInMenu(active: false)
            if inBar { frame.snapshot.handles[7]!.reactions = ["like-button": [AXUIElementCreateApplication(70)]] }
            let harness = try MediaCommandHarness([frame])
            harness.accessibility.chat = ChatBoxSimulation(losesFocusAgain: 1)
            if missing { harness.menu.buttons["like-button"] = nil }
            let result = try TeamsReactionCommands.send(.like, environment: harness.environment)
            XCTAssertEqual(result.reason, missing ? "reaction_unavailable" : nil)
            XCTAssertEqual(harness.accessibility.chat?.isFocused, true)
            harness.assertFinalized()
        }
    }

    func testReactionReadErrorAfterThePressDoesNotChangeTheResult() throws {
        let harness = try MediaCommandHarness([.handInMenu(active: false)])
        harness.accessibility.chat = ChatBoxSimulation()
        for read in 2...10 { harness.accessibility.readErrors[read] = .notRunning }
        XCTAssertTrue(try TeamsReactionCommands.send(.like, environment: harness.environment).success)
        XCTAssertLessThanOrEqual(harness.accessibility.reads.count, 4)
        harness.assertFinalized()
    }

    func testAnotherTextBoxKeepsTheFocusTheUserGaveIt() throws {
        let harness = try MediaCommandHarness([.handInMenu(active: false)])
        harness.accessibility.chat = ChatBoxSimulation()
        harness.accessibility.searchBoxFocused = false
        harness.menu.onButtonPress = { [unowned harness] _ in harness.accessibility.searchBoxFocused = true }
        XCTAssertTrue(try TeamsReactionCommands.send(.like, environment: harness.environment).success)
        XCTAssertEqual(focusChanges(harness), 0)
    }

    func testReplacedBoxIsOnlyFoundByItsIdentifier() throws {
        let window = AXUIElementCreateApplication(10)
        let element = AXUIElementCreateApplication(80), replaced = AXUIElementCreateApplication(81)
        let cases: [(before: String, after: [String], found: Bool)] = [
            ("chat", ["chat"], true), ("chat", ["other"], false), ("", [""], false), ("chat", ["chat", "chat"], false)
        ]
        for (before, after, found) in cases {
            let client = CommandAccessibilityStub([CommandFrame(active: true)])
            client.chat = ChatBoxSimulation(element: replaced, isFocused: false)
            let cursor = TextCursor(accessibility: client)
            cursor.remember([TextBoxHandle(element: element, identifier: before, isFocused: true)], in: window)
            cursor.check(snapshot(window, after.map { TextBoxHandle(element: replaced, identifier: $0, isFocused: false) }))
            XCTAssertEqual(client.chat?.isFocused, found, "\(before) \(after)")
        }
    }

    func testBoxInAnotherWindowIsLeftAlone() throws {
        let element = AXUIElementCreateApplication(80)
        let client = CommandAccessibilityStub([CommandFrame(active: true)])
        client.chat = ChatBoxSimulation(isFocused: false)
        let cursor = TextCursor(accessibility: client)
        cursor.remember([TextBoxHandle(element: element, identifier: "chat", isFocused: true)],
                        in: AXUIElementCreateApplication(10))
        cursor.check(snapshot(AXUIElementCreateApplication(20),
                              [TextBoxHandle(element: element, identifier: "chat", isFocused: false)]))
        XCTAssertEqual(client.chat?.isFocused, false)
    }

    func testMenuCommandsAreRefusedWhileTyping() throws {
        for reaction in [false, true] {
            let harness = try menuHarness()
            harness.accessibility.typing = true
            let refused: (reason: String?, attempted: Bool, success: Bool)
            if reaction {
                let result = try TeamsReactionCommands.send(.like, environment: harness.environment)
                refused = (result.reason, result.actionAttempted, result.success)
            } else {
                let result = try CommandUnderTest.hand.run(harness)
                refused = (result.reason, result.attempted, result.success)
            }
            XCTAssertEqual(refused.reason, "typing_in_teams")
            XCTAssertFalse(refused.attempted)
            XCTAssertFalse(refused.success)
            XCTAssertTrue(harness.menu.openerPresses.isEmpty)
            XCTAssertEqual(focusChanges(harness), 0)
            harness.assertFinalized()
        }
    }

    func testButtonsInTheBarWorkWhileTyping() throws {
        for command in CommandUnderTest.allCases {
            let harness = try barHarness()
            harness.accessibility.chat = ChatBoxSimulation()
            harness.accessibility.typing = true
            XCTAssertTrue(try command.run(harness).success)
            XCTAssertEqual(harness.accessibility.chat?.isFocused, true)
        }
    }

    private func focusChanges(_ harness: MediaCommandHarness) -> Int {
        harness.lifecycle.events.filter { $0 == "chat focus" }.count
    }

    private func barHarness() throws -> MediaCommandHarness {
        let before = CommandFrame(active: false), after = CommandFrame(active: true)
        return try MediaCommandHarness([before, before, after, after])
    }

    private func menuHarness() throws -> MediaCommandHarness {
        let before = CommandFrame.handInMenu(active: false), after = CommandFrame.handInMenu(active: true)
        let harness = try MediaCommandHarness([before, before, after, after])
        harness.setHandInOpenMenu(raised: false)
        harness.accessibility.chat = ChatBoxSimulation()
        return harness
    }

    private func snapshot(_ window: AXUIElement, _ boxes: [TextBoxHandle]) -> TeamsSnapshot {
        TeamsSnapshot(windows: [], complete: true, focusUnchanged: true,
                      handles: [1: CallWindowHandles(application: .current, window: window, textBoxes: boxes)])
    }
}

import ApplicationServices
import XCTest
@testable import TeamsCore

final class ReactionCommandTests: XCTestCase {
    func testIdentifiersCoverEveryKind() {
        XCTAssertEqual(ReactionKind.allCases.map(\.identifier),
                       ["like-button", "heart-button", "applause-button", "laugh-button", "surprised-button"])
    }

    func testEachKindPressesItsButtonOnceThroughTheMenu() throws {
        for kind in ReactionKind.allCases {
            let harness = try MediaCommandHarness([.handInMenu(active: false)])
            let result = try send(kind, harness)
            XCTAssertEqual(result.state, .pressed)
            XCTAssertNil(result.reason)
            XCTAssertTrue(result.success)
            XCTAssertTrue(result.actionAttempted)
            XCTAssertEqual(result.focusUnchanged, true)
            XCTAssertEqual(result.windows, [7])
            XCTAssertEqual(harness.accessibility.reads.map(\.control), [.reaction])
            XCTAssertEqual(harness.menu.openerPresses.count, 1)
            XCTAssertEqual(harness.menu.pressed, [harness.menu.button(kind.identifier)])
            XCTAssertEqual(harness.menu.escapes, [123])
            XCTAssertFalse(harness.menu.isOpen)
            harness.assertFinalized()
        }
    }

    func testReactionInBarIsPressedWithoutMenu() throws {
        let harness = try MediaCommandHarness([bar(like: [element(70)])])
        let result = try send(.like, harness)
        XCTAssertEqual(result.state, .pressed)
        XCTAssertTrue(result.success)
        XCTAssertEqual(harness.accessibility.pressed, [element(70)])
        XCTAssertTrue(harness.menu.openerPresses.isEmpty)
        XCTAssertTrue(harness.menu.escapes.isEmpty)
        harness.assertFinalized()
    }

    func testOtherReactionInBarStillUsesTheMenu() throws {
        let harness = try MediaCommandHarness([bar(like: [element(70)])])
        XCTAssertTrue(try send(.love, harness).success)
        XCTAssertTrue(harness.accessibility.pressed.isEmpty)
        XCTAssertEqual(harness.menu.pressed, [harness.menu.button("heart-button")])
    }

    func testBarPressRechecksReadinessProcessAndFocus() throws {
        for (failure, reason) in [("disabled", "control_unavailable"), ("process", "target_changed")] {
            var frame = bar(like: [element(70)])
            frame.ready = failure != "disabled"
            let harness = try MediaCommandHarness([frame])
            harness.accessibility.sameProcess = failure != "process"
            assertRefused(try send(.like, harness), reason: reason)
            XCTAssertTrue(harness.accessibility.pressed.isEmpty)
            harness.assertFinalized()
        }
    }

    func testMissingReactionIsUnavailable() throws {
        let missingInMenu = try MediaCommandHarness([.handInMenu(active: false)])
        missingInMenu.menu.buttons["laugh-button"] = nil
        assertRefused(try send(.laugh, missingInMenu), reason: "reaction_unavailable")
        XCTAssertEqual(missingInMenu.menu.escapes.count, 1)
        missingInMenu.assertFinalized()

        let noReactButton = try MediaCommandHarness([CommandFrame(active: false)])
        assertRefused(try send(.laugh, noReactButton), reason: "reaction_unavailable")
        XCTAssertTrue(noReactButton.menu.openerPresses.isEmpty)
        noReactButton.assertFinalized()
    }

    func testMenuThatNeverOpensIsRefused() throws {
        let harness = try MediaCommandHarness([.handInMenu(active: false)])
        harness.menu.opensOnPress = nil
        assertRefused(try send(.like, harness), reason: "reaction_menu_unavailable")
        XCTAssertEqual(harness.menu.openerPresses.count, 3)
        harness.assertFinalized()
    }

    func testPressErrorIsUncertainAndCloses() throws {
        for inBar in [false, true] {
            let harness = try MediaCommandHarness([inBar ? bar(like: [element(70)]) : .handInMenu(active: false)])
            harness.accessibility.pressError = .cannotComplete
            assertUncertain(try send(.like, harness), reason: "action_outcome_unknown")
            XCTAssertEqual(harness.accessibility.pressed.count + harness.menu.pressed.count, 1)
            XCTAssertEqual(harness.menu.escapes.count, inBar ? 0 : 1)
            harness.assertFinalized()
        }
    }

    func testNoCallHeldCallPreviewAndIncompleteScanAreRefused() throws {
        let leave = ControlSnapshot(role: "AXButton", identifier: "hangup-button", label: "Leave")
        let resume = ControlSnapshot(role: "AXButton", identifier: "resume-button", label: "Resume")
        var preview = WindowSnapshot(index: 1, controls: [leave])
        preview.callSurface = .preview(applicationIndex: 0)
        let cases: [([WindowSnapshot], Bool, String)] = [
            ([WindowSnapshot(index: 1, controls: [])], true, "no_call_controls"),
            ([WindowSnapshot(index: 1, controls: [leave, resume])], true, "all_calls_on_hold"),
            ([preview], true, "only_call_preview"),
            ([WindowSnapshot(index: 1, controls: [leave])], false, "inspection_incomplete")
        ]
        for (windows, complete, reason) in cases {
            var frame = CommandFrame.handInMenu(active: false)
            frame.snapshot = TeamsSnapshot(windows: windows, complete: complete, focusUnchanged: true)
            let harness = try MediaCommandHarness([frame])
            assertRefused(try send(.like, harness), reason: reason)
            XCTAssertTrue(harness.menu.openerPresses.isEmpty)
            harness.assertFinalized()
        }
    }

    func testTwoCallsAreAmbiguous() throws {
        let leave = ControlSnapshot(role: "AXButton", identifier: "hangup-button", label: "Leave")
        var frame = CommandFrame.handInMenu(active: false)
        frame.snapshot = TeamsSnapshot(windows: [WindowSnapshot(index: 1, controls: [leave]),
                                                 WindowSnapshot(index: 2, controls: [leave])],
                                       complete: true, focusUnchanged: true)
        let result = try send(.like, MediaCommandHarness([frame]))
        XCTAssertEqual(result.state, .ambiguous)
        XCTAssertEqual(result.reason, "multiple_call_windows")
        XCTAssertEqual(result.windows, [1, 2])
        XCTAssertFalse(result.actionAttempted)
        XCTAssertFalse(result.success)
    }

    func testCallWithoutHandlesIsRefused() throws {
        var frame = CommandFrame.handInMenu(active: false)
        frame.snapshot.handles = [:]
        let harness = try MediaCommandHarness([frame])
        assertRefused(try send(.like, harness), reason: "control_unavailable")
        XCTAssertTrue(harness.menu.openerPresses.isEmpty)
    }

    func testFocusChangeIsRefusedBeforePress() throws {
        for inBar in [false, true] {
            for (focus, reason) in [(false, "focus_changed"), (nil, "focus_unavailable")] as [(Bool?, String)] {
                let harness = try MediaCommandHarness([inBar ? bar(like: [element(70)]) : .handInMenu(active: false)])
                harness.lifecycle.focus.result = focus
                assertRefused(try send(.like, harness), reason: reason)
                XCTAssertTrue(harness.accessibility.pressed.isEmpty)
                XCTAssertTrue(harness.menu.openerPresses.isEmpty)
                harness.assertFinalized()
            }
        }
    }

    func testFocusChangeAfterPressIsNotReportedAsPressed() throws {
        let harness = try MediaCommandHarness([.handInMenu(active: false)])
        harness.menu.onButtonPress = { [unowned harness] _ in harness.lifecycle.focus.result = false }
        let result = try send(.like, harness)
        assertUncertain(result, reason: "focus_changed")
        XCTAssertEqual(result.focusUnchanged, false)
        XCTAssertEqual(harness.menu.escapes.count, 1)
    }

    func testExposureCleanupFailureIsReported() throws {
        let harness = try MediaCommandHarness([.handInMenu(active: false)])
        harness.menu.onButtonPress = { [unowned harness] _ in harness.lifecycle.client.applyWrites = false }
        assertUncertain(try send(.like, harness), reason: "accessibility_cleanup_failed")
    }

    func testMenuCleanupFailureSurvivesFocusChange() throws {
        for attempted in [true, false] {
            let harness = try MediaCommandHarness([.handInMenu(active: false)])
            harness.menu.closesOnEscape = nil
            if !attempted { harness.menu.buttons["like-button"] = nil }
            harness.menu.onOpen = { [unowned harness] in
                if !attempted { harness.lifecycle.focus.result = false }
            }
            harness.menu.onButtonPress = { [unowned harness] _ in harness.lifecycle.focus.result = false }
            let result = try send(.like, harness)
            if attempted {
                assertUncertain(result, reason: "menu_cleanup_failed")
            } else {
                assertRefused(result, reason: "menu_cleanup_failed")
            }
            XCTAssertEqual(result.focusUnchanged, false)
        }
    }

    func testReadErrorIsThrownAfterCleanup() throws {
        let harness = try MediaCommandHarness([.handInMenu(active: false)])
        harness.accessibility.readErrors[1] = .notRunning
        XCTAssertThrowsError(try send(.like, harness))
        harness.assertFinalized()
    }

    private func send(_ kind: ReactionKind, _ harness: MediaCommandHarness) throws -> ReactionResult {
        try TeamsReactionCommands.send(kind, environment: harness.environment)
    }

    private func element(_ id: pid_t) -> AXUIElement { AXUIElementCreateApplication(id) }

    private func bar(like: [AXUIElement]) -> CommandFrame {
        var frame = CommandFrame.handInMenu(active: false)
        frame.snapshot.handles[7]!.reactions = ["like-button": like]
        return frame
    }

    private func assertRefused(_ result: ReactionResult, reason: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(result.success, file: file, line: line)
        XCTAssertEqual(result.state, .unknown, file: file, line: line)
        XCTAssertEqual(result.reason, reason, file: file, line: line)
        XCTAssertFalse(result.actionAttempted, file: file, line: line)
    }

    private func assertUncertain(_ result: ReactionResult, reason: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(result.success, file: file, line: line)
        XCTAssertEqual(result.state, .unknown, file: file, line: line)
        XCTAssertEqual(result.reason, reason, file: file, line: line)
        XCTAssertTrue(result.actionAttempted, file: file, line: line)
    }
}
